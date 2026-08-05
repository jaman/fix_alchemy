defmodule FixAlchemy.SessionStoreTest do
  use ExUnit.Case, async: false

  alias FixAlchemy.Parser
  alias FixAlchemy.Server
  alias FixAlchemy.SessionStore

  @spec_file Path.join([__DIR__, "..", "..", "examples", "specs", "FIX44.xml"])
  @soh <<1>>

  setup do
    SessionStore.Ets.clear()
    server_id = "store_srv_#{System.unique_integer([:positive])}"

    opts = [
      server_id: server_id,
      port: 0,
      spec_file: @spec_file,
      session_store: SessionStore.Ets,
      sessions: [
        [connection_id: "acme", sender_comp_id: "ACCEPTOR", target_comp_id: "INITIATOR"]
      ]
    ]

    {:ok, server_id: server_id, opts: opts}
  end

  defp build(msg_type, fields) do
    body =
      [
        {"35", msg_type},
        {"34", "1"},
        {"49", "INITIATOR"},
        {"56", "ACCEPTOR"},
        {"52", stamp()}
      ]
      |> then(&override(&1, fields))
      |> Enum.map(fn {tag, value} -> "#{tag}=#{value}" end)
      |> Enum.join(@soh)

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
    DateTime.utc_now() |> Calendar.strftime("%Y%m%d-%H:%M:%S.%f") |> binary_part(0, 21)
  end

  defp logon(overrides \\ []), do: build("A", [{"98", "0"}, {"108", "30"}] ++ overrides)

  defp connect(port) do
    {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false])
    socket
  end

  defp received(socket), do: drain(socket, <<>>)

  defp drain(socket, acc) do
    case :gen_tcp.recv(socket, 0, 300) do
      {:ok, data} -> drain(socket, acc <> data)
      {:error, _reason} -> Parser.parse(acc) |> elem(1)
    end
  end

  defp tag(message, tag) do
    message |> Parser.split_fields() |> List.keyfind(tag, 0) |> then(&elem(&1 || {nil, nil}, 1))
  end

  describe "the ETS store on its own" do
    test "a session never seen starts at one" do
      {:ok, handle} = SessionStore.Ets.open({"FIX.4.4", "A", "B"}, [])

      assert SessionStore.Ets.load(handle) == %{next_outbound: 1, expected_inbound: 1}
    end

    test "records the number after the one used" do
      {:ok, handle} = SessionStore.Ets.open({"FIX.4.4", "A", "B"}, [])

      :ok = SessionStore.Ets.record_outbound(handle, 7)
      :ok = SessionStore.Ets.record_inbound(handle, 12)

      assert SessionStore.Ets.load(handle) == %{next_outbound: 8, expected_inbound: 13}
    end

    test "keeps sessions with different identities apart" do
      {:ok, one} = SessionStore.Ets.open({"FIX.4.4", "A", "B"}, [])
      {:ok, two} = SessionStore.Ets.open({"FIX.4.4", "A", "C"}, [])

      :ok = SessionStore.Ets.record_outbound(one, 5)

      assert SessionStore.Ets.load(two) == %{next_outbound: 1, expected_inbound: 1}
    end

    test "reset returns both directions to one" do
      {:ok, handle} = SessionStore.Ets.open({"FIX.4.4", "A", "B"}, [])
      :ok = SessionStore.Ets.record_outbound(handle, 9)

      :ok = SessionStore.Ets.reset(handle)

      assert SessionStore.Ets.load(handle) == %{next_outbound: 1, expected_inbound: 1}
    end

    test "a named table keeps its own sessions" do
      {:ok, handle} = SessionStore.Ets.open({"FIX.4.4", "A", "B"}, table: :store_test_table)
      :ok = SessionStore.Ets.record_outbound(handle, 4)

      {:ok, default} = SessionStore.Ets.open({"FIX.4.4", "A", "B"}, [])

      assert SessionStore.Ets.load(default) == %{next_outbound: 1, expected_inbound: 1}
      assert SessionStore.Ets.load(handle) == %{next_outbound: 5, expected_inbound: 1}
    end
  end

  describe "an acceptor session backed by a store" do
    test "resumes its outbound numbering on the next connection", %{opts: opts} do
      start_supervised!({Server, opts}, restart: :temporary)
      port = Server.port(Keyword.fetch!(opts, :server_id))

      first = connect(port)
      :ok = :gen_tcp.send(first, logon())
      assert [reply] = received(first)
      assert tag(reply, "34") == "1"

      :ok = :gen_tcp.send(first, build("1", [{"34", "2"}, {"112", "probe"}]))
      assert [heartbeat] = received(first)
      assert tag(heartbeat, "34") == "2"

      :gen_tcp.close(first)
      Process.sleep(150)

      second = connect(port)
      :ok = :gen_tcp.send(second, logon([{"34", "3"}]))

      assert [resumed] = received(second)
      assert tag(resumed, "34") == "3"
    end

    test "a Logon asking for a reset starts again at one", %{opts: opts} do
      start_supervised!({Server, opts}, restart: :temporary)
      port = Server.port(Keyword.fetch!(opts, :server_id))

      first = connect(port)
      :ok = :gen_tcp.send(first, logon())
      assert [_reply] = received(first)
      :ok = :gen_tcp.send(first, build("1", [{"34", "2"}, {"112", "probe"}]))
      assert [_heartbeat] = received(first)

      :gen_tcp.close(first)
      Process.sleep(150)

      second = connect(port)
      :ok = :gen_tcp.send(second, logon([{"141", "Y"}]))

      assert [reply] = received(second)
      assert tag(reply, "34") == "1"
    end

    test "a named table configured on the server is the one used", %{opts: opts} do
      opts = Keyword.put(opts, :session_store_opts, table: :configured_store_table)
      start_supervised!({Server, opts}, restart: :temporary)
      port = Server.port(Keyword.fetch!(opts, :server_id))

      socket = connect(port)
      :ok = :gen_tcp.send(socket, logon())
      assert [_reply] = received(socket)

      {:ok, handle} =
        SessionStore.Ets.open({"FIX.4.4", "ACCEPTOR", "INITIATOR"},
          table: :configured_store_table
        )

      assert SessionStore.Ets.load(handle).next_outbound == 2

      {:ok, default} = SessionStore.Ets.open({"FIX.4.4", "ACCEPTOR", "INITIATOR"}, [])
      assert SessionStore.Ets.load(default).next_outbound == 1
    end

    test "without a store every connection starts at one", %{opts: opts} do
      opts = Keyword.delete(opts, :session_store)
      start_supervised!({Server, opts}, restart: :temporary)
      port = Server.port(Keyword.fetch!(opts, :server_id))

      first = connect(port)
      :ok = :gen_tcp.send(first, logon())
      assert [_reply] = received(first)
      :ok = :gen_tcp.send(first, build("1", [{"34", "2"}, {"112", "probe"}]))
      assert [_heartbeat] = received(first)
      :gen_tcp.close(first)
      Process.sleep(150)

      second = connect(port)
      :ok = :gen_tcp.send(second, logon([{"34", "3"}]))

      assert [reply] = received(second)
      assert tag(reply, "34") == "1"
    end
  end
end
