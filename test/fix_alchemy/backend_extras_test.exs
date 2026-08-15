defmodule FixAlchemy.BackendExtrasTest do
  @moduledoc """
  Per-connection extras run alongside a session and call into it by name.

  A session is named by the connection's own config and only carries the name
  `:trading` when the config leaves it unnamed under the flat host/port
  settings. An extra that assumes `:trading` therefore calls a name nothing is
  registered under, so the name of the session it was started for is given to
  it.
  """

  use ExUnit.Case

  alias FixAlchemy.FakeFixServer

  @spec_file Path.join([__DIR__, "..", "..", "examples", "specs", "FIX44.xml"])

  defmodule ExtrasBackend do
    use FixAlchemy.Backend

    @impl FixAlchemy.Backend
    def backend_config do
      %{FixAlchemy.Backend.default_config() | id: :extras_test, name: "Extras Test"}
    end

    @impl FixAlchemy.Backend
    def start_extras(connection_id, config) do
      send(:backend_extras_listener, {:extras, connection_id, config})
      :ok
    end
  end

  setup do
    Process.register(self(), :backend_extras_listener)
    {:ok, server} = FakeFixServer.start_link(self())
    connection_id = "extras_#{System.unique_integer([:positive])}"

    on_exit(fn -> FixAlchemy.Backend.disconnect(ExtrasBackend, connection_id) end)

    shared = [
      host: "127.0.0.1",
      port: FakeFixServer.port(server),
      username: "user",
      target_comp_id: "FAKE",
      spec_file: @spec_file,
      heartbeat_interval: 1
    ]

    {:ok, connection_id: connection_id, shared: shared}
  end

  defp connect(connection_id, config) do
    FixAlchemy.Backend.connect(ExtrasBackend, connection_id, config)
  end

  test "the trading session's name is given to the extras", ctx do
    config =
      ctx.shared ++
        [sessions: [%{name: "primary", roles: ["trading"], sender_comp_id: "S"}]]

    assert {:ok, _pid} = connect(ctx.connection_id, config)

    assert_receive {:extras, connection_id, given}, 2000
    assert connection_id == ctx.connection_id

    assert Keyword.get(given, :session_name) == "primary",
           "extras must be told the session they can call, not left to guess :trading"
  end

  test "an unnamed session under the flat settings is still named", ctx do
    assert {:ok, _pid} = connect(ctx.connection_id, ctx.shared ++ [sender_comp_id: "S"])

    assert_receive {:extras, _connection_id, given}, 2000
    assert Keyword.get(given, :session_name) == :trading
  end

  test "the name given is the one the session registered under", ctx do
    config =
      ctx.shared ++
        [
          sessions: [
            %{name: "quotes", roles: ["market_data"], sender_comp_id: "M"},
            %{name: "orders", roles: ["trading"], sender_comp_id: "O"}
          ]
        ]

    assert {:ok, _pid} = connect(ctx.connection_id, config)

    assert_receive {:extras, _connection_id, given}, 2000
    session_name = Keyword.get(given, :session_name)

    assert session_name == "orders"

    assert Registry.lookup(FixAlchemy.Registry, {ctx.connection_id, session_name}) != [],
           "the name handed to the extras must be one the registry answers"
  end
end
