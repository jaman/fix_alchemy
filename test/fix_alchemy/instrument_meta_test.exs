defmodule FixAlchemy.InstrumentMetaTest do
  @moduledoc """
  What a venue says about a symbol arrives in its security list, and what it can
  say there is the protocol's business, not one venue's. FIX 4.4 has a standard
  place for a margin requirement — `MarginRatio` (898), in the FinancingDetails
  component of the NoRelatedSym group — and no standard place at all for a tick
  size. A venue that publishes more than the standard allows supplies it by
  overriding, rather than by teaching the base FIX module its private tags.
  """

  use ExUnit.Case, async: true

  alias FixAlchemy.MarketData
  alias FixAlchemy.MarketData.Plain

  describe "the standard reading of a security list entry" do
    test "takes the margin requirement from MarginRatio" do
      assert Plain.instrument_meta(%{symbol: "EUR/USD", margin_ratio: "0.0333"}) ==
               %{margin_rate: 0.0333}
    end

    test "has nothing to say about a symbol the venue only named" do
      assert Plain.instrument_meta(%{symbol: "EUR/USD"}) == %{}
    end

    test "knows no standard tick size, because FIX 4.4 defines none" do
      refute Map.has_key?(Plain.instrument_meta(%{symbol: "EUR/USD"}), :point_size)
    end
  end

  describe "margin_rate_meta/1" do
    test "reads a percentage expressed decimally, as FIX defines it" do
      assert MarketData.margin_rate_meta("0.02") == %{margin_rate: 0.02}
      assert MarketData.margin_rate_meta(0.05) == %{margin_rate: 0.05}
      assert MarketData.margin_rate_meta(1) == %{margin_rate: 1.0}
    end

    test "refuses a requirement quoted per contract rather than as a fraction" do
      assert MarketData.margin_rate_meta("33.33") == %{}
      assert MarketData.margin_rate_meta(250.0) == %{}
    end

    test "refuses what is absent or not a number" do
      assert MarketData.margin_rate_meta(nil) == %{}
      assert MarketData.margin_rate_meta("") == %{}
      assert MarketData.margin_rate_meta("none") == %{}
      assert MarketData.margin_rate_meta(0.0) == %{}
    end
  end

  describe "security_list_entries/2" do
    test "describes each symbol with the reading it was given" do
      entries =
        MarketData.security_list_entries(
          %{
            no_related_sym: [
              %{symbol: "EUR/USD", margin_ratio: "0.02"},
              %{symbol: "USD/JPY", margin_ratio: "0.04"}
            ]
          },
          &Plain.instrument_meta/1
        )

      assert entries == [{"EUR/USD", %{margin_rate: 0.02}}, {"USD/JPY", %{margin_rate: 0.04}}]
    end

    test "falls back to a flattened single-symbol message" do
      entries =
        MarketData.security_list_entries(
          %{symbol: "EUR/USD", margin_ratio: "0.02"},
          &Plain.instrument_meta/1
        )

      assert entries == [{"EUR/USD", %{margin_rate: 0.02}}]
    end
  end

  describe "merge_instrument_meta/2" do
    test "a quote carries what the venue said about the symbol" do
      instruments = %{"EUR/USD" => %{point_size: 0.0001, margin_rate: 0.02}}

      merged = MarketData.merge_instrument_meta(instruments, %{sym: "EUR/USD", bid: "1.1"})

      assert merged.point_size == 0.0001
      assert merged.margin_rate == 0.02
    end

    test "a quote for a symbol the venue did not describe is left as it came" do
      merged = MarketData.merge_instrument_meta(%{}, %{sym: "EUR/USD", bid: "1.1"})

      refute Map.has_key?(merged, :point_size)
      refute Map.has_key?(merged, :margin_rate)
    end

    test "a later quote replaces the prices of the one before it" do
      instruments = %{
        "EUR/USD" => %{
          sym: "EUR/USD",
          bid: "1.1000",
          ask: "1.1002",
          time: "10:00:00",
          point_size: 0.0001
        }
      }

      merged =
        MarketData.merge_instrument_meta(instruments, %{
          sym: "EUR/USD",
          bid: "1.2000",
          ask: "1.2002",
          time: "10:00:01"
        })

      assert merged.bid == "1.2000"
      assert merged.ask == "1.2002"
      assert merged.time == "10:00:01"
      assert merged.point_size == 0.0001
    end
  end
end
