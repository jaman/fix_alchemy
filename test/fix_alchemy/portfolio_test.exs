defmodule FixAlchemy.PortfolioTest do
  use ExUnit.Case

  alias FixAlchemy.Portfolio

  @spec_file Path.join([__DIR__, "..", "..", "examples", "specs", "FIX44.xml"])
  @soh <<1>>

  defmodule BlotterPortfolio do
    @moduledoc false

    use FixAlchemy.Portfolio

    @impl FixAlchemy.Portfolio
    def subscribed_types, do: super() ++ ["AE"]

    @impl FixAlchemy.Portfolio
    def handle_message("AE", raw, _meta, state) do
      trade = raw |> FixAlchemy.Portfolio.decode(state) |> Map.delete(:raw)
      update_in(state.extra, &Map.update(&1, :trades, [trade], fn ts -> [trade | ts] end))
    end

    def handle_message(type, raw, meta, state), do: super(type, raw, meta, state)
  end

  defmodule ToTestProcess do
    @moduledoc false

    @behaviour FixAlchemy.PubSub

    @impl FixAlchemy.PubSub
    def broadcast(server, topic, message) do
      send(server, {topic, message})
      :ok
    end
  end

  setup do
    connection_id = "portfolio_#{System.unique_integer([:positive])}"

    start_supervised!(
      {BlotterPortfolio,
       [connection_id: connection_id, session_name: :trading, spec_file: @spec_file]}
    )

    {:ok, connection_id: connection_id}
  end

  defp start_portfolio(opts) do
    connection_id = "accounts_#{System.unique_integer([:positive])}"

    start_supervised!(
      {FixAlchemy.Portfolio.Plain,
       Keyword.merge(
         [connection_id: connection_id, session_name: :trading, spec_file: @spec_file],
         opts
       )},
      id: connection_id
    )

    connection_id
  end

  defp build_message(msg_type, fields) do
    body =
      ([{"35", msg_type}, {"49", "FAKE"}, {"56", "CLIENT"}] ++ fields)
      |> Enum.map(fn {tag, value} -> "#{tag}=#{value}" end)
      |> Enum.join(@soh)

    body = body <> @soh
    framed = "8=FIX.4.4#{@soh}9=#{byte_size(body)}#{@soh}#{body}"
    framed <> "10=#{FixAlchemy.Parser.calculate_checksum(framed)}#{@soh}"
  end

  defp feed(connection_id, msg_type, fields) do
    [{pid, _}] = Registry.lookup(FixAlchemy.Registry, {connection_id, :trading, :portfolio})
    send(pid, {:fix, msg_type, build_message(msg_type, fields), %{}})
  end

  describe "adapter state in :extra" do
    test "defaults to an empty map", %{connection_id: connection_id} do
      assert Portfolio.get_extra(connection_id, :trading) == %{}
      assert Portfolio.get_extra(connection_id, :trading, :trades) == nil
    end

    test "an adapter accumulates its own state the base does not model", %{
      connection_id: connection_id
    } do
      feed(connection_id, "AE", [{"55", "EUR/USD"}, {"32", "1000"}, {"31", "1.0850"}])
      feed(connection_id, "AE", [{"55", "GBP/USD"}, {"32", "2000"}, {"31", "1.2700"}])

      trades = Portfolio.get_extra(connection_id, :trading, :trades)

      assert length(trades) == 2
      assert Enum.map(trades, & &1.symbol) == ["GBP/USD", "EUR/USD"]
      assert Portfolio.get_extra(connection_id, :trading) |> Map.keys() == [:trades]
    end

    test "adapter state does not disturb the base's own state", %{connection_id: connection_id} do
      feed(connection_id, "AE", [{"55", "EUR/USD"}, {"32", "1000"}])

      assert Portfolio.get_positions(connection_id, :trading) == %{}
      assert Portfolio.get_orders(connection_id, :trading) == %{}
      assert Portfolio.get_account_summary(connection_id, :trading) == nil
    end

    test "the base still tracks orders alongside adapter state", %{connection_id: connection_id} do
      feed(connection_id, "8", [
        {"11", "ORD1"},
        {"39", "0"},
        {"150", "0"},
        {"151", "1000"},
        {"55", "EUR/USD"},
        {"54", "1"}
      ])

      feed(connection_id, "AE", [{"55", "EUR/USD"}, {"32", "1000"}])

      assert %{"ORD1" => _order} = Portfolio.get_orders(connection_id, :trading)
      assert [_trade] = Portfolio.get_extra(connection_id, :trading, :trades)
    end
  end

  describe "accounts" do
    test "the configured account stands in while the venue names none" do
      connection_id = start_portfolio(account: "CONFIGURED")

      assert Portfolio.list_accounts(connection_id, :trading) == ["CONFIGURED"]
      assert Portfolio.get_account(connection_id, :trading) == "CONFIGURED"
    end

    test "no account is known without a configured one and nothing reported" do
      connection_id = start_portfolio([])

      assert Portfolio.list_accounts(connection_id, :trading) == []
      assert Portfolio.get_account(connection_id, :trading) == nil
    end

    test "accounts named on execution reports are collected in the order first seen" do
      connection_id = start_portfolio(account: "CONFIGURED")

      feed(connection_id, "8", [{"1", "ACC_A"}, {"11", "O1"}, {"55", "EUR/USD"}, {"54", "1"}])
      feed(connection_id, "8", [{"1", "ACC_B"}, {"11", "O2"}, {"55", "EUR/USD"}, {"54", "1"}])
      feed(connection_id, "8", [{"1", "ACC_A"}, {"11", "O3"}, {"55", "EUR/USD"}, {"54", "1"}])

      assert Portfolio.list_accounts(connection_id, :trading) == ["ACC_A", "ACC_B"]
      assert Portfolio.get_account(connection_id, :trading) == "ACC_A"
    end

    test "accounts named on position reports are collected too" do
      connection_id = start_portfolio([])

      feed(connection_id, "AP", [{"1", "ACC_P"}, {"55", "EUR/USD"}, {"704", "1000"}])

      assert Portfolio.list_accounts(connection_id, :trading) == ["ACC_P"]
    end

    test "selecting an account decides what orders and account reads use" do
      connection_id = start_portfolio(account: "CONFIGURED")

      feed(connection_id, "8", [{"1", "ACC_A"}, {"11", "O1"}, {"55", "EUR/USD"}, {"54", "1"}])
      feed(connection_id, "8", [{"1", "ACC_B"}, {"11", "O2"}, {"55", "EUR/USD"}, {"54", "1"}])

      assert Portfolio.set_active_account(connection_id, :trading, "ACC_B") == :ok
      assert Portfolio.get_account(connection_id, :trading) == "ACC_B"

      assert Portfolio.get_account_summary(connection_id, :trading).account_id == "ACC_B"
    end

    test "an account the venue has not named is rejected" do
      connection_id = start_portfolio(account: "CONFIGURED")

      assert Portfolio.set_active_account(connection_id, :trading, "ELSEWHERE") ==
               {:error, :unknown_account}

      assert Portfolio.get_account(connection_id, :trading) == "CONFIGURED"
    end
  end

  describe "announcing accounts" do
    setup do
      Application.put_env(:fix_alchemy, :pubsub, ToTestProcess)
      on_exit(fn -> Application.delete_env(:fix_alchemy, :pubsub) end)
      :ok
    end

    test "a newly reported account is published with the account in force" do
      connection_id = start_portfolio(pubsub_module: self())

      feed(connection_id, "8", [{"1", "ACC_A"}, {"11", "O1"}, {"55", "EUR/USD"}, {"54", "1"}])

      assert_receive {"account:" <> ^connection_id, {:account_update, ["ACC_A"], "ACC_A"}}
    end

    test "selecting an account publishes the choice" do
      connection_id = start_portfolio(pubsub_module: self())

      feed(connection_id, "8", [{"1", "ACC_A"}, {"11", "O1"}, {"55", "EUR/USD"}, {"54", "1"}])
      feed(connection_id, "8", [{"1", "ACC_B"}, {"11", "O2"}, {"55", "EUR/USD"}, {"54", "1"}])

      assert Portfolio.set_active_account(connection_id, :trading, "ACC_B") == :ok

      assert_receive {"account:" <> ^connection_id,
                      {:account_update, ["ACC_A", "ACC_B"], "ACC_B"}}
    end
  end
end
