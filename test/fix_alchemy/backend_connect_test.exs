defmodule FixAlchemy.BackendConnectTest do
  use ExUnit.Case

  alias FixAlchemy.FakeFixServer
  alias FixAlchemy.SessionDirectory
  alias FixAlchemy.TradingBackend

  @spec_file Path.join([__DIR__, "..", "..", "examples", "specs", "FIX44.xml"])

  setup do
    {:ok, server} = FakeFixServer.start_link(self())
    connection_id = "connect_#{System.unique_integer([:positive])}"
    on_exit(fn -> TradingBackend.disconnect(connection_id) end)

    shared = [
      host: "127.0.0.1",
      port: FakeFixServer.port(server),
      username: "user",
      target_comp_id: "FAKE",
      spec_file: @spec_file,
      heartbeat_interval: 1
    ]

    {:ok, connection_id: connection_id, shared: shared, server: server}
  end

  test "disconnecting a logged-in session sends Logout before closing", ctx do
    config =
      ctx.shared ++ [sessions: [%{name: "trading", roles: ["trading"], sender_comp_id: "S"}]]

    assert {:ok, _pid} = TradingBackend.connect(ctx.connection_id, config)

    assert_receive {:server_received, logon}, 3000
    assert FixAlchemy.Parser.extract_msg_type(logon) == "A"

    FakeFixServer.send_raw(ctx.server, FakeFixServer.build("A", [{"98", "0"}, {"108", "1"}]))

    assert eventually(fn ->
             match?({:ok, _}, SessionDirectory.resolve(ctx.connection_id, :trading))
           end)

    assert eventually(fn ->
             FixAlchemy.Client.milestone_reached?(client(ctx.connection_id, "trading"), :ready)
           end)

    assert TradingBackend.disconnect(ctx.connection_id) == :ok

    assert await_msg_type("5", 3000), "no Logout (35=5) reached the venue on disconnect"
  end

  defp await_msg_type(type, timeout) do
    receive do
      {:server_received, message} ->
        if FixAlchemy.Parser.extract_msg_type(message) == type,
          do: true,
          else: await_msg_type(type, timeout)
    after
      timeout -> false
    end
  end

  test "a session stored with string keys connects and disconnects", ctx do
    config =
      ctx.shared ++
        [
          sessions: [
            %{
              "name" => "trading",
              "overrides" => %{},
              "roles" => ["trading", "market_data"],
              "sender_comp_id" => "JamminJ"
            }
          ]
        ]

    assert {:ok, _pid} = TradingBackend.connect(ctx.connection_id, config)
    assert SessionDirectory.names(ctx.connection_id) != []

    assert TradingBackend.disconnect(ctx.connection_id) == :ok
    assert eventually(fn -> SessionDirectory.names(ctx.connection_id) == [] end)

    assert eventually(fn ->
             Registry.select(FixAlchemy.Registry, [
               {{{ctx.connection_id, :_, :_}, :_, :_}, [], [:"$_"]}
             ]) == []
           end)
  end

  test "starts one session per declared row, named and rolled as declared", ctx do
    config =
      ctx.shared ++
        [
          sessions: [
            %{name: "order", roles: ["trading"], sender_comp_id: "ACME_ORD"},
            %{name: "quote", roles: ["market_data"], sender_comp_id: "ACME_MD"},
            %{name: "dropcopy", roles: ["drop_copy"], sender_comp_id: "ACME_DC"}
          ]
        ]

    assert {:ok, pid} = TradingBackend.connect(ctx.connection_id, config)
    assert is_pid(pid)

    assert SessionDirectory.sessions(ctx.connection_id) == [
             {"dropcopy", [:drop_copy]},
             {"order", [:trading]},
             {"quote", [:market_data]}
           ]

    assert {:ok, %{sessions: sessions}} = TradingBackend.get_status(ctx.connection_id)
    assert Map.keys(sessions) |> Enum.sort() == ["dropcopy", "order", "quote"]
  end

  test "a session's override reaches its client and no other", ctx do
    {:ok, other} = FakeFixServer.start_link(self())
    other_port = FakeFixServer.port(other)

    config =
      ctx.shared ++
        [
          sessions: [
            %{name: "order", roles: ["trading"], sender_comp_id: "ACME_ORD"},
            %{
              name: "quote",
              roles: ["market_data"],
              sender_comp_id: "ACME_MD",
              overrides: %{"port" => to_string(other_port)}
            }
          ]
        ]

    assert {:ok, _pid} = TradingBackend.connect(ctx.connection_id, config)

    assert %{port: ^other_port} =
             :sys.get_state(client(ctx.connection_id, "quote"))

    shared_port = ctx.shared[:port]
    assert %{port: ^shared_port} = :sys.get_state(client(ctx.connection_id, "order"))
  end

  test "a config stored as the two flat groups starts the same sessions as before", ctx do
    {:ok, md_server} = FakeFixServer.start_link(self())

    config =
      ctx.shared ++
        [
          sender_comp_id: "CLIENT",
          host_md: "127.0.0.1",
          port_md: FakeFixServer.port(md_server),
          sender_comp_id_md: "CLIENT_MD"
        ]

    assert {:ok, _pid} = TradingBackend.connect(ctx.connection_id, config)

    assert SessionDirectory.sessions(ctx.connection_id) == [
             {:md, [:market_data]},
             {:trading, [:trading]}
           ]
  end

  test "a config with only the trading group serves market data from it", ctx do
    config = ctx.shared ++ [sender_comp_id: "CLIENT"]

    assert {:ok, _pid} = TradingBackend.connect(ctx.connection_id, config)
    assert SessionDirectory.resolve(ctx.connection_id, :market_data) == {:ok, :trading}
  end

  test "refuses a config naming no usable session", ctx do
    assert TradingBackend.connect(ctx.connection_id, ctx.shared) ==
             {:error, :no_session_configured}
  end

  test "disconnect stops every session whatever it is named", ctx do
    config =
      ctx.shared ++
        [
          sessions: [
            %{name: "order", roles: ["trading"], sender_comp_id: "ACME_ORD"},
            %{name: "ops", roles: ["ops"], sender_comp_id: "ACME_OPS"}
          ]
        ]

    assert {:ok, _pid} = TradingBackend.connect(ctx.connection_id, config)
    assert length(SessionDirectory.names(ctx.connection_id)) == 2

    assert TradingBackend.disconnect(ctx.connection_id) == :ok

    assert eventually(fn -> SessionDirectory.names(ctx.connection_id) == [] end)
    assert TradingBackend.get_status(ctx.connection_id) == {:error, :not_found}
  end

  defp eventually(fun, attempts \\ 40) do
    cond do
      fun.() -> true
      attempts == 0 -> false
      true -> Process.sleep(25) && eventually(fun, attempts - 1)
    end
  end

  defp client(connection_id, name) do
    [{pid, _}] = Registry.lookup(FixAlchemy.Registry, {connection_id, name})
    pid
  end
end
