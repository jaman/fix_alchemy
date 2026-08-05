defmodule FixAlchemy.SessionDirectoryTest do
  use ExUnit.Case

  alias FixAlchemy.Backend
  alias FixAlchemy.FakeFixServer
  alias FixAlchemy.SessionDirectory
  alias FixAlchemy.SessionSupervisor

  @spec_file Path.join([__DIR__, "..", "..", "examples", "specs", "FIX44.xml"])

  setup do
    {:ok, server} = FakeFixServer.start_link(self())
    connection_id = "dir_#{System.unique_integer([:positive])}"

    base = [
      connection_id: connection_id,
      host: "127.0.0.1",
      port: FakeFixServer.port(server),
      username: "user",
      target_comp_id: "FAKE",
      spec_file: @spec_file,
      heartbeat_interval: 1
    ]

    {:ok, connection_id: connection_id, base: base}
  end

  defp start_session(base, name, roles, comp_id) do
    opts =
      base
      |> Keyword.merge(session_name: name, session_roles: roles, sender_comp_id: comp_id)

    start_supervised!({SessionSupervisor, opts}, id: {:session, name}, restart: :temporary)
    assert_receive :fix_server_connected, 2000
  end

  test "lists every running session with the roles it serves", ctx do
    start_session(ctx.base, "order", [:trading], "ACME_ORD")
    start_session(ctx.base, "quote", [:market_data], "ACME_MD")

    assert SessionDirectory.sessions(ctx.connection_id) == [
             {"order", [:trading]},
             {"quote", [:market_data]}
           ]

    assert SessionDirectory.names(ctx.connection_id) == ["order", "quote"]
    assert SessionDirectory.roles(ctx.connection_id, "quote") == [:market_data]
  end

  test "resolves a role to the session declaring it", ctx do
    start_session(ctx.base, "order", [:trading], "ACME_ORD")
    start_session(ctx.base, "quote", [:market_data], "ACME_MD")

    assert SessionDirectory.resolve(ctx.connection_id, :market_data) == {:ok, "quote"}
    assert SessionDirectory.resolve(ctx.connection_id, :trading) == {:ok, "order"}
  end

  test "falls back to the trading session for a role nothing declares", ctx do
    start_session(ctx.base, "order", [:trading], "ACME_ORD")

    assert SessionDirectory.resolve(ctx.connection_id, :market_data) == {:ok, "order"}
    assert SessionDirectory.resolve(ctx.connection_id, :drop_copy) == {:ok, "order"}
  end

  test "resolves nothing for a connection running no session" do
    assert SessionDirectory.resolve("absent", :trading) == :error
    assert SessionDirectory.names("absent") == []
    assert SessionDirectory.roles("absent", :trading) == []
  end

  test "keeps one connection's sessions out of another's", ctx do
    start_session(ctx.base, "order", [:trading], "ACME_ORD")

    other = Keyword.put(ctx.base, :connection_id, "#{ctx.connection_id}_other")
    start_session(other, "elsewhere", [:trading], "OTHER")

    assert SessionDirectory.names(ctx.connection_id) == ["order"]
  end

  describe "with_client/3" do
    test "reaches the session serving the role", ctx do
      start_session(ctx.base, "order", [:trading], "ACME_ORD")
      start_session(ctx.base, "quote", [:market_data], "ACME_MD")

      [{trading_pid, _}] = Registry.lookup(FixAlchemy.Registry, {ctx.connection_id, "order"})
      [{md_pid, _}] = Registry.lookup(FixAlchemy.Registry, {ctx.connection_id, "quote"})

      assert Backend.with_client(ctx.connection_id, & &1) == trading_pid
      assert Backend.with_client(ctx.connection_id, :market_data, & &1) == md_pid
    end

    test "rides the trading session when no session serves the role", ctx do
      start_session(ctx.base, "order", [:trading], "ACME_ORD")

      [{trading_pid, _}] = Registry.lookup(FixAlchemy.Registry, {ctx.connection_id, "order"})

      assert Backend.with_client(ctx.connection_id, :market_data, & &1) == trading_pid
    end

    test "says so when the connection runs nothing" do
      assert Backend.with_client("absent", & &1) == {:error, :not_found}
    end

    test "says so when no session serves the role asked for", ctx do
      start_session(ctx.base, "quote", [:market_data], "ACME_MD")

      assert Backend.with_client(ctx.connection_id, & &1) ==
               {:error, {:no_session_for_role, :trading}}
    end
  end
end
