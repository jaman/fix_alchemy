defmodule FixAlchemy.EngineTest do
  use ExUnit.Case, async: true

  alias FixAlchemy.Engine
  alias FixAlchemy.Generator
  alias FixAlchemy.Parser

  @spec_file Path.join([__DIR__, "..", "..", "examples", "specs", "FIX44.xml"])
  @soh <<1>>

  setup_all do
    {:ok, spec_modules} = Generator.generate(@spec_file)
    {:ok, spec_modules: spec_modules}
  end

  setup context do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(listen)
    {:ok, peer} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false])
    {:ok, owned} = :gen_tcp.accept(listen, 1000)

    on_exit(fn ->
      :gen_tcp.close(peer)
      :gen_tcp.close(listen)
    end)

    engine =
      Engine.new(
        connection_id: "engine_test_#{System.unique_integer([:positive])}",
        session_name: :trading,
        sender_comp_id: "ACCEPTOR",
        target_comp_id: "INITIATOR",
        heartbeat_interval: 30,
        spec_name: "FIX44",
        spec_modules: context.spec_modules
      )
      |> Engine.attach(:gen_tcp, owned)

    {:ok, engine: engine, peer: peer}
  end

  defp configure(engine, opts), do: %{engine | config: struct!(engine.config, opts)}

  defp inbound(msg_type, fields) do
    body =
      [
        {"35", msg_type},
        {"34", "1"},
        {"49", "INITIATOR"},
        {"56", "ACCEPTOR"},
        {"52", stamp()}
      ]
      |> then(&override(&1, fields))
      |> Enum.map_join(@soh, fn {tag, value} -> "#{tag}=#{value}" end)

    body = @soh <> body <> @soh
    framed = "8=FIX.4.4" <> @soh <> "9=#{byte_size(body) - 1}" <> body
    framed <> "10=#{Parser.calculate_checksum(framed)}" <> @soh
  end

  defp override(base, overrides) do
    Enum.reduce(overrides, base, fn {tag, value}, fields ->
      List.keystore(fields, tag, 0, {tag, to_string(value)})
    end)
  end

  defp stamp do
    DateTime.utc_now()
    |> Calendar.strftime("%Y%m%d-%H:%M:%S.%f")
    |> binary_part(0, 21)
  end

  defp sent(peer), do: drain(peer, <<>>)

  defp drain(peer, acc) do
    case :gen_tcp.recv(peer, 0, 200) do
      {:ok, data} -> drain(peer, acc <> data)
      {:error, :timeout} -> Parser.parse(acc) |> elem(1)
    end
  end

  defp tag(message, tag) do
    message
    |> Parser.split_fields()
    |> List.keyfind(tag, 0)
    |> case do
      {^tag, value} -> value
      nil -> nil
    end
  end

  describe "outbound framing" do
    test "builds a header the counterparty can parse", %{engine: engine, peer: peer} do
      Engine.send_message(engine, "0", [])

      assert [message] = sent(peer)
      assert Parser.checksum_valid?(message)
      assert tag(message, "8") == "FIX.4.4"
      assert tag(message, "35") == "0"
      assert tag(message, "34") == "1"
      assert tag(message, "49") == "ACCEPTOR"
      assert tag(message, "56") == "INITIATOR"
    end

    test "increments the outbound sequence number", %{engine: engine, peer: peer} do
      engine
      |> Engine.send_message("0", [])
      |> Engine.send_message("0", [])

      assert [first, second] = sent(peer)
      assert tag(first, "34") == "1"
      assert tag(second, "34") == "2"
    end

    test "resolves named fields through the dictionary", %{engine: engine, peer: peer} do
      Engine.send_message(engine, "1", [{:test_req_id, "abc"}])

      assert [message] = sent(peer)
      assert tag(message, "112") == "abc"
    end
  end

  describe "session messages the engine answers itself" do
    test "replies to a TestRequest with a Heartbeat echoing TestReqID", %{
      engine: engine,
      peer: peer
    } do
      {_engine, actions} = Engine.receive_data(engine, inbound("1", [{"112", "probe"}]))

      assert actions == []
      assert [message] = sent(peer)
      assert tag(message, "35") == "0"
      assert tag(message, "112") == "probe"
    end

    test "ignores a Heartbeat", %{engine: engine, peer: peer} do
      {_engine, actions} = Engine.receive_data(engine, inbound("0", []))

      assert actions == []
      assert sent(peer) == []
    end

    test "records a message type the counterparty rejected as unsupported", %{engine: engine} do
      reject = inbound("3", [{"45", "1"}, {"372", "V"}, {"373", "11"}, {"58", "no"}])
      {engine, _actions} = Engine.receive_data(engine, reject)

      assert Engine.rejected_message_type?(engine, "V")
    end
  end

  describe "session messages the role decides" do
    test "reports an inbound Logon and marks the session logged in", %{engine: engine} do
      logon = inbound("A", [{"98", "0"}, {"108", "30"}])
      {engine, actions} = Engine.receive_data(engine, logon)

      assert [{:logon, raw}] = actions
      assert Parser.extract_msg_type(raw) == "A"
      assert Engine.logged_in?(engine)
    end

    test "reports an inbound Logout", %{engine: engine} do
      {_engine, actions} = Engine.receive_data(engine, inbound("5", [{"58", "bye"}]))

      assert [{:logout, raw}] = actions
      assert Parser.extract_msg_type(raw) == "5"
    end
  end

  describe "dispatch to subscribers" do
    test "delivers a subscribed type to the subscriber", %{engine: engine} do
      engine = Engine.subscribe(engine, self(), "W")
      {_engine, _actions} = Engine.receive_data(engine, inbound("W", [{"55", "EUR/USD"}]))

      assert_receive {:fix, "W", raw, meta}
      assert tag(raw, "55") == "EUR/USD"
      assert meta.session_name == :trading
    end

    test "does not deliver a type nobody subscribed to", %{engine: engine} do
      {_engine, _actions} = Engine.receive_data(engine, inbound("W", [{"55", "EUR/USD"}]))

      refute_receive {:fix, "W", _raw, _meta}, 100
    end
  end

  describe "sequence recovery" do
    setup %{engine: engine} do
      {:ok, engine: configure(engine, sequence_recovery: true)}
    end

    test "requests a resend when a message arrives ahead of the expected number", %{
      engine: engine,
      peer: peer
    } do
      {_engine, actions} = Engine.receive_data(engine, inbound("0", [{"34", "5"}]))

      assert actions == []
      assert [message] = sent(peer)
      assert tag(message, "35") == "2"
      assert tag(message, "7") == "1"
      assert tag(message, "16") == "4"
    end

    test "holds messages behind a gap until it is filled", %{engine: engine} do
      engine = Engine.subscribe(engine, self(), "W")

      {engine, _actions} = Engine.receive_data(engine, inbound("W", [{"34", "3"}, {"55", "A"}]))
      refute_receive {:fix, "W", _raw, _meta}, 100

      {engine, _actions} = Engine.receive_data(engine, inbound("W", [{"34", "1"}, {"55", "B"}]))
      {_engine, _actions} = Engine.receive_data(engine, inbound("W", [{"34", "2"}, {"55", "C"}]))

      assert_receive {:fix, "W", first, _meta}
      assert_receive {:fix, "W", second, _meta}
      assert_receive {:fix, "W", third, _meta}
      assert [tag(first, "55"), tag(second, "55"), tag(third, "55")] == ["B", "C", "A"]
    end

    test "logs out and asks to disconnect when a sequence number is too low", %{
      engine: engine,
      peer: peer
    } do
      {engine, _actions} = Engine.receive_data(engine, inbound("0", [{"34", "1"}]))
      {_engine, actions} = Engine.receive_data(engine, inbound("0", [{"34", "1"}]))

      assert [{:disconnect, :sequence_too_low}] = actions
      assert [message] = sent(peer)
      assert tag(message, "35") == "5"
    end

    test "answers a ResendRequest by replaying application messages and filling admin gaps", %{
      engine: engine,
      peer: peer
    } do
      engine =
        engine
        |> Engine.send_message("0", [])
        |> Engine.send_message("W", [{55, "EUR/USD"}])

      assert [_heartbeat, _snapshot] = sent(peer)

      {_engine, _actions} =
        Engine.receive_data(engine, inbound("2", [{"7", "1"}, {"16", "0"}]))

      assert [gap_fill, replayed] = sent(peer)
      assert tag(gap_fill, "35") == "4"
      assert tag(gap_fill, "36") == "2"
      assert tag(gap_fill, "123") == "Y"
      assert tag(replayed, "35") == "W"
      assert tag(replayed, "34") == "2"
      assert tag(replayed, "43") == "Y"
    end
  end

  describe "inbound validation" do
    setup %{engine: engine} do
      {:ok, engine: configure(engine, validate_inbound: true)}
    end

    test "rejects a message from an unexpected counterparty and asks to disconnect", %{
      engine: engine,
      peer: peer
    } do
      {_engine, actions} = Engine.receive_data(engine, inbound("0", [{"49", "STRANGER"}]))

      assert [{:disconnect, _reason}] = actions
      assert [reject, logout] = sent(peer)
      assert tag(reject, "35") == "3"
      assert tag(reject, "373") == "9"
      assert tag(reject, "371") == "49"
      assert tag(reject, "45") == "1"
      assert tag(logout, "35") == "5"
    end

    test "rejects an undefined message type without ending the session", %{
      engine: engine,
      peer: peer
    } do
      {_engine, actions} = Engine.receive_data(engine, inbound("ZZ", []))

      assert actions == []
      assert [reject] = sent(peer)
      assert tag(reject, "35") == "3"
      assert tag(reject, "373") == "11"
    end

    test "does not deliver a rejected message to subscribers", %{engine: engine} do
      engine = Engine.subscribe(engine, self(), "W")
      {_engine, _actions} = Engine.receive_data(engine, inbound("W", [{"9999", "x"}]))

      refute_receive {:fix, "W", _raw, _meta}, 100
    end

    test "keeps the inbound sequence contiguous across a rejected message", %{engine: engine} do
      engine = configure(engine, sequence_recovery: true)

      {engine, _actions} = Engine.receive_data(engine, inbound("W", [{"34", "1"}, {"9999", "x"}]))

      assert Engine.next_expected_inbound(engine) == 2
    end

    test "accepts a well-formed message", %{engine: engine, peer: peer} do
      {_engine, actions} = Engine.receive_data(engine, inbound("1", [{"112", "probe"}]))

      assert actions == []
      assert [message] = sent(peer)
      assert tag(message, "35") == "0"
    end
  end

  describe "NextExpectedMsgSeqNum" do
    setup %{engine: engine} do
      {:ok, engine: %{engine | config: %{engine.config | next_expected_msg_seq_num: true}}}
    end

    test "is offered as the number this session expects next", %{engine: engine} do
      assert Engine.next_expected_field(engine) == [{789, 1}]
    end

    test "is omitted when the session does not use it", %{engine: engine} do
      plain = %{engine | config: %{engine.config | next_expected_msg_seq_num: false}}

      assert Engine.next_expected_field(plain) == []
    end

    test "resends what the counterparty says it has not seen", %{engine: engine, peer: peer} do
      engine = %{engine | config: %{engine.config | sequence_recovery: true}}

      engine =
        engine
        |> Engine.send_message("W", [{55, "EUR/USD"}])
        |> Engine.send_message("W", [{55, "GBP/USD"}])

      assert [_first, _second] = sent(peer)

      {_engine, actions} =
        Engine.receive_data(engine, inbound("A", [{"98", "0"}, {"108", "30"}, {"789", "2"}]))

      assert [{:logon, _raw}] = actions
      assert [replayed] = sent(peer)
      assert tag(replayed, "35") == "W"
      assert tag(replayed, "34") == "2"
      assert tag(replayed, "43") == "Y"
    end

    test "does nothing when the counterparty is level", %{engine: engine, peer: peer} do
      engine = Engine.send_message(engine, "0", [])
      assert [_heartbeat] = sent(peer)

      {_engine, actions} =
        Engine.receive_data(engine, inbound("A", [{"98", "0"}, {"108", "30"}, {"789", "2"}]))

      assert [{:logon, _raw}] = actions
      assert sent(peer) == []
    end

    test "ends the session when the counterparty expects more than was sent", %{
      engine: engine,
      peer: peer
    } do
      {_engine, actions} =
        Engine.receive_data(engine, inbound("A", [{"98", "0"}, {"108", "30"}, {"789", "9"}]))

      assert [{:logon, _raw}, {:disconnect, _reason}] = actions
      assert [logout] = sent(peer)
      assert tag(logout, "35") == "5"
      assert tag(logout, "58") =~ "789" or tag(logout, "58") =~ "NextExpected"
    end

    test "a Logon without the tag is left alone", %{engine: engine, peer: peer} do
      {_engine, actions} = Engine.receive_data(engine, inbound("A", [{"98", "0"}, {"108", "30"}]))

      assert [{:logon, _raw}] = actions
      assert sent(peer) == []
    end
  end

  describe "liveness" do
    test "sends a Heartbeat when nothing has gone out for the interval", %{
      engine: engine,
      peer: peer
    } do
      engine = %{configure(engine, heartbeat_interval: 1) | last_sent: 0, last_received: now_ms()}
      {_engine, actions} = Engine.check_liveness(engine)

      assert actions == []
      assert [message] = sent(peer)
      assert tag(message, "35") == "0"
    end

    test "probes with a TestRequest when nothing has arrived for the interval", %{
      engine: engine,
      peer: peer
    } do
      engine = %{configure(engine, heartbeat_interval: 1) | last_sent: now_ms(), last_received: 0}
      {engine, actions} = Engine.check_liveness(engine)

      assert actions == []
      assert engine.test_request_pending
      assert [message] = sent(peer)
      assert tag(message, "35") == "1"
    end

    test "asks to disconnect when a TestRequest goes unanswered", %{engine: engine} do
      engine = %{
        configure(engine, heartbeat_interval: 1)
        | last_sent: now_ms(),
          last_received: 0,
          test_request_pending: 0
      }

      {_engine, actions} = Engine.check_liveness(engine)

      assert [{:disconnect, :heartbeat_timeout}] = actions
    end
  end

  defp now_ms, do: System.system_time(:millisecond)
end
