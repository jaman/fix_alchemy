defmodule FixAlchemy.BackendSessionTest do
  use ExUnit.Case

  alias FixAlchemy.FakeFixServer
  alias FixAlchemy.Parser
  alias FixAlchemy.Portfolio
  alias FixAlchemy.SessionSupervisor
  alias FixAlchemy.Trading

  @spec_file Path.join([__DIR__, "..", "..", "examples", "specs", "FIX44.xml"])

  setup do
    {:ok, server} = FakeFixServer.start_link(self())
    port = FakeFixServer.port(server)
    connection_id = "fix_#{System.unique_integer([:positive])}"

    opts = [
      connection_id: connection_id,
      host: "127.0.0.1",
      port: port,
      username: "user",
      password: "pass",
      sender_comp_id: "TESTCLIENT",
      target_comp_id: "FAKE",
      account: "ACC1",
      user_on_login: true,
      heartbeat_interval: 1,
      spec_file: @spec_file,
      handlers: [
        FixAlchemy.Session.Plain,
        FixAlchemy.MarketData.Plain,
        FixAlchemy.Portfolio.Plain
      ]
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

  defp eventually(fun, attempts \\ 60) do
    case {fun.(), attempts} do
      {true, _} -> :ok
      {false, 0} -> flunk("condition never became true")
      {false, _} -> Process.sleep(50) && eventually(fun, attempts - 1)
    end
  end

  describe "plain-FIX login" do
    test "is ready on logon with no broker handshake (no BE/BB)", ctx do
      start_session(ctx.opts)
      client = client_pid(ctx.connection_id)

      Trading.subscribe_market_data(client, ["EUR/USD"])
      complete_logon(ctx.server)

      request = await_message(&(Parser.extract_msg_type(&1) == "V"))
      assert String.contains?(request, "55=EUR/USD")

      refute_message(&(Parser.extract_msg_type(&1) in ["BE", "BB"]), 300)
    end

    test "asks the venue for its instruments", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)

      request = await_message(&(Parser.extract_msg_type(&1) == "x"))
      assert String.contains?(request, "559=4")
      assert String.contains?(request, "320=")
    end

    test "asks for no instruments when the session declines them", ctx do
      ctx.opts |> Keyword.put(:request_security_list, false) |> start_session()
      complete_logon(ctx.server)

      refute_message(&(Parser.extract_msg_type(&1) == "x"), 300)
    end

    test "announces the instruments the venue answers with", ctx do
      Application.put_env(:fix_alchemy, :pubsub, __MODULE__.Relay)
      on_exit(fn -> Application.delete_env(:fix_alchemy, :pubsub) end)

      ctx.opts |> Keyword.put(:pubsub_module, self()) |> start_session()
      complete_logon(ctx.server)
      await_message(&(Parser.extract_msg_type(&1) == "x"))

      FakeFixServer.send_raw(
        ctx.server,
        FakeFixServer.build("y", [{"146", "2"}, {"55", "EUR/USD"}, {"55", "USD/JPY"}])
      )

      connection_id = ctx.connection_id
      topic = "instruments:#{connection_id}"

      assert_receive {^topic, {:instruments_update, ^connection_id, instruments}}, 2000
      assert "EUR/USD" in instruments
      assert "USD/JPY" in instruments
    end
  end

  defmodule Relay do
    @moduledoc false

    @behaviour FixAlchemy.PubSub

    @impl FixAlchemy.PubSub
    def broadcast(server, topic, message) do
      send(server, {topic, message})
      :ok
    end
  end

  describe "market data" do
    test "a streaming quote lands in the MarketData process", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)
      client = client_pid(ctx.connection_id)

      quote_msg =
        FakeFixServer.build("X", [
          {"268", "2"},
          {"279", "1"},
          {"269", "0"},
          {"55", "EUR/USD"},
          {"270", "1.0828"},
          {"279", "1"},
          {"269", "1"},
          {"55", "EUR/USD"},
          {"270", "1.0829"}
        ])

      FakeFixServer.send_raw(ctx.server, quote_msg)

      eventually(fn ->
        case Trading.get_instrument(client, "EUR/USD") do
          %{bid: "1.0828", ask: "1.0829"} -> true
          _ -> false
        end
      end)
    end
  end

  describe "accounts" do
    defp report_account(server, account) do
      FakeFixServer.send_raw(
        server,
        FakeFixServer.build("8", [
          {"1", account},
          {"11", "ORD_#{account}"},
          {"37", "SRV_#{account}"},
          {"39", "2"},
          {"150", "F"},
          {"151", "0"},
          {"14", "1000"},
          {"55", "EUR/USD"},
          {"54", "1"}
        ])
      )
    end

    test "the configured account stands in until the venue names one", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)

      assert FixAlchemy.TradingBackend.list_accounts(ctx.connection_id) == {:ok, ["ACC1"]}
      assert FixAlchemy.TradingBackend.get_active_account(ctx.connection_id) == {:ok, "ACC1"}
    end

    test "the accounts the venue names replace it", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)

      report_account(ctx.server, "ACC_A")
      report_account(ctx.server, "ACC_B")

      eventually(fn ->
        FixAlchemy.TradingBackend.list_accounts(ctx.connection_id) == {:ok, ["ACC_A", "ACC_B"]}
      end)

      assert FixAlchemy.TradingBackend.get_active_account(ctx.connection_id) == {:ok, "ACC_A"}

      assert FixAlchemy.TradingBackend.set_active_account(ctx.connection_id, "ACC1") ==
               {:error, :unknown_account}
    end

    test "the selected account is what subsequent orders carry", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)
      client = client_pid(ctx.connection_id)

      report_account(ctx.server, "ACC_A")
      report_account(ctx.server, "ACC_B")

      eventually(fn ->
        FixAlchemy.TradingBackend.list_accounts(ctx.connection_id) == {:ok, ["ACC_A", "ACC_B"]}
      end)

      assert FixAlchemy.TradingBackend.set_active_account(ctx.connection_id, "ACC_B") == :ok
      assert FixAlchemy.TradingBackend.get_active_account(ctx.connection_id) == {:ok, "ACC_B"}

      :ok = Trading.order(client, "EUR/USD", 1000, :buy)

      order = await_message(&(Parser.extract_msg_type(&1) == "D"))
      assert {"1", "ACC_B"} in Parser.split_fields(order)
    end

    test "an order naming its own account goes to that one", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)
      client = client_pid(ctx.connection_id)

      report_account(ctx.server, "ACC_A")
      report_account(ctx.server, "ACC_B")

      eventually(fn ->
        FixAlchemy.TradingBackend.list_accounts(ctx.connection_id) == {:ok, ["ACC_A", "ACC_B"]}
      end)

      assert FixAlchemy.TradingBackend.set_active_account(ctx.connection_id, "ACC_B") == :ok

      :ok = Trading.order(client, "EUR/USD", 1000, :buy, account: "ACC_A")

      order = await_message(&(Parser.extract_msg_type(&1) == "D"))
      assert {"1", "ACC_A"} in Parser.split_fields(order)
    end
  end

  describe "order tracking" do
    test "tracks a working order from an ExecutionReport and drops it when filled", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)

      FakeFixServer.send_raw(
        ctx.server,
        FakeFixServer.build("8", [
          {"11", "ORD1"},
          {"37", "SRV1"},
          {"39", "0"},
          {"150", "0"},
          {"151", "1000"},
          {"55", "EUR/USD"},
          {"54", "1"},
          {"38", "1000"}
        ])
      )

      eventually(fn ->
        Map.has_key?(Portfolio.get_orders(ctx.connection_id, :trading), "ORD1")
      end)

      FakeFixServer.send_raw(
        ctx.server,
        FakeFixServer.build("8", [
          {"11", "ORD1"},
          {"37", "SRV1"},
          {"39", "2"},
          {"150", "F"},
          {"151", "0"},
          {"14", "1000"},
          {"55", "EUR/USD"},
          {"54", "1"}
        ])
      )

      eventually(fn -> Portfolio.get_orders(ctx.connection_id, :trading) == %{} end)
    end

    test "cancelling a tracked order supplies its OrderID (tag 37)", ctx do
      start_session(ctx.opts)
      complete_logon(ctx.server)
      client = client_pid(ctx.connection_id)

      FakeFixServer.send_raw(
        ctx.server,
        FakeFixServer.build("8", [
          {"11", "EUR/USD_123"},
          {"37", "SRV99"},
          {"39", "0"},
          {"150", "0"},
          {"151", "1000"},
          {"55", "EUR/USD"},
          {"54", "1"},
          {"38", "1000"}
        ])
      )

      eventually(fn -> Trading.get_order(client, "SRV99") != nil end)

      :ok = Trading.cancel_order(client, "SRV99")

      cancel = await_message(&(Parser.extract_msg_type(&1) == "F"))
      fields = Parser.split_fields(cancel)

      assert {"37", "SRV99"} in fields
      assert {"41", "EUR/USD_123"} in fields
    end
  end
end
