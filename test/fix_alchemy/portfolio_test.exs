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

  setup do
    connection_id = "portfolio_#{System.unique_integer([:positive])}"

    start_supervised!(
      {BlotterPortfolio,
       [connection_id: connection_id, session_name: :trading, spec_file: @spec_file]}
    )

    {:ok, connection_id: connection_id}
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
end
