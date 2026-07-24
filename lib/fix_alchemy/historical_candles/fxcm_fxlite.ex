defmodule FixAlchemy.HistoricalCandles.FxcmFxlite do
  @moduledoc """
  Historical candles from the FXCM fxlite trading platform.

  Uses `FxliteAlchemy` to log into the same PDAS backend that powers the
  FXCM web platform and requests candle history directly, so data is
  current — unlike the public CandleData archive, which publishes with a
  multi-week lag. Sessions are pooled per server/user and kept logged in
  between fetches.

  Connection config keys: `fxlite_username` / `fxlite_password` (default to
  the FIX credentials), `fxlite_url` (default `https://www.fxcorporate.com`)
  and `fxlite_connection` (default `Demo`).
  """

  @behaviour FixAlchemy.HistoricalCandles

  require Logger

  @default_url "https://www.fxcorporate.com"
  @default_connection "Demo"
  @window_margin_factor 2
  @window_margin_seconds 3 * 86_400

  @impl true
  def fetch_candles(symbol, opts) do
    config = Keyword.get(opts, :config, %{})
    timeframe = Keyword.get(opts, :timeframe, "1m")
    count = Keyword.get(opts, :count, 500)

    with :ok <- ensure_available(),
         {:ok, session_opts} <- validate_session_opts(session_opts(config)),
         {:ok, session} <- FxliteAlchemy.SessionPool.checkout(session_opts) do
      to = Keyword.get(opts, :before) || DateTime.utc_now()

      case FxliteAlchemy.get_candles(session, symbol, timeframe,
             from: window_from(timeframe, count, to),
             to: to,
             quotes_count: count
           ) do
        {:ok, candles} -> {:ok, Enum.map(candles, &to_chart_candle/1)}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @spec to_chart_candle(FxliteAlchemy.PriceHistory.Candle.t()) ::
          FixAlchemy.HistoricalCandles.candle()
  def to_chart_candle(candle) do
    %{
      time: DateTime.to_unix(candle.timestamp),
      open: candle.bid_open,
      high: candle.bid_high,
      low: candle.bid_low,
      close: candle.bid_close
    }
  end

  @spec window_from(String.t(), pos_integer(), DateTime.t()) :: DateTime.t()
  def window_from(timeframe, count, now) do
    span = count * FxliteAlchemy.PriceHistory.timeframe_seconds(timeframe)
    DateTime.add(now, -(span * @window_margin_factor + @window_margin_seconds), :second)
  end

  @spec session_opts(map()) :: keyword()
  def session_opts(config) do
    [
      url: setting(config, "fxlite_url", @default_url),
      connection_name: setting(config, "fxlite_connection", @default_connection),
      username: setting(config, "fxlite_username", Map.get(config, "username", "")),
      password: setting(config, "fxlite_password", Map.get(config, "password", ""))
    ]
  end

  defp validate_session_opts(opts) do
    if opts[:username] == "" or opts[:password] == "" do
      {:error, :missing_fxlite_credentials}
    else
      {:ok, opts}
    end
  end

  defp ensure_available do
    if Code.ensure_loaded?(FxliteAlchemy) do
      :ok
    else
      Logger.warning("fxcm_fxlite historical source selected but fxlite_alchemy is not available")
      {:error, :fxlite_alchemy_unavailable}
    end
  end

  defp setting(config, key, default) do
    case Map.get(config, key, "") do
      "" -> default
      value -> value
    end
  end
end
