defmodule FixAlchemy.OrdersTest do
  use ExUnit.Case, async: true

  alias FixAlchemy.Orders

  defp execution_report do
    %{
      cl_ord_id: "EUR/USD_1753200000",
      order_id: "339000001",
      symbol: "EUR/USD",
      side: "1",
      ord_type: "2",
      order_qty: "1000",
      leaves_qty: "1000",
      cum_qty: "0",
      price: "1.1350",
      ord_status: "0",
      time_in_force: "1",
      transact_time: "20260723-01:02:03",
      account: "3400044939"
    }
  end

  describe "summarize/1" do
    test "normalizes a working limit order" do
      assert Orders.summarize(execution_report()) == %{
               order_id: "339000001",
               cl_ord_id: "EUR/USD_1753200000",
               symbol: "EUR/USD",
               side: :buy,
               type: :limit,
               quantity: 1000,
               filled: 0,
               price: "1.1350",
               stop_price: nil,
               tif: :gtc,
               status: :new,
               time: "20260723-01:02:03",
               account: "3400044939"
             }
    end

    test "normalizes stop orders and sell side" do
      summary =
        execution_report()
        |> Map.merge(%{side: "2", ord_type: "3", price: nil, stop_px: "1.1200", ord_status: "1"})
        |> Orders.summarize()

      assert summary.side == :sell
      assert summary.type == :stop
      assert summary.stop_price == "1.1200"
      assert summary.price == nil
      assert summary.status == :partially_filled
    end

    test "passes unknown codes through as strings" do
      summary =
        execution_report()
        |> Map.merge(%{ord_type: "Q", ord_status: "Z", side: "9", time_in_force: "8"})
        |> Orders.summarize()

      assert summary.type == "Q"
      assert summary.status == "Z"
      assert summary.side == "9"
      assert summary.tif == "8"
    end
  end

  describe "summarize_all/1" do
    test "returns summaries newest first by time" do
      orders = %{
        "1" =>
          Map.merge(execution_report(), %{order_id: "1", transact_time: "20260723-01:00:00"}),
        "2" => Map.merge(execution_report(), %{order_id: "2", transact_time: "20260723-02:00:00"})
      }

      assert [%{order_id: "2"}, %{order_id: "1"}] = Orders.summarize_all(orders)
    end
  end
end
