defmodule FixAlchemy.HistoricalCandles.FixSession do
  @moduledoc """
  Historical candles over the connection's own authenticated FIX session.

  Issues a MarketDataRequest snapshot with FXCM's timing-interval and
  date-window fields (FXCMTimingInterval 9011, FXCMStartDate/Time 9012/9013,
  FXCMEndDate/Time 9014/9015); the venue answers with one
  MarketDataSnapshotFullRefresh per candle. Unlike the anonymous CandleData
  archive, this returns current data because the session is logged in.

  FXCM's interval enum has no 4h value, so 4h is served by aggregating
  hourly candles.
  """
  @behaviour FixAlchemy.HistoricalCandles

  @weekend_pad_factor 1.5
  @weekend_pad_seconds 72 * 3600

  @impl true
  def fetch_candles(symbol, opts) do
    with {:ok, {interval_enum, bucket_seconds, agg_factor}} <-
           interval_spec(Keyword.get(opts, :timeframe, "1m")),
         {:ok, pid} <- session_pid(Keyword.get(opts, :connection_id)) do
      count = Keyword.get(opts, :count, 500)
      {from, to} = request_window_seconds(bucket_seconds, count * agg_factor, DateTime.utc_now())

      case FixAlchemy.Client.request_historical_candles(pid, symbol,
             interval: interval_enum,
             from: from,
             to: to
           ) do
        {:ok, candles} ->
          {:ok,
           candles
           |> aggregate(agg_factor)
           |> Enum.take(-count)}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  @spec interval_spec(String.t()) ::
          {:ok, {pos_integer(), pos_integer(), pos_integer()}} | {:error, :unsupported_timeframe}
  def interval_spec("1m"), do: {:ok, {1, 60, 1}}
  def interval_spec("5m"), do: {:ok, {2, 300, 1}}
  def interval_spec("15m"), do: {:ok, {3, 900, 1}}
  def interval_spec("30m"), do: {:ok, {4, 1800, 1}}
  def interval_spec("1h"), do: {:ok, {5, 3600, 1}}
  def interval_spec("4h"), do: {:ok, {5, 3600, 4}}
  def interval_spec("1d"), do: {:ok, {6, 86_400, 1}}
  def interval_spec(_timeframe), do: {:error, :unsupported_timeframe}

  @spec request_window(String.t(), pos_integer(), DateTime.t()) :: {DateTime.t(), DateTime.t()}
  def request_window(timeframe, count, now) do
    {:ok, {_enum, bucket_seconds, agg_factor}} = interval_spec(timeframe)
    request_window_seconds(bucket_seconds, count * agg_factor, now)
  end

  defp request_window_seconds(bucket_seconds, buckets, now) do
    span = trunc(bucket_seconds * buckets * @weekend_pad_factor) + @weekend_pad_seconds
    {DateTime.add(now, -span, :second), now}
  end

  @spec candle_from_fields([{String.t(), String.t()}]) ::
          FixAlchemy.HistoricalCandles.candle() | nil
  def candle_from_fields(fields) do
    entries = split_entries(fields)

    with {:ok, time} <- entry_time(entries),
         {:ok, ohlc} <- entry_ohlc(entries) do
      Map.put(ohlc, :time, time)
    else
      _missing -> nil
    end
  end

  @spec aggregate([FixAlchemy.HistoricalCandles.candle()], pos_integer()) ::
          [FixAlchemy.HistoricalCandles.candle()]
  def aggregate(candles, 1), do: candles

  def aggregate(candles, factor) do
    bucket_span =
      case candles do
        [%{time: t1}, %{time: t2} | _rest] -> abs(t2 - t1) * factor
        _short -> 3600 * factor
      end

    candles
    |> Enum.group_by(fn candle -> div(candle.time, bucket_span) * bucket_span end)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(fn {bucket_time, members} ->
      members = Enum.sort_by(members, & &1.time)

      %{
        time: bucket_time,
        open: List.first(members).open,
        high: members |> Enum.map(& &1.high) |> Enum.max(),
        low: members |> Enum.map(& &1.low) |> Enum.min(),
        close: List.last(members).close
      }
    end)
  end

  defp session_pid(nil), do: {:error, :no_connection}

  defp session_pid(connection_id) do
    case Registry.lookup(FixAlchemy.Registry, {connection_id, :md}) do
      [{pid, _}] when is_pid(pid) ->
        {:ok, pid}

      [] ->
        case Registry.lookup(FixAlchemy.Registry, {connection_id, :trading}) do
          [{pid, _}] when is_pid(pid) -> {:ok, pid}
          [] -> {:error, :no_session}
        end
    end
  end

  defp split_entries(fields) do
    fields
    |> Enum.reduce({[], nil}, fn
      {"269", type}, {done, current} ->
        {maybe_finish(done, current), %{type: type}}

      {"270", px}, {done, current} when current != nil ->
        {done, Map.put(current, :px, parse_price(px))}

      {"272", date}, {done, current} when current != nil ->
        {done, Map.put(current, :date, date)}

      {"273", time}, {done, current} when current != nil ->
        {done, Map.put(current, :time, time)}

      _other, acc ->
        acc
    end)
    |> then(fn {done, current} -> maybe_finish(done, current) end)
    |> Enum.reverse()
  end

  defp maybe_finish(done, nil), do: done
  defp maybe_finish(done, entry), do: [entry | done]

  defp entry_time(entries) do
    entries
    |> Enum.find_value(fn entry ->
      with %{date: date, time: time} <- entry,
           {:ok, datetime} <- parse_datetime(date, time) do
        DateTime.to_unix(datetime)
      else
        _missing -> nil
      end
    end)
    |> case do
      nil -> {:error, :no_timestamp}
      time -> {:ok, time}
    end
  end

  defp entry_ohlc(entries) do
    explicit = %{
      open: first_px_of_type(entries, "4"),
      high: first_px_of_type(entries, "7"),
      low: first_px_of_type(entries, "8"),
      close: first_px_of_type(entries, "5")
    }

    if Enum.all?(explicit, fn {_key, px} -> is_float(px) end) do
      {:ok, explicit}
    else
      positional_bid_ohlc(entries)
    end
  end

  defp first_px_of_type(entries, type) do
    Enum.find_value(entries, fn
      %{type: ^type, px: px} when is_float(px) -> px
      _other -> nil
    end)
  end

  defp positional_bid_ohlc(entries) do
    case for %{type: "0", px: px} when is_float(px) <- entries, do: px do
      [open, high, low, close | _rest] ->
        {:ok, %{open: open, high: high, low: low, close: close}}

      _insufficient ->
        {:error, :no_prices}
    end
  end

  defp parse_price(value) do
    case Float.parse(value) do
      {px, _rest} -> px
      :error -> nil
    end
  end

  defp parse_datetime(<<y::binary-4, m::binary-2, d::binary-2>>, time_str) do
    with {:ok, date} <- Date.from_iso8601("#{y}-#{m}-#{d}"),
         {:ok, time} <- Time.from_iso8601(pad_time(time_str)) do
      DateTime.new(date, time, "Etc/UTC")
    end
  end

  defp parse_datetime(_date, _time), do: {:error, :bad_date}

  defp pad_time(<<_h::binary-2, ":", _m::binary-2>> = time), do: time <> ":00"
  defp pad_time(time), do: time
end
