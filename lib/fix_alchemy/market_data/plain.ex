defmodule FixAlchemy.MarketData.Plain do
  @moduledoc """
  The plain-FIX market data handler for the baseline `:fix` backend.

  Uses `FixAlchemy.MarketData` with no overrides: standard streaming quotes,
  security list, and a standard historical MarketDataRequest.
  """

  use FixAlchemy.MarketData
end
