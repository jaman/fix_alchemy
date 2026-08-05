defmodule FixAlchemy.MarketData do
  @moduledoc """
  Base for a per-session market data subscriber.

  `use FixAlchemy.MarketData` gives a GenServer that owns the instrument table
  for one FIX session. It subscribes to the session's market-data message types
  (`X`, `W`, `y`, `Y`) on the `FixAlchemy.Client` dispatch bus and processes
  each off the socket loop, so a decode failure or a burst of updates never
  stalls or kills the FIX session.

  Streaming quotes (`X`), the security list (`y`), and the historical-candle
  accumulation over `W`/`Y` are all generic. The one venue-specific piece — the
  fields of the historical MarketDataRequest — is the `c:historical_request_fields/3`
  callback, which an adapter overrides with `@impl FixAlchemy.MarketData`.
  """

  require Logger

  alias FixAlchemy.Parser

  @default_historical_timeout_ms 20_000

  @typedoc "A historical candle keyed by unix time with OHLC prices."
  @type candle :: %{
          time: integer(),
          open: float(),
          high: float(),
          low: float(),
          close: float()
        }

  @doc "Fields of the historical MarketDataRequest (`V`) for a symbol and window."
  @callback historical_request_fields(
              request_id :: binary(),
              symbol :: binary(),
              opts :: keyword()
            ) ::
              [{integer() | atom(), term()}]

  @doc """
  What a SecurityList (`y`) entry says about an instrument, beyond its symbol.

  The default reads the standard fields: FIX 4.4 carries `MarginRatio` (898) in
  the `FinancingDetails` component of the `NoRelatedSym` group, as a percentage
  expressed decimally. It has no standard field for a tick size, which is why
  venues that publish one do it in their own tag range and supply it here by
  overriding.

  Keys understood by the platform: `:margin_rate` (fraction of a position's
  value) and `:point_size`.
  """
  @callback instrument_meta(entry :: map()) :: map()

  @spec get_instrument(binary(), FixAlchemy.SessionConfig.name(), binary()) :: map() | nil
  def get_instrument(connection_id, session_name, symbol),
    do: GenServer.call(via(connection_id, session_name), {:get_instrument, symbol})

  @spec list_instruments(binary(), FixAlchemy.SessionConfig.name()) :: [binary()]
  def list_instruments(connection_id, session_name),
    do: GenServer.call(via(connection_id, session_name), :list_instruments)

  @doc """
  Fetch historical candles over the session by collecting snapshot responses.

  Sends a MarketDataRequest snapshot (via `c:historical_request_fields/3`), then
  accumulates one candle per MarketDataSnapshotFullRefresh (`W`) until the burst
  goes quiet. A MarketDataRequestReject (`Y`) fails it immediately.

  ## Options
    * `:timeout` - overall deadline in ms (default #{@default_historical_timeout_ms})
    * plus whatever the adapter's `historical_request_fields/3` reads
  """
  @spec request_historical_candles(binary(), FixAlchemy.SessionConfig.name(), binary(), keyword()) ::
          {:ok, [candle()]} | {:error, term()}
  def request_historical_candles(connection_id, session_name, symbol, opts) do
    timeout = Keyword.get(opts, :timeout, @default_historical_timeout_ms)

    GenServer.call(
      via(connection_id, session_name),
      {:historical_candles, symbol, opts},
      timeout + 5_000
    )
  end

  @doc false
  def default_historical_timeout_ms, do: @default_historical_timeout_ms

  @doc false
  def registry_key(connection_id, session_name), do: {connection_id, session_name, :market_data}

  @doc false
  def via(connection_id, session_name),
    do: {:via, Registry, {FixAlchemy.Registry, registry_key(connection_id, session_name)}}

  @doc false
  def extract_quote(raw_msg) do
    raw_msg
    |> Parser.split_fields()
    |> Enum.reduce({%{sym: "", date: "", time: "", bid: "", ask: ""}, nil}, fn
      {"55", symbol}, {acc, ctx} -> {%{acc | sym: symbol}, ctx}
      {"272", date}, {acc, ctx} -> {%{acc | date: date}, ctx}
      {"273", time}, {acc, ctx} -> {%{acc | time: time}, ctx}
      {"269", "0"}, {acc, _} -> {acc, :bid}
      {"269", "1"}, {acc, _} -> {acc, :ask}
      {"270", price}, {acc, :bid} -> {%{acc | bid: price}, nil}
      {"270", price}, {acc, :ask} -> {%{acc | ask: price}, nil}
      _, acc_ctx -> acc_ctx
    end)
    |> elem(0)
  end

  @doc """
  Carry what is known about a symbol onto a new quote.

  The quote wins every field it carries, so prices advance; anything the venue
  said about the symbol and the quote does not repeat, such as `:point_size`,
  is kept.
  """
  @spec merge_instrument_meta(map(), map()) :: map()
  def merge_instrument_meta(instruments, data) do
    case Map.get(instruments, data.sym) do
      known when is_map(known) -> Map.merge(known, data)
      _nothing_known -> data
    end
  end

  @doc false
  def security_list_entries(msg, instrument_meta) do
    group_entries =
      msg
      |> Map.get(:no_related_sym, [])
      |> Enum.flat_map(fn
        %{symbol: symbol} = entry when is_binary(symbol) -> [{symbol, instrument_meta.(entry)}]
        _entry -> []
      end)

    case {group_entries, Map.get(msg, :symbol)} do
      {[], symbol} when is_binary(symbol) -> [{symbol, instrument_meta.(msg)}]
      {[], _no_symbol} -> []
      {entries, _flattened} -> entries
    end
  end

  @doc """
  The standard FIX reading of a SecurityList entry, used unless an adapter
  overrides `c:instrument_meta/1`.
  """
  @spec standard_instrument_meta(map()) :: map()
  def standard_instrument_meta(entry), do: margin_rate_meta(Map.get(entry, :margin_ratio))

  @doc """
  Read a published margin requirement as a fraction of a position's value.

  A value above 1 is not a fraction — venues that quote a requirement per
  contract in account currency use the same field — and converting one needs a
  contract size, so it is left out rather than read as a percentage.
  """
  @spec margin_rate_meta(term()) :: map()
  def margin_rate_meta(value) when is_number(value) and value > 0 and value <= 1,
    do: %{margin_rate: value / 1}

  def margin_rate_meta(value) when is_binary(value) do
    case Float.parse(value) do
      {parsed, _rest} -> margin_rate_meta(parsed)
      :error -> %{}
    end
  end

  def margin_rate_meta(_absent_or_not_a_fraction), do: %{}

  @doc false
  def historical_request_id(fields, historical_requests) do
    with {"262", request_id} <- List.keyfind(fields, "262", 0),
         true <- Map.has_key?(historical_requests, request_id) do
      request_id
    else
      _no_pending_request -> nil
    end
  end

  @doc false
  def field_value(fields, tag) do
    case List.keyfind(fields, tag, 0) do
      {^tag, value} -> value
      nil -> nil
    end
  end

  @doc "Parse a MarketDataSnapshotFullRefresh (`W`) field list into a candle."
  @spec candle_from_fields([{binary(), binary()}]) :: candle() | nil
  def candle_from_fields(fields) do
    entries = split_entries(fields)

    with {:ok, time} <- entry_time(entries),
         {:ok, ohlc} <- entry_ohlc(entries) do
      Map.put(ohlc, :time, time)
    else
      _missing -> nil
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

  @doc false
  defdelegate maybe_broadcast(pubsub_module, topic, message),
    to: FixAlchemy.PubSub,
    as: :broadcast

  @historical_idle_ms 1_500
  @subscribed_types ["X", "W", "y", "Y"]

  @doc false
  def subscribed_types, do: @subscribed_types

  @doc false
  def build_state(module, opts) do
    {spec_name, _modules} = Parser.init(opts)
    connection_id = Keyword.fetch!(opts, :connection_id)
    session_name = Keyword.get(opts, :session_name, :trading)

    FixAlchemy.Session.subscribe_types(connection_id, session_name, self(), @subscribed_types)

    struct!(module,
      connection_id: connection_id,
      session_name: session_name,
      spec_name: spec_name,
      process_name: Keyword.get(opts, :process_name, ""),
      pubsub_module: Keyword.get(opts, :pubsub_module)
    )
  end

  @doc false
  def on_quote(raw_msg, state) do
    data = merge_instrument_meta(state.instruments, extract_quote(raw_msg))

    maybe_broadcast(
      state.pubsub_module,
      "instruments:#{state.connection_id}:#{data.sym}",
      {:market_data_update, state.connection_id, data.sym, data}
    )

    %{state | instruments: Map.put(state.instruments, data.sym, data)}
  end

  @doc false
  def on_snapshot(raw_msg, state) do
    fields = Parser.split_fields(raw_msg)

    case historical_request_id(fields, state.historical_requests) do
      nil -> state
      request_id -> accumulate_candle(state, request_id, fields)
    end
  end

  @doc false
  def on_request_reject(raw_msg, state) do
    fields = Parser.split_fields(raw_msg)
    text = field_value(fields, "58")

    case historical_request_id(fields, state.historical_requests) do
      nil ->
        Logger.warning("MarketDataRequestReject: #{text}", source: state.process_name)
        state

      request_id ->
        fail_historical(state, request_id, {:rejected, text})
    end
  end

  @doc false
  def on_security_list(module, raw_msg, state) do
    msg = Parser.process_message(raw_msg, state.spec_name)
    entries = security_list_entries(msg, &module.instrument_meta/1)

    instruments =
      Enum.reduce(entries, state.instruments, fn {symbol, meta}, acc ->
        Map.update(acc, symbol, meta, &Map.merge(&1, meta))
      end)

    Logger.info(
      "SecurityList received: #{length(entries)} symbols in message, " <>
        "#{map_size(instruments)} known"
    )

    maybe_broadcast(
      state.pubsub_module,
      "instruments:#{state.connection_id}",
      {:instruments_update, state.connection_id, Map.keys(instruments)}
    )

    %{state | instruments: instruments}
  end

  @doc false
  def on_idle(request_id, state) do
    if Map.has_key?(state.historical_requests, request_id) do
      complete_historical(state, request_id)
    else
      state
    end
  end

  @doc false
  def on_timeout(request_id, state) do
    case Map.get(state.historical_requests, request_id) do
      nil -> state
      %{candles: []} -> fail_historical(state, request_id, :timeout)
      _has_candles -> complete_historical(state, request_id)
    end
  end

  @doc false
  def request_historical(module, symbol, opts, from, state) do
    case Registry.lookup(FixAlchemy.Registry, {state.connection_id, state.session_name}) do
      [{client, _}] -> start_historical(module, client, symbol, opts, from, state)
      [] -> {:reply, {:error, :no_session}, state}
    end
  end

  defp start_historical(module, client, symbol, opts, from, state) do
    request_id = "hist_#{System.unique_integer([:positive])}"

    FixAlchemy.Client.send_custom_message(
      client,
      {"V", module.historical_request_fields(request_id, symbol, opts)}
    )

    timeout = Keyword.get(opts, :timeout, @default_historical_timeout_ms)
    overall_timer = Process.send_after(self(), {:historical_timeout, request_id}, timeout)

    request = %{from: from, candles: [], idle_timer: nil, overall_timer: overall_timer}
    requests = Map.put(state.historical_requests, request_id, request)

    {:noreply, %{state | historical_requests: requests}}
  end

  defp accumulate_candle(state, request_id, fields) do
    request = Map.fetch!(state.historical_requests, request_id)
    if request.idle_timer, do: Process.cancel_timer(request.idle_timer)

    idle_timer = Process.send_after(self(), {:historical_idle, request_id}, @historical_idle_ms)
    candles = collect_candle(fields, request.candles, state.process_name)

    request = %{request | candles: candles, idle_timer: idle_timer}
    %{state | historical_requests: Map.put(state.historical_requests, request_id, request)}
  end

  defp collect_candle(fields, candles, process_name) do
    case candle_from_fields(fields) do
      nil ->
        Logger.warning("Historical snapshot without a parsable candle: #{inspect(fields)}",
          source: process_name
        )

        candles

      candle ->
        [candle | candles]
    end
  end

  defp complete_historical(state, request_id) do
    {request, remaining} = pop_historical(state, request_id)
    GenServer.reply(request.from, {:ok, Enum.sort_by(request.candles, & &1.time)})
    %{state | historical_requests: remaining}
  end

  defp fail_historical(state, request_id, reason) do
    {request, remaining} = pop_historical(state, request_id)
    GenServer.reply(request.from, {:error, reason})
    %{state | historical_requests: remaining}
  end

  defp pop_historical(state, request_id) do
    {request, remaining} = Map.pop(state.historical_requests, request_id)
    if request.idle_timer, do: Process.cancel_timer(request.idle_timer)
    Process.cancel_timer(request.overall_timer)
    {request, remaining}
  end

  defmacro __using__(_opts) do
    quote do
      use GenServer
      @behaviour FixAlchemy.MarketData

      alias FixAlchemy.MarketData, as: Base

      defstruct [
        :connection_id,
        :session_name,
        :spec_name,
        :process_name,
        :pubsub_module,
        instruments: %{},
        historical_requests: %{}
      ]

      @type t :: %__MODULE__{}

      @spec start_link(keyword()) :: GenServer.on_start()
      def start_link(opts) do
        connection_id = Keyword.fetch!(opts, :connection_id)
        session_name = Keyword.get(opts, :session_name, :trading)

        name =
          {:via, Registry, {FixAlchemy.Registry, Base.registry_key(connection_id, session_name)}}

        GenServer.start_link(__MODULE__, opts, name: name)
      end

      @impl GenServer
      def init(opts), do: {:ok, Base.build_state(__MODULE__, opts)}

      @impl GenServer
      def handle_info({:fix, "X", raw_msg, _meta}, state),
        do: {:noreply, Base.on_quote(raw_msg, state)}

      def handle_info({:fix, "W", raw_msg, _meta}, state),
        do: {:noreply, Base.on_snapshot(raw_msg, state)}

      def handle_info({:fix, "Y", raw_msg, _meta}, state),
        do: {:noreply, Base.on_request_reject(raw_msg, state)}

      def handle_info({:fix, "y", raw_msg, _meta}, state),
        do: {:noreply, Base.on_security_list(__MODULE__, raw_msg, state)}

      def handle_info({:historical_idle, request_id}, state),
        do: {:noreply, Base.on_idle(request_id, state)}

      def handle_info({:historical_timeout, request_id}, state),
        do: {:noreply, Base.on_timeout(request_id, state)}

      def handle_info(_info, state), do: {:noreply, state}

      @impl GenServer
      def handle_call({:historical_candles, symbol, opts}, from, state),
        do: Base.request_historical(__MODULE__, symbol, opts, from, state)

      def handle_call({:get_instrument, symbol}, _from, state),
        do: {:reply, state.instruments[symbol], state}

      def handle_call(:list_instruments, _from, state),
        do: {:reply, Map.keys(state.instruments), state}

      @impl FixAlchemy.MarketData
      def instrument_meta(entry), do: Base.standard_instrument_meta(entry)

      @impl FixAlchemy.MarketData
      def historical_request_fields(request_id, symbol, _opts) do
        [
          {262, request_id},
          {263, "0"},
          {264, "1"},
          {267, "2"},
          {269, "0"},
          {269, "1"},
          {146, "1"},
          {55, symbol}
        ]
      end

      defoverridable FixAlchemy.MarketData
    end
  end
end
