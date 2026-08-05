defmodule FixAlchemy.ClientSessionTest do
  use ExUnit.Case

  alias FixAlchemy.Client
  alias FixAlchemy.FakeFixServer
  alias FixAlchemy.Parser
  alias FixAlchemy.SessionSupervisor

  @spec_file Path.join([__DIR__, "..", "..", "examples", "specs", "FIX44.xml"])
  @soh <<1>>

  setup do
    {:ok, server} = FakeFixServer.start_link(self())
    port = FakeFixServer.port(server)
    connection_id = "test_#{System.unique_integer([:positive])}"

    opts = [
      connection_id: connection_id,
      host: "127.0.0.1",
      port: port,
      username: "user",
      password: "pass",
      sender_comp_id: "TESTCLIENT",
      target_comp_id: "FAKE",
      user_on_login: true,
      heartbeat_interval: 1,
      spec_file: @spec_file
    ]

    {:ok, server: server, opts: opts, connection_id: connection_id}
  end

  defp start_session(opts) do
    sup = start_supervised!({SessionSupervisor, opts}, restart: :temporary)
    assert_receive :fix_server_connected, 2000
    sup
  end

  defp client_pid(connection_id) do
    [{pid, _}] = Registry.lookup(FixAlchemy.Registry, {connection_id, :trading})
    pid
  end

  defp subscribe(client, type, value \\ :all, opts \\ []) do
    :ok = Client.subscribe(client, self(), type, value, opts)
    _synced = Client.session_key(client)
    :ok
  end

  defp complete_logon(server) do
    logon = await_message(&(Parser.extract_msg_type(&1) == "A"))
    FakeFixServer.send_raw(server, FakeFixServer.build("A", [{"98", "0"}, {"108", "1"}]))
    logon
  end

  defp await_message(matcher, timeout \\ 3000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_await(matcher, deadline)
  end

  defp do_await(matcher, deadline) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {:server_received, message} ->
        if matcher.(message), do: message, else: do_await(matcher, deadline)
    after
      remaining -> flunk("expected FIX message was not received in time")
    end
  end

  defp refute_message(matcher, window_ms) do
    deadline = System.monotonic_time(:millisecond) + window_ms
    do_refute(matcher, deadline)
  end

  defp do_refute(matcher, deadline) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {:server_received, message} ->
        refute matcher.(message), "received a message that should have been suppressed"
        do_refute(matcher, deadline)
    after
      remaining -> :ok
    end
  end

  describe "logon" do
    test "omits optional fields with nil values instead of sending empty tags", ctx do
      start_session(ctx.opts)
      logon = await_message(&(Parser.extract_msg_type(&1) == "A"))

      refute String.contains?(logon, "57=")
      refute String.contains?(logon, "50=")
      refute String.contains?(logon, "=" <> @soh)
      assert String.contains?(logon, "553=user")
    end

    test "carries the SubIDs on every message when they are set", ctx do
      opts = Keyword.merge(ctx.opts, sender_sub_id: "TRADEDESK", target_sub_id: "VENUEDESK")

      start_session(opts)
      logon = await_message(&(Parser.extract_msg_type(&1) == "A"))
      fields = Parser.split_fields(logon)

      assert {"50", "TRADEDESK"} in fields
      assert {"57", "VENUEDESK"} in fields

      FakeFixServer.send_raw(ctx.server, FakeFixServer.build("1", [{"112", "PING"}]))

      reply =
        await_message(fn message ->
          Parser.extract_msg_type(message) == "0" and String.contains?(message, "112=")
        end)

      assert {"50", "TRADEDESK"} in Parser.split_fields(reply)
    end

    test "logs on to a venue that has no username", ctx do
      opts = ctx.opts |> Keyword.delete(:username) |> Keyword.delete(:password)

      start_session(opts)
      logon = await_message(&(Parser.extract_msg_type(&1) == "A"))

      assert Parser.extract_msg_type(logon) == "A"
      refute String.contains?(logon, "553=")
      refute String.contains?(logon, "554=")
    end

    test "declares DefaultApplVerID on a FIXT session", ctx do
      opts = Keyword.merge(ctx.opts, fix_version: "FIXT.1.1", default_appl_ver_id: "9")

      start_session(opts)
      logon = await_message(&(Parser.extract_msg_type(&1) == "A"))

      assert String.starts_with?(logon, "8=FIXT.1.1")
      assert {"1137", "9"} in Parser.split_fields(logon)
    end

    test "a versioned session declares no ApplVerID", ctx do
      start_session(ctx.opts)
      logon = await_message(&(Parser.extract_msg_type(&1) == "A"))

      assert String.starts_with?(logon, "8=FIX.4.4")
      refute String.contains?(logon, "1137=")
    end

    test "a versioned session declares no ApplVerID even when one is configured", ctx do
      opts = Keyword.put(ctx.opts, :default_appl_ver_id, "7")

      start_session(opts)
      logon = await_message(&(Parser.extract_msg_type(&1) == "A"))

      assert String.starts_with?(logon, "8=FIX.4.4")
      refute String.contains?(logon, "1137=")
    end

    test "records what it sent and received when asked to", ctx do
      FixAlchemy.MessageLog.enable(ctx.connection_id)
      on_exit(fn -> FixAlchemy.MessageLog.disable(ctx.connection_id) end)

      start_session(ctx.opts)
      complete_logon(ctx.server)

      eventually_logged = fn ->
        entries = FixAlchemy.MessageLog.entries(ctx.connection_id)

        Enum.any?(entries, &(&1.direction == :out)) and
          Enum.any?(entries, &(&1.direction == :in))
      end

      assert Enum.any?(1..40, fn _ ->
               if eventually_logged.(), do: true, else: Process.sleep(50) && false
             end)
    end

    test "ignores extra connection options that belong to other concerns", ctx do
      opts =
        Keyword.merge(ctx.opts,
          historical_source: "fxcm_fxlite",
          fxlite_connection: "Real",
          base_currency: "USD"
        )

      start_session(opts)
      logon = await_message(&(Parser.extract_msg_type(&1) == "A"))

      assert Parser.extract_msg_type(logon) == "A"
    end
  end

  describe "liveness" do
    test "replies to TestRequest echoing the TestReqID", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)

      FakeFixServer.send_raw(ctx.server, FakeFixServer.build("1", [{"112", "PING123"}]))

      reply =
        await_message(fn message ->
          Parser.extract_msg_type(message) == "0" and String.contains?(message, "112=")
        end)

      assert String.contains?(reply, "112=PING123")
    end

    test "sends heartbeats on its own timer without server prompting", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)

      heartbeat = await_message(&(Parser.extract_msg_type(&1) == "0"))

      assert Parser.extract_msg_type(heartbeat) == "0"
    end

    test "probes a silent connection with TestRequest and reconnects when it stays dead", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)

      test_request = await_message(&(Parser.extract_msg_type(&1) == "1"), 5000)
      assert String.contains?(test_request, "112=")

      assert_receive :fix_server_connected, 10_000
      relogon = await_message(&(Parser.extract_msg_type(&1) == "A"), 5000)
      assert String.contains?(relogon, "34=1")
    end
  end

  describe "dispatch bus" do
    test "delivers every message of a subscribed type", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)
      client = client_pid(ctx.connection_id)
      subscribe(client, "W")

      FakeFixServer.send_raw(ctx.server, FakeFixServer.build("W", [{"55", "EUR/USD"}]))

      assert_receive {:fix, "W", raw, meta}, 2000
      assert String.contains?(raw, "55=EUR/USD")
      assert meta.connection_id == ctx.connection_id
      assert meta.session_name == :trading
      assert {"55", "EUR/USD"} in meta.fields
    end

    test "an exact key subscription delivers only the matching value", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)
      client = client_pid(ctx.connection_id)
      subscribe(client, "W", "EUR/USD")

      FakeFixServer.send_raw(ctx.server, FakeFixServer.build("W", [{"55", "GBP/USD"}]))
      FakeFixServer.send_raw(ctx.server, FakeFixServer.build("W", [{"55", "EUR/USD"}]))

      assert_receive {:fix, "W", raw, _meta}, 2000
      assert String.contains?(raw, "55=EUR/USD")
      refute_receive {:fix, "W", _other, _}, 200
    end

    test "a predicate subscription delivers only when the value satisfies it", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)
      client = client_pid(ctx.connection_id)
      subscribe(client, "8", :all, tag: 271, where: &(String.to_integer(&1) > 10_000))

      FakeFixServer.send_raw(ctx.server, FakeFixServer.build("8", [{"271", "500"}]))
      FakeFixServer.send_raw(ctx.server, FakeFixServer.build("8", [{"271", "50000"}]))

      assert_receive {:fix, "8", raw, _meta}, 2000
      assert String.contains?(raw, "271=50000")
      refute_receive {:fix, "8", _other, _}, 200
    end

    test "an unsubscribed type is dropped after the type scan", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)
      client = client_pid(ctx.connection_id)
      subscribe(client, "W")

      FakeFixServer.send_raw(ctx.server, FakeFixServer.build("y", [{"55", "EUR/USD"}]))

      refute_receive {:fix, "y", _raw, _}, 300
    end

    test "a subscription is pruned when its subscriber exits", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)
      client = client_pid(ctx.connection_id)

      test_pid = self()

      subscriber =
        spawn(fn ->
          Client.subscribe(client, self(), "W")
          send(test_pid, :subscribed)
          receive do: (:stop -> :ok)
        end)

      assert_receive :subscribed, 1000
      _synced = Client.session_key(client)
      ref = Process.monitor(subscriber)
      send(subscriber, :stop)
      assert_receive {:DOWN, ^ref, :process, _, _}, 1000
      _synced = Client.session_key(client)

      FakeFixServer.send_raw(ctx.server, FakeFixServer.build("W", [{"55", "EUR/USD"}]))
      refute_receive {:fix, "W", _raw, _}, 300
    end
  end

  describe "logon-persistent sends" do
    test "a registered message is sent on logon and re-sent on each logon", ctx do
      start_session(ctx.opts)
      client = client_pid(ctx.connection_id)

      Client.register_logon_send(client, :probe, {"V", [{262, "P"}, {55, "EUR/USD"}]})
      _synced = Client.session_key(client)
      complete_logon(ctx.server)

      first = await_message(&(Parser.extract_msg_type(&1) == "V"))
      assert String.contains?(first, "55=EUR/USD")

      FakeFixServer.send_raw(ctx.server, FakeFixServer.build("A", [{"98", "0"}, {"108", "1"}]))
      resend = await_message(&(Parser.extract_msg_type(&1) == "V"))
      assert String.contains?(resend, "55=EUR/USD")
    end

    test "registering while logged in sends immediately; cancel stops re-sending", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)
      client = client_pid(ctx.connection_id)

      Client.register_logon_send(client, :probe, {"V", [{262, "P"}, {55, "GBP/USD"}]})
      sent = await_message(&(Parser.extract_msg_type(&1) == "V"))
      assert String.contains?(sent, "55=GBP/USD")

      Client.cancel_logon_send(client, :probe)
      _synced = Client.session_key(client)

      FakeFixServer.send_raw(ctx.server, FakeFixServer.build("A", [{"98", "0"}, {"108", "1"}]))
      refute_message(&(Parser.extract_msg_type(&1) == "V"), 300)
    end
  end

  describe "spec-driven outbound fields" do
    test "named field keys resolve to their tags via the spec", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)
      client = client_pid(ctx.connection_id)

      Client.send_custom_message(
        client,
        {"D", [{:symbol, "EUR/USD"}, {:side, "1"}, {:order_qty, "1000"}]}
      )

      order = await_message(&(Parser.extract_msg_type(&1) == "D"))
      fields = Parser.split_fields(order)

      assert {"55", "EUR/USD"} in fields
      assert {"54", "1"} in fields
      assert {"38", "1000"} in fields
    end
  end

  describe "resilience" do
    test "answers callers while dialling a host that never responds", ctx do
      opts =
        Keyword.merge(ctx.opts,
          connection_id: "unreachable_#{System.unique_integer([:positive])}",
          host: "203.0.113.1",
          port: 9,
          connect_timeout: 30_000
        )

      sup = start_supervised!({SessionSupervisor, opts}, restart: :temporary)
      assert is_pid(sup)

      [{client, _}] = Registry.lookup(FixAlchemy.Registry, {opts[:connection_id], :trading})

      assert {_connection_id, :trading} = Client.session_key(client)
      assert is_map(Client.get_capabilities(client))
    end

    test "answers the moment it is registered, without waiting for the dictionary", ctx do
      connection_id = "warm_#{System.unique_integer([:positive])}"
      opts = Keyword.merge(ctx.opts, connection_id: connection_id)

      start_supervised!({SessionSupervisor, opts}, restart: :temporary)

      [{client, _}] = Registry.lookup(FixAlchemy.Registry, {connection_id, :trading})

      assert {^connection_id, :trading} = GenServer.call(client, :session_key, 200)
    end

    test "a session dialling an unreachable host can still be stopped", ctx do
      connection_id = "stoppable_#{System.unique_integer([:positive])}"

      opts =
        Keyword.merge(ctx.opts,
          connection_id: connection_id,
          host: "203.0.113.1",
          port: 9,
          connect_timeout: 30_000
        )

      start_supervised!({SessionSupervisor, opts}, restart: :temporary)

      assert :ok = SessionSupervisor.stop(connection_id, :trading)

      assert Enum.any?(1..40, fn _ ->
               if Registry.lookup(FixAlchemy.Registry, {connection_id, :trading}) == [] do
                 true
               else
                 Process.sleep(25) && false
               end
             end)
    end

    test "a malformed message segment is absorbed without harming the session", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)
      client = client_pid(ctx.connection_id)
      subscribe(client, "8")

      poison = FakeFixServer.build("8", [{"55", "EUR/USD"}]) |> insert_poison_field()
      FakeFixServer.send_raw(ctx.server, poison)

      Process.sleep(100)
      assert Process.alive?(client)

      FakeFixServer.send_raw(
        ctx.server,
        FakeFixServer.build("8", [{"55", "EUR/USD"}, {"39", "0"}])
      )

      assert_receive {:fix, "8", _raw, _meta}, 2000
    end

    test "a message that crashes one subscriber leaves the session and others intact", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)
      client = client_pid(ctx.connection_id)

      test_pid = self()

      crasher =
        spawn(fn ->
          Client.subscribe(client, self(), "W")
          send(test_pid, :ready)

          receive do
            {:fix, "W", _raw, _meta} -> exit(:boom)
          end
        end)

      assert_receive :ready, 1000
      _synced = Client.session_key(client)
      subscribe(client, "W")

      FakeFixServer.send_raw(ctx.server, FakeFixServer.build("W", [{"55", "EUR/USD"}]))

      assert_receive {:fix, "W", _raw, _meta}, 2000
      _dead = Process.alive?(crasher)
      assert Process.alive?(client)
    end
  end

  describe "TLS transport" do
    test "logs on and exchanges messages over TLS", ctx do
      rsa_key = {:key, {:rsa, 2048, 65_537}}
      chain = %{root: [rsa_key], intermediates: [], peer: [rsa_key]}
      cert_config = :public_key.pkix_test_data(%{server_chain: chain, client_chain: chain})

      {:ok, server} = FakeFixServer.start_link(self(), ssl_opts: cert_config[:server_config])

      opts =
        Keyword.merge(ctx.opts,
          connection_id: "tls_#{System.unique_integer([:positive])}",
          port: FakeFixServer.port(server),
          tls: true,
          tls_opts: [verify: :verify_none]
        )

      start_session(opts)
      logon = await_message(&(Parser.extract_msg_type(&1) == "A"))
      assert String.contains?(logon, "553=user")

      FakeFixServer.send_raw(server, FakeFixServer.build("A", [{"98", "0"}, {"108", "1"}]))
      FakeFixServer.send_raw(server, FakeFixServer.build("1", [{"112", "TLS_PING"}]))

      reply =
        await_message(fn message ->
          Parser.extract_msg_type(message) == "0" and String.contains?(message, "112=")
        end)

      assert String.contains?(reply, "112=TLS_PING")
    end
  end

  describe "checksum validation" do
    test "when opted in, drops messages with invalid checksums", ctx do
      opts = Keyword.put(ctx.opts, :validate_checksum, true)
      start_session(opts)
      complete_logon(ctx.server)

      FakeFixServer.send_raw(
        ctx.server,
        FakeFixServer.build_with_checksum("1", [{"112", "BAD"}], "999")
      )

      FakeFixServer.send_raw(ctx.server, FakeFixServer.build("1", [{"112", "GOOD"}]))

      reply =
        await_message(fn message ->
          Parser.extract_msg_type(message) == "0" and String.contains?(message, "112=")
        end)

      assert String.contains?(reply, "112=GOOD")
      refute String.contains?(reply, "112=BAD")
    end
  end

  describe "sequence recovery (opt-in)" do
    setup ctx do
      opts =
        Keyword.merge(ctx.opts,
          sequence_recovery: true,
          reset_seq_number: "N",
          heartbeat_interval: 30
        )

      {:ok, recovery_opts: opts}
    end

    defp logon_with_seq(server, seq) do
      FakeFixServer.send_raw(
        server,
        FakeFixServer.build("A", [{"34", "#{seq}"}, {"98", "0"}, {"108", "30"}])
      )
    end

    test "requests a resend when an inbound message skips ahead", ctx do
      start_session(ctx.recovery_opts)
      await_message(&(Parser.extract_msg_type(&1) == "A"))
      logon_with_seq(ctx.server, 1)

      FakeFixServer.send_raw(
        ctx.server,
        FakeFixServer.build("W", [{"34", "5"}, {"55", "EUR/USD"}])
      )

      resend_request = await_message(&(Parser.extract_msg_type(&1) == "2"))
      fields = Parser.split_fields(resend_request)

      assert List.keyfind(fields, "7", 0) == {"7", "2"}
      assert List.keyfind(fields, "16", 0) == {"16", "4"}
    end

    test "processes queued messages only after the gap is filled", ctx do
      start_session(ctx.recovery_opts)
      await_message(&(Parser.extract_msg_type(&1) == "A"))
      logon_with_seq(ctx.server, 1)
      client = client_pid(ctx.connection_id)
      subscribe(client, "X")

      FakeFixServer.send_raw(ctx.server, seq_quote(4, "GBP/USD", "1.2500"))
      await_message(&(Parser.extract_msg_type(&1) == "2"))

      refute_receive {:fix, "X", _raw, _}, 200

      FakeFixServer.send_raw(ctx.server, seq_quote(2, "EUR/USD", "1.0800"))
      FakeFixServer.send_raw(ctx.server, seq_quote(3, "USD/JPY", "150.00"))

      assert_receive {:fix, "X", first, _}, 2000
      assert_receive {:fix, "X", second, _}, 2000
      assert_receive {:fix, "X", third, _}, 2000

      assert String.contains?(first, "55=EUR/USD")
      assert String.contains?(second, "55=USD/JPY")
      assert String.contains?(third, "55=GBP/USD")
    end

    test "an inbound SequenceReset closes the gap without a resend", ctx do
      start_session(ctx.recovery_opts)
      await_message(&(Parser.extract_msg_type(&1) == "A"))
      logon_with_seq(ctx.server, 1)
      client = client_pid(ctx.connection_id)
      subscribe(client, "X")

      FakeFixServer.send_raw(
        ctx.server,
        FakeFixServer.build("W", [{"34", "9"}, {"55", "EUR/USD"}])
      )

      await_message(&(Parser.extract_msg_type(&1) == "2"))

      FakeFixServer.send_raw(
        ctx.server,
        FakeFixServer.build("4", [{"34", "2"}, {"123", "Y"}, {"36", "9"}])
      )

      FakeFixServer.send_raw(ctx.server, seq_quote(10, "EUR/USD", "1.0900"))

      assert_receive {:fix, "X", raw, _}, 2000
      assert String.contains?(raw, "270=1.0900")
    end

    test "answers a ResendRequest by gap-filling admin messages", ctx do
      start_session(ctx.recovery_opts)
      await_message(&(Parser.extract_msg_type(&1) == "A"))
      logon_with_seq(ctx.server, 1)

      FakeFixServer.send_raw(
        ctx.server,
        FakeFixServer.build("2", [{"34", "2"}, {"7", "1"}, {"16", "0"}])
      )

      gap_fill = await_message(&(Parser.extract_msg_type(&1) == "4"))
      fields = Parser.split_fields(gap_fill)

      assert List.keyfind(fields, "123", 0) == {"123", "Y"}
      assert List.keyfind(fields, "43", 0) == {"43", "Y"}
      assert {"36", new_seq} = List.keyfind(fields, "36", 0)
      assert String.to_integer(new_seq) >= 2
    end

    test "replays a stored application message with PossDupFlag", ctx do
      start_session(ctx.recovery_opts)
      await_message(&(Parser.extract_msg_type(&1) == "A"))
      logon_with_seq(ctx.server, 1)
      client = client_pid(ctx.connection_id)

      Client.send_custom_message(client, {"D", [{11, "ORD_REPLAY"}, {55, "EUR/USD"}]})
      original = await_message(&(Parser.extract_msg_type(&1) == "D"))
      {"34", original_seq} = List.keyfind(Parser.split_fields(original), "34", 0)

      FakeFixServer.send_raw(
        ctx.server,
        FakeFixServer.build("2", [{"34", "2"}, {"7", original_seq}, {"16", original_seq}])
      )

      replay =
        await_message(fn message ->
          Parser.extract_msg_type(message) == "D" and String.contains?(message, "43=Y")
        end)

      fields = Parser.split_fields(replay)

      assert List.keyfind(fields, "34", 0) == {"34", original_seq}
      assert List.keyfind(fields, "11", 0) == {"11", "ORD_REPLAY"}
      assert List.keyfind(fields, "122", 0) != nil
    end

    test "logs out when an inbound sequence number is too low", ctx do
      start_session(ctx.recovery_opts)
      await_message(&(Parser.extract_msg_type(&1) == "A"))
      logon_with_seq(ctx.server, 1)

      FakeFixServer.send_raw(
        ctx.server,
        FakeFixServer.build("W", [{"34", "1"}, {"55", "EUR/USD"}])
      )

      logout = await_message(&(Parser.extract_msg_type(&1) == "5"))

      assert String.contains?(logout, "58=MsgSeqNum too low")
    end

    test "a disabled session ignores sequence numbers entirely", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)
      client = client_pid(ctx.connection_id)
      subscribe(client, "X")

      FakeFixServer.send_raw(ctx.server, seq_quote(9999, "EUR/USD", "1.0800"))

      assert_receive {:fix, "X", raw, _}, 2000
      assert String.contains?(raw, "270=1.0800")
      refute_message(&(Parser.extract_msg_type(&1) == "2"), 300)
    end
  end

  defp seq_quote(seq, symbol, bid) do
    FakeFixServer.build("X", [
      {"34", "#{seq}"},
      {"268", "1"},
      {"279", "1"},
      {"269", "0"},
      {"55", symbol},
      {"270", bid}
    ])
  end

  defp insert_poison_field(message) do
    <<"8=FIX.4.4", @soh, "9=", _rest::binary>> = message
    [_old_frame, after_length] = :binary.split(message, <<@soh, "35=">>)
    body = "35=" <> after_length
    body_without_trailer = binary_part(body, 0, byte_size(body) - 7)
    poisoned_body = body_without_trailer <> "notagvalue" <> @soh
    framed = "8=FIX.4.4#{@soh}9=#{byte_size(poisoned_body)}#{@soh}#{poisoned_body}"
    framed <> "10=#{Parser.calculate_checksum(framed)}#{@soh}"
  end
end
