defmodule FixAlchemy.ServerTest do
  use ExUnit.Case

  alias FixAlchemy.Parser
  alias FixAlchemy.Server
  alias FixAlchemy.Server.Session

  @spec_file Path.join([__DIR__, "..", "..", "examples", "specs", "FIX44.xml"])
  @soh <<1>>

  setup do
    server_id = "srv_#{System.unique_integer([:positive])}"

    opts = [
      server_id: server_id,
      port: 0,
      spec_file: @spec_file,
      validate_inbound: true,
      sessions: [
        [
          connection_id: "acme",
          sender_comp_id: "ACCEPTOR",
          target_comp_id: "INITIATOR"
        ]
      ]
    ]

    {:ok, server_id: server_id, opts: opts}
  end

  defp start_server(opts) do
    start_supervised!({Server, opts}, restart: :temporary)
    Server.port(Keyword.fetch!(opts, :server_id))
  end

  defp connect(port) do
    {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false])
    socket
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

  defp logon(overrides \\ []) do
    build("A", [{"98", "0"}, {"108", "30"}] ++ overrides)
  end

  defp received(socket), do: drain(socket, <<>>)

  defp ssl_received(socket), do: ssl_drain(socket, <<>>)

  defp ssl_drain(socket, acc) do
    case :ssl.recv(socket, 0, 300) do
      {:ok, data} -> ssl_drain(socket, acc <> data)
      {:error, _reason} -> Parser.parse(acc) |> elem(1)
    end
  end

  defp drain(socket, acc) do
    case :gen_tcp.recv(socket, 0, 300) do
      {:ok, data} -> drain(socket, acc <> data)
      {:error, :timeout} -> Parser.parse(acc) |> elem(1)
      {:error, :closed} -> Parser.parse(acc) |> elem(1)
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

  describe "accepting a session" do
    test "answers a matching Logon with a Logon", %{opts: opts} do
      socket = connect(start_server(opts))
      :ok = :gen_tcp.send(socket, logon())

      assert [reply] = received(socket)
      assert tag(reply, "35") == "A"
      assert tag(reply, "49") == "ACCEPTOR"
      assert tag(reply, "56") == "INITIATOR"
      assert tag(reply, "108") == "30"
    end

    test "registers the session under its configured connection id", %{
      opts: opts,
      server_id: server_id
    } do
      socket = connect(start_server(opts))
      :ok = :gen_tcp.send(socket, logon())
      assert [_reply] = received(socket)

      assert Server.sessions(server_id) == [{"acme", :trading}]
      assert [{_pid, _roles}] = Registry.lookup(FixAlchemy.Registry, {"acme", :trading})
    end

    test "adopts the heartbeat interval the initiator asked for", %{opts: opts} do
      socket = connect(start_server(opts))
      :ok = :gen_tcp.send(socket, logon([{"108", "45"}]))

      assert [reply] = received(socket)
      assert tag(reply, "108") == "45"
    end

    test "expects the message after the Logon to continue its sequence", %{opts: opts} do
      opts = Keyword.put(opts, :sequence_recovery, true)
      socket = connect(start_server(opts))

      :ok = :gen_tcp.send(socket, logon([{"34", "7"}]))
      assert [_reply] = received(socket)

      :ok = :gen_tcp.send(socket, build("0", [{"34", "8"}]))
      assert received(socket) == []
    end
  end

  describe "refusing a session" do
    test "logs out a Logon whose comp ids match no session", %{opts: opts} do
      socket = connect(start_server(opts))
      :ok = :gen_tcp.send(socket, logon([{"56", "NOBODY"}]))

      assert [reply] = received(socket)
      assert tag(reply, "35") == "5"
      assert tag(reply, "58") =~ "NOBODY"
    end

    test "logs out a first message that is not a Logon", %{opts: opts} do
      socket = connect(start_server(opts))
      :ok = :gen_tcp.send(socket, build("0", []))

      assert [reply] = received(socket)
      assert tag(reply, "35") == "5"
      assert tag(reply, "58") =~ "Logon"
    end

    test "logs out a second connection claiming a session already open", %{opts: opts} do
      port = start_server(opts)

      first = connect(port)
      :ok = :gen_tcp.send(first, logon())
      assert [_reply] = received(first)

      second = connect(port)
      :ok = :gen_tcp.send(second, logon())

      assert [reply] = received(second)
      assert tag(reply, "35") == "5"
      assert tag(reply, "58") =~ "already connected"
    end

    test "requires credentials a session declares", %{opts: opts} do
      opts =
        Keyword.put(opts, :sessions, [
          [
            connection_id: "acme",
            sender_comp_id: "ACCEPTOR",
            target_comp_id: "INITIATOR",
            username: "trader",
            password: "secret"
          ]
        ])

      socket = connect(start_server(opts))
      :ok = :gen_tcp.send(socket, logon([{"553", "trader"}, {"554", "wrong"}]))

      assert [reply] = received(socket)
      assert tag(reply, "35") == "5"
      assert tag(reply, "58") =~ "credentials"
    end
  end

  describe "an established session" do
    setup %{opts: opts} do
      port = start_server(opts)
      socket = connect(port)
      :ok = :gen_tcp.send(socket, logon())
      assert [_reply] = received(socket)

      {:ok, socket: socket}
    end

    test "answers a TestRequest with a Heartbeat", %{socket: socket} do
      :ok = :gen_tcp.send(socket, build("1", [{"34", "2"}, {"112", "probe"}]))

      assert [reply] = received(socket)
      assert tag(reply, "35") == "0"
      assert tag(reply, "112") == "probe"
    end

    test "delivers an application message to a subscriber", %{
      socket: socket,
      server_id: server_id
    } do
      [session] = Server.session_pids(server_id)
      :ok = Session.subscribe(session, self(), "D")

      :ok =
        :gen_tcp.send(
          socket,
          build("D", [
            {"34", "2"},
            {"11", "ORD1"},
            {"55", "EUR/USD"},
            {"54", "1"},
            {"60", stamp()},
            {"40", "1"}
          ])
        )

      assert_receive {:fix, "D", raw, meta}, 1000
      assert tag(raw, "11") == "ORD1"
      assert meta.connection_id == "acme"
    end

    test "sends a message the application hands it", %{socket: socket, server_id: server_id} do
      [session] = Server.session_pids(server_id)

      :ok =
        Session.send_message(
          session,
          {"8", [{37, "ORD1"}, {17, "EXEC1"}, {150, "0"}, {39, "0"}, {55, "EUR/USD"}]}
        )

      assert [report] = received(socket)
      assert tag(report, "35") == "8"
      assert tag(report, "37") == "ORD1"
    end

    test "rejects a message from an unexpected counterparty and ends the session", %{
      socket: socket
    } do
      :ok = :gen_tcp.send(socket, build("0", [{"34", "2"}, {"49", "STRANGER"}]))

      assert [reject, logout] = received(socket)
      assert tag(reject, "35") == "3"
      assert tag(reject, "373") == "9"
      assert tag(logout, "35") == "5"
    end

    test "rejects an undefined message type and stays up", %{socket: socket} do
      :ok = :gen_tcp.send(socket, build("ZZ", [{"34", "2"}]))

      assert [reject] = received(socket)
      assert tag(reject, "35") == "3"
      assert tag(reject, "373") == "11"

      :ok = :gen_tcp.send(socket, build("1", [{"34", "3"}, {"112", "still-here"}]))
      assert [heartbeat] = received(socket)
      assert tag(heartbeat, "112") == "still-here"
    end

    test "acknowledges a Logout and closes", %{socket: socket, server_id: server_id} do
      :ok = :gen_tcp.send(socket, build("5", [{"34", "2"}, {"58", "done"}]))

      assert [reply] = received(socket)
      assert tag(reply, "35") == "5"

      Process.sleep(100)
      assert Server.session_pids(server_id) == []
    end
  end

  describe "configuration errors" do
    test "a missing server id is refused without starting anything", %{opts: opts} do
      assert {:error, {:invalid_config, reason}} =
               Server.start_link(Keyword.delete(opts, :server_id))

      assert reason =~ "server_id"
    end

    test "an out-of-range port is refused", %{opts: opts} do
      assert {:error, {:invalid_config, reason}} =
               Server.start_link(Keyword.put(opts, :port, 99_999))

      assert reason =~ "port"
    end

    test "an empty session list is refused", %{opts: opts} do
      assert {:error, {:invalid_config, reason}} =
               Server.start_link(Keyword.put(opts, :sessions, []))

      assert reason =~ "sessions"
    end

    test "a session missing its comp ids is refused", %{opts: opts} do
      opts = Keyword.put(opts, :sessions, [[connection_id: "acme", sender_comp_id: "ACCEPTOR"]])

      assert {:error, {:invalid_config, reason}} = Server.start_link(opts)
      assert reason =~ "target_comp_id"
    end

    test "an unloadable dictionary is refused", %{opts: opts} do
      opts = Keyword.put(opts, :spec_file, "/nonexistent/spec.xml")

      assert {:error, {:invalid_config, reason}} = Server.start_link(opts)
      assert reason =~ "dictionary"
    end
  end

  describe "a connection cannot take the listener down" do
    test "a peer that connects and vanishes leaves the server accepting", %{opts: opts} do
      port = start_server(opts)

      vanishing = connect(port)
      :ok = :gen_tcp.close(vanishing)

      socket = connect(port)
      :ok = :gen_tcp.send(socket, logon())

      assert [reply] = received(socket)
      assert tag(reply, "35") == "A"
    end

    test "garbage bytes leave the server accepting", %{opts: opts} do
      port = start_server(opts)

      garbage = connect(port)
      :ok = :gen_tcp.send(garbage, :crypto.strong_rand_bytes(512))

      socket = connect(port)
      :ok = :gen_tcp.send(socket, logon())

      assert [reply] = received(socket)
      assert tag(reply, "35") == "A"
    end

    test "a failed TLS handshake leaves the server accepting", %{opts: opts} do
      rsa_key = {:key, {:rsa, 2048, 65_537}}
      chain = %{root: [rsa_key], intermediates: [], peer: [rsa_key]}
      cert_config = :public_key.pkix_test_data(%{server_chain: chain, client_chain: chain})

      opts =
        opts
        |> Keyword.put(:tls, true)
        |> Keyword.put(:tls_opts, cert_config[:server_config])

      port = start_server(opts)

      plain = connect(port)
      :ok = :gen_tcp.send(plain, "this is not a TLS ClientHello")
      :gen_tcp.close(plain)

      {:ok, socket} =
        :ssl.connect(~c"127.0.0.1", port, [:binary, active: false, verify: :verify_none], 5000)

      :ok = :ssl.send(socket, logon())

      assert [reply] = ssl_received(socket)
      assert tag(reply, "35") == "A"
    end
  end

  describe "concurrent sessions" do
    test "runs many sessions at once, each routed to its own subscriber", %{opts: opts} do
      sessions =
        for index <- 1..8 do
          [
            connection_id: "acme_#{index}",
            sender_comp_id: "ACCEPTOR_#{index}",
            target_comp_id: "INITIATOR"
          ]
        end

      port = start_server(Keyword.put(opts, :sessions, sessions))

      sockets =
        for index <- 1..8 do
          socket = connect(port)
          :ok = :gen_tcp.send(socket, logon([{"56", "ACCEPTOR_#{index}"}]))
          assert [reply] = received(socket)
          assert tag(reply, "35") == "A"
          assert tag(reply, "49") == "ACCEPTOR_#{index}"
          {index, socket}
        end

      assert length(Server.sessions(Keyword.fetch!(opts, :server_id))) == 8

      for {index, socket} <- sockets do
        :ok =
          :gen_tcp.send(
            socket,
            build("1", [{"34", "2"}, {"56", "ACCEPTOR_#{index}"}, {"112", "probe-#{index}"}])
          )
      end

      for {index, socket} <- sockets do
        assert [heartbeat] = received(socket)
        assert tag(heartbeat, "112") == "probe-#{index}"
      end
    end

    test "one session ending leaves the others running", %{opts: opts} do
      sessions =
        for index <- 1..3 do
          [
            connection_id: "acme_#{index}",
            sender_comp_id: "ACCEPTOR_#{index}",
            target_comp_id: "INITIATOR"
          ]
        end

      port = start_server(Keyword.put(opts, :sessions, sessions))

      sockets =
        for index <- 1..3 do
          socket = connect(port)
          :ok = :gen_tcp.send(socket, logon([{"56", "ACCEPTOR_#{index}"}]))
          assert [_reply] = received(socket)
          {index, socket}
        end

      [{_doomed_index, doomed} | survivors] = sockets
      :ok = :gen_tcp.close(doomed)
      Process.sleep(150)

      assert length(Server.sessions(Keyword.fetch!(opts, :server_id))) == 2

      for {index, socket} <- survivors do
        :ok =
          :gen_tcp.send(
            socket,
            build("1", [{"34", "2"}, {"56", "ACCEPTOR_#{index}"}, {"112", "alive"}])
          )

        assert [heartbeat] = received(socket)
        assert tag(heartbeat, "112") == "alive"
      end
    end
  end

  describe "per-session handlers" do
    defmodule EchoHandler do
      @moduledoc false
      use GenServer

      def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

      @impl true
      def init(opts) do
        send(Keyword.fetch!(opts, :test_pid), {:handler_started, self()})
        {:ok, opts}
      end
    end

    test "starts the handlers a matched session declares", %{opts: opts} do
      opts =
        opts
        |> Keyword.put(:test_pid, self())
        |> Keyword.put(:sessions, [
          [
            connection_id: "acme",
            sender_comp_id: "ACCEPTOR",
            target_comp_id: "INITIATOR",
            handlers: [EchoHandler]
          ]
        ])

      socket = connect(start_server(opts))
      :ok = :gen_tcp.send(socket, logon())

      assert_receive {:handler_started, handler}, 1000
      assert [_reply] = received(socket)
      assert Process.alive?(handler)
    end

    test "a refused Logon starts no handlers", %{opts: opts} do
      opts =
        opts
        |> Keyword.put(:test_pid, self())
        |> Keyword.put(:sessions, [
          [
            connection_id: "acme",
            sender_comp_id: "ACCEPTOR",
            target_comp_id: "INITIATOR",
            handlers: [EchoHandler]
          ]
        ])

      socket = connect(start_server(opts))
      :ok = :gen_tcp.send(socket, logon([{"56", "NOBODY"}]))

      assert [reply] = received(socket)
      assert tag(reply, "35") == "5"
      refute_receive {:handler_started, _pid}, 200
    end
  end

  describe "logon timeout" do
    test "closes a connection that never sends a Logon", %{opts: opts} do
      socket = connect(start_server(opts))

      assert :gen_tcp.recv(socket, 0, 200) == {:error, :timeout}
    end
  end

  describe "TLS transport" do
    test "accepts a TLS session and runs the protocol over it", %{opts: opts} do
      rsa_key = {:key, {:rsa, 2048, 65_537}}
      chain = %{root: [rsa_key], intermediates: [], peer: [rsa_key]}
      cert_config = :public_key.pkix_test_data(%{server_chain: chain, client_chain: chain})

      opts =
        opts
        |> Keyword.put(:tls, true)
        |> Keyword.put(:tls_opts, cert_config[:server_config])

      port = start_server(opts)

      {:ok, socket} =
        :ssl.connect(~c"127.0.0.1", port, [:binary, active: false, verify: :verify_none], 5000)

      :ok = :ssl.send(socket, logon())

      assert [reply] = ssl_received(socket)
      assert tag(reply, "35") == "A"

      :ok = :ssl.send(socket, build("1", [{"34", "2"}, {"112", "tls-probe"}]))

      assert [heartbeat] = ssl_received(socket)
      assert tag(heartbeat, "112") == "tls-probe"
    end
  end

  describe "stopping the server" do
    test "stop/1 ends the listener and its sessions", %{opts: opts, server_id: server_id} do
      port = start_server(opts)
      socket = connect(port)
      :ok = :gen_tcp.send(socket, logon())
      assert [_reply] = received(socket)
      assert [session] = Server.session_pids(server_id)

      reference = Process.monitor(session)
      :ok = Server.stop(server_id)

      assert_receive {:DOWN, ^reference, :process, _pid, _reason}, 2000
      assert {:error, :econnrefused} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary], 500)
    end

    test "stop/1 on a server that was never started is a no-op" do
      assert Server.stop("never_started_#{System.unique_integer([:positive])}") == :ok
    end
  end

  describe "sequence recovery on the acceptor" do
    setup %{opts: opts} do
      opts = Keyword.put(opts, :sequence_recovery, true)
      port = start_server(opts)
      socket = connect(port)
      :ok = :gen_tcp.send(socket, logon())
      assert [_reply] = received(socket)

      {:ok, socket: socket}
    end

    test "asks for a resend when a message arrives ahead of the expected number", %{
      socket: socket
    } do
      :ok = :gen_tcp.send(socket, build("0", [{"34", "6"}]))

      assert [request] = received(socket)
      assert tag(request, "35") == "2"
      assert tag(request, "7") == "2"
      assert tag(request, "16") == "5"
    end

    test "holds messages behind a gap until it is filled", %{socket: socket, server_id: server_id} do
      [session] = Server.session_pids(server_id)
      :ok = Session.subscribe(session, self(), "W")

      :ok = :gen_tcp.send(socket, build("W", [{"34", "4"}, {"55", "LATE"}]))
      refute_receive {:fix, "W", _raw, _meta}, 200

      for {seq, symbol} <- [{2, "FIRST"}, {3, "SECOND"}] do
        :ok = :gen_tcp.send(socket, build("W", [{"34", "#{seq}"}, {"55", symbol}]))
      end

      assert_receive {:fix, "W", first, _meta}, 1000
      assert_receive {:fix, "W", second, _meta}, 1000
      assert_receive {:fix, "W", third, _meta}, 1000

      assert [tag(first, "55"), tag(second, "55"), tag(third, "55")] == [
               "FIRST",
               "SECOND",
               "LATE"
             ]
    end

    test "replays application messages when the initiator asks", %{
      socket: socket,
      server_id: server_id
    } do
      [session] = Server.session_pids(server_id)

      :ok = Session.send_message(session, {"W", [{55, "EUR/USD"}]})
      assert [_snapshot] = received(socket)

      :ok = :gen_tcp.send(socket, build("2", [{"34", "2"}, {"7", "1"}, {"16", "0"}]))

      assert [gap_fill, replayed] = received(socket)
      assert tag(gap_fill, "35") == "4"
      assert tag(gap_fill, "123") == "Y"
      assert tag(replayed, "35") == "W"
      assert tag(replayed, "43") == "Y"
      assert tag(replayed, "55") == "EUR/USD"
    end
  end

  describe "a handler that crashes" do
    defmodule CrashingHandler do
      @moduledoc false
      use GenServer

      def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

      @impl true
      def init(opts) do
        send(Keyword.fetch!(opts, :test_pid), {:handler_started, self()})
        {:ok, opts}
      end

      @impl true
      def handle_cast(:crash, _state), do: raise("handler failed")
    end

    test "takes its session down with it", %{opts: opts, server_id: server_id} do
      opts =
        opts
        |> Keyword.put(:test_pid, self())
        |> Keyword.put(:sessions, [
          [
            connection_id: "acme",
            sender_comp_id: "ACCEPTOR",
            target_comp_id: "INITIATOR",
            handlers: [CrashingHandler]
          ]
        ])

      port = start_server(opts)
      socket = connect(port)
      :ok = :gen_tcp.send(socket, logon())

      assert_receive {:handler_started, handler}, 1000
      assert [_reply] = received(socket)
      assert [session] = Server.session_pids(server_id)

      reference = Process.monitor(session)
      GenServer.cast(handler, :crash)

      assert_receive {:DOWN, ^reference, :process, _pid, _reason}, 2000
      assert Server.session_pids(server_id) == []
    end

    test "the listener keeps accepting after a session dies that way", %{opts: opts} do
      opts =
        opts
        |> Keyword.put(:test_pid, self())
        |> Keyword.put(:sessions, [
          [
            connection_id: "acme",
            sender_comp_id: "ACCEPTOR",
            target_comp_id: "INITIATOR",
            handlers: [CrashingHandler]
          ]
        ])

      port = start_server(opts)
      first = connect(port)
      :ok = :gen_tcp.send(first, logon())
      assert_receive {:handler_started, handler}, 1000
      assert [_reply] = received(first)

      GenServer.cast(handler, :crash)
      Process.sleep(200)

      second = connect(port)
      :ok = :gen_tcp.send(second, logon())
      assert_receive {:handler_started, _another}, 1000
      assert [reply] = received(second)
      assert tag(reply, "35") == "A"
    end
  end

  describe "the initiator and acceptor together" do
    test "FixAlchemy.Client logs into FixAlchemy.Server", %{opts: opts} do
      port = start_server(opts)
      connection_id = "client_#{System.unique_integer([:positive])}"

      client_opts = [
        connection_id: connection_id,
        host: "127.0.0.1",
        port: port,
        sender_comp_id: "INITIATOR",
        target_comp_id: "ACCEPTOR",
        heartbeat_interval: 30,
        reset_seq_number: "Y",
        spec_file: @spec_file
      ]

      start_supervised!({FixAlchemy.SessionSupervisor, client_opts}, restart: :temporary)

      assert eventually(fn ->
               match?(%{state: :logged_in}, FixAlchemy.SessionStatus.get(connection_id, :trading))
             end)
    end
  end

  defp eventually(check, attempts \\ 50) do
    cond do
      check.() -> true
      attempts == 0 -> false
      true -> Process.sleep(50) && eventually(check, attempts - 1)
    end
  end
end
