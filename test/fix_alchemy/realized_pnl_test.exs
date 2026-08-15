defmodule FixAlchemy.RealizedPnLTest do
  @moduledoc """
  Realized P&L accrues as positions close, on every backend.

  A venue that states the figure is believed; one that does not is answered
  from the prices the session already saw, so an account summary carries a
  realized total either way.
  """

  use ExUnit.Case, async: true

  alias FixAlchemy.Portfolio

  describe "the naive figure" do
    test "a long closed above its entry made the difference on every unit" do
      closed = %{side: :buy, size: "1000", avg_price: "1.0800"}

      assert_in_delta Portfolio.standard_realized_pnl(closed, %{last_px: "1.0850"}), 5.0, 1.0e-9
    end

    test "a long closed below its entry lost the difference" do
      closed = %{side: :buy, size: "1000", avg_price: "1.0800"}

      assert_in_delta Portfolio.standard_realized_pnl(closed, %{last_px: "1.0750"}), -5.0, 1.0e-9
    end

    test "a short reverses the sign" do
      closed = %{side: :sell, size: "1000", avg_price: "1.0800"}

      assert_in_delta Portfolio.standard_realized_pnl(closed, %{last_px: "1.0750"}), 5.0, 1.0e-9
    end

    test "the average fill price answers when the venue states no last price" do
      closed = %{side: :buy, size: "1000", avg_price: "1.0800"}

      assert_in_delta Portfolio.standard_realized_pnl(closed, %{avg_px: "1.0850"}), 5.0, 1.0e-9
    end

    test "a close with no price to compare against is worth nothing stated" do
      closed = %{side: :buy, size: "1000", avg_price: "1.0800"}

      assert_in_delta Portfolio.standard_realized_pnl(closed, %{}), 0.0, 1.0e-9
    end

    test "a position that never had an entry price is worth nothing stated" do
      closed = %{side: :buy, size: "1000", avg_price: nil}

      assert_in_delta Portfolio.standard_realized_pnl(closed, %{last_px: "1.0850"}), 0.0, 1.0e-9
    end
  end

  describe "what closed" do
    test "a position present before and gone after closed" do
      before = %{"EUR/USD" => %{symbol: "EUR/USD"}, "GBP/JPY" => %{symbol: "GBP/JPY"}}
      after_fill = %{"GBP/JPY" => %{symbol: "GBP/JPY"}}

      assert [%{symbol: "EUR/USD"}] = Portfolio.closed_out(before, after_fill)
    end

    test "a position still held did not close" do
      held = %{"EUR/USD" => %{symbol: "EUR/USD"}}

      assert Portfolio.closed_out(held, held) == []
    end

    test "a position that only changed size did not close" do
      before = %{"EUR/USD" => %{symbol: "EUR/USD", size: "2000"}}
      after_fill = %{"EUR/USD" => %{symbol: "EUR/USD", size: "1000"}}

      assert Portfolio.closed_out(before, after_fill) == []
    end

    test "a position opened by the fill did not close" do
      assert Portfolio.closed_out(%{}, %{"EUR/USD" => %{symbol: "EUR/USD"}}) == []
    end
  end

  describe "the account summary" do
    test "carries the realized total, and the two P&Ls summed" do
      state = %{
        active_account: "ACC1",
        default_account: "ACC1",
        accounts: ["ACC1"],
        realized_pnl: 12.5
      }

      summary = Portfolio.standard_account_summary(state)

      assert summary.realized_pnl == 12.5
      assert summary.unrealized_pnl == 0.0
      assert summary.total_pnl == 12.5
    end

    test "is nil when no account has been named" do
      state = %{active_account: nil, default_account: nil, accounts: [], realized_pnl: 0.0}

      assert Portfolio.standard_account_summary(state) == nil
    end
  end
end
