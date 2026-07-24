defmodule FixAlchemy.MarketData do
  @moduledoc """
  Per-session market data handler.

  Owns the instrument table for one FIX session and processes market data
  messages (`X`, `W`, `y`) off the session process, so a decode failure or a
  burst of updates never stalls or kills the FIX session itself.
  """

  use GenServer
  require Logger

  alias FixAlchemy.HistoricalCandles.FixSession
  alias FixAlchemy.Parser

  @compile {:no_warn_undefined, Phoenix.PubSub}

  @historical_idle_ms 1_500
  @default_historical_timeout_ms 20_000

  defstruct [
    :connection_id,
    :session_type,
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
    session_type = Keyword.get(opts, :session_type, :trading)
    name = {:via, Registry, {FixAlchemy.Registry, registry_key(connection_id, session_type)}}
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @spec dispatch(binary(), atom(), binary(), binary()) :: :ok
  def dispatch(connection_id, session_type, msg_type, raw_msg) do
    case Registry.lookup(FixAlchemy.Registry, registry_key(connection_id, session_type)) do
      [{pid, _}] ->
        GenServer.cast(pid, {:fix_message, msg_type, raw_msg})

      [] ->
        Logger.warning(
          "MarketData handler unavailable for #{connection_id}/#{session_type}, dropping #{msg_type}"
        )
    end
  end

  @spec set_pubsub(binary(), atom(), module() | nil) :: :ok
  def set_pubsub(connection_id, session_type, pubsub_module) do
    case Registry.lookup(FixAlchemy.Registry, registry_key(connection_id, session_type)) do
      [{pid, _}] -> GenServer.cast(pid, {:set_pubsub, pubsub_module})
      [] -> :ok
    end
  end

  @spec get_instrument(binary(), atom(), binary()) :: map() | nil
  def get_instrument(connection_id, session_type, symbol) do
    GenServer.call(via(connection_id, session_type), {:get_instrument, symbol})
  end

  @spec list_instruments(binary(), atom()) :: [binary()]
  def list_instruments(connection_id, session_type) do
    GenServer.call(via(connection_id, session_type), :list_instruments)
  end

  @doc """
  Fetch historical candles over the session by collecting snapshot responses.

  Sends a MarketDataRequest snapshot carrying FXCM's timing-interval and
  date-window tags, then accumulates one candle per
  MarketDataSnapshotFullRefresh (`W`) until the burst goes quiet. A
  MarketDataRequestReject (`Y`) for the request fails it immediately.

  ## Options
    * `:interval` - FXCMTimingInterval enum value (required)
    * `:from` / `:to` - `DateTime` window bounds (required)
    * `:timeout` - overall deadline in ms (default #{@default_historical_timeout_ms})
  """
  @spec request_historical_candles(binary(), atom(), binary(), keyword()) ::
          {:ok, [map()]} | {:error, term()}
  def request_historical_candles(connection_id, session_type, symbol, opts) do
    timeout = Keyword.get(opts, :timeout, @default_historical_timeout_ms)

    GenServer.call(
      via(connection_id, session_type),
      {:historical_candles, symbol, opts},
      timeout + 5_000
    )
  end

  @impl true
  def init(opts) do
    {spec_name, _modules} = Parser.init(opts)

    state = %__MODULE__{
      connection_id: Keyword.fetch!(opts, :connection_id),
      session_type: Keyword.get(opts, :session_type, :trading),
      spec_name: spec_name,
      process_name: Keyword.get(opts, :process_name, ""),
      pubsub_module: Keyword.get(opts, :pubsub_module)
    }

    {:ok, state}
  end

  @impl true
  def handle_cast({:fix_message, "X", raw_msg}, state) do
    data = merge_instrument_meta(state, extract_quote(raw_msg))
    instruments = Map.put(state.instruments, data.sym, data)

    maybe_broadcast(
      state.pubsub_module,
      "instruments:#{state.connection_id}:#{data.sym}",
      {:market_data_update, state.connection_id, data.sym, data}
    )

    {:noreply, %{state | instruments: instruments}}
  end

  @impl true
  def handle_cast({:fix_message, "W", raw_msg}, state) do
    fields = Parser.split_fields(raw_msg)

    case historical_request_id(fields, state) do
      nil -> {:noreply, state}
      request_id -> {:noreply, accumulate_candle(state, request_id, fields)}
    end
  end

  @impl true
  def handle_cast({:fix_message, "Y", raw_msg}, state) do
    fields = Parser.split_fields(raw_msg)
    text = field_value(fields, "58")

    case historical_request_id(fields, state) do
      nil ->
        Logger.warning("MarketDataRequestReject: #{text}", source: state.process_name)
        {:noreply, state}

      request_id ->
        {:noreply, fail_historical(state, request_id, {:rejected, text})}
    end
  end

  @impl true
  def handle_cast({:fix_message, "y", raw_msg}, state) do
    msg = Parser.process_message(raw_msg, state.spec_name)
    entries = security_list_entries(msg)

    instruments =
      Enum.reduce(entries, state.instruments, fn {symbol, meta}, acc ->
        Map.update(acc, symbol, meta, &Map.merge(&1, meta))
      end)

    Logger.info(
      "SecurityList received: #{length(entries)} symbols in message, #{map_size(instruments)} known"
    )

    {:noreply, %{state | instruments: instruments}}
  end

  @impl true
  def handle_cast({:set_pubsub, pubsub_module}, state) do
    {:noreply, %{state | pubsub_module: pubsub_module}}
  end

  @impl true
  def handle_call({:historical_candles, symbol, opts}, from, state) do
    case Registry.lookup(FixAlchemy.Registry, {state.connection_id, state.session_type}) do
      [{client, _}] ->
        request_id = "hist_#{System.unique_integer([:positive])}"

        FixAlchemy.Client.send_custom_message(
          client,
          {"V", historical_request_fields(request_id, symbol, opts)}
        )

        timeout = Keyword.get(opts, :timeout, @default_historical_timeout_ms)
        overall_timer = Process.send_after(self(), {:historical_timeout, request_id}, timeout)

        request = %{from: from, candles: [], idle_timer: nil, overall_timer: overall_timer}
        requests = Map.put(state.historical_requests, request_id, request)

        {:noreply, %{state | historical_requests: requests}}

      [] ->
        {:reply, {:error, :no_session}, state}
    end
  end

  @impl true
  def handle_call({:get_instrument, symbol}, _from, state) do
    {:reply, state.instruments[symbol], state}
  end

  @impl true
  def handle_call(:list_instruments, _from, state) do
    {:reply, Map.keys(state.instruments), state}
  end

  @impl true
  def handle_info({:historical_idle, request_id}, state) do
    if Map.has_key?(state.historical_requests, request_id) do
      {:noreply, complete_historical(state, request_id)}
    else
      {:noreply, state}
    end
  end

  @impl true
  def handle_info({:historical_timeout, request_id}, state) do
    case Map.get(state.historical_requests, request_id) do
      nil -> {:noreply, state}
      %{candles: []} -> {:noreply, fail_historical(state, request_id, :timeout)}
      _has_candles -> {:noreply, complete_historical(state, request_id)}
    end
  end

  defp security_list_entries(msg) do
    group_entries =
      msg
      |> Map.get(:no_related_sym, [])
      |> Enum.flat_map(fn
        %{symbol: symbol} = entry when is_binary(symbol) -> [{symbol, entry_meta(entry)}]
        _entry -> []
      end)

    case {group_entries, Map.get(msg, :symbol)} do
      {[], symbol} when is_binary(symbol) -> [{symbol, entry_meta(msg)}]
      {[], _no_symbol} -> []
      {entries, _flattened} -> entries
    end
  end

  defp entry_meta(entry) do
    case Float.parse(Map.get(entry, :fxcm_sym_point_size, "")) do
      {point_size, _rest} when point_size > 0 -> %{point_size: point_size}
      _absent_or_invalid -> %{}
    end
  end

  defp merge_instrument_meta(state, data) do
    case Map.get(state.instruments, data.sym) do
      %{point_size: point_size} -> Map.put(data, :point_size, point_size)
      _no_meta -> data
    end
  end

  defp registry_key(connection_id, session_type),
    do: {connection_id, session_type, :market_data}

  defp via(connection_id, session_type),
    do: {:via, Registry, {FixAlchemy.Registry, registry_key(connection_id, session_type)}}

  defp extract_quote(raw_msg) do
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

  defp historical_request_fields(request_id, symbol, opts) do
    from = Keyword.fetch!(opts, :from)
    to = Keyword.fetch!(opts, :to)

    [
      {262, request_id},
      {263, "0"},
      {264, "1"},
      {267, "2"},
      {269, "0"},
      {269, "1"},
      {146, "1"},
      {55, symbol},
      {9011, Keyword.fetch!(opts, :interval)},
      {9012, Calendar.strftime(from, "%Y%m%d")},
      {9013, Calendar.strftime(from, "%H:%M:%S")},
      {9014, Calendar.strftime(to, "%Y%m%d")},
      {9015, Calendar.strftime(to, "%H:%M:%S")}
    ]
  end

  defp historical_request_id(fields, state) do
    with {"262", request_id} <- List.keyfind(fields, "262", 0),
         true <- Map.has_key?(state.historical_requests, request_id) do
      request_id
    else
      _no_pending_request -> nil
    end
  end

  defp field_value(fields, tag) do
    case List.keyfind(fields, tag, 0) do
      {^tag, value} -> value
      nil -> nil
    end
  end

  defp accumulate_candle(state, request_id, fields) do
    request = Map.fetch!(state.historical_requests, request_id)
    if request.idle_timer, do: Process.cancel_timer(request.idle_timer)
    idle_timer = Process.send_after(self(), {:historical_idle, request_id}, @historical_idle_ms)

    candles =
      case FixSession.candle_from_fields(fields) do
        nil ->
          Logger.warning(
            "Historical snapshot without a parsable candle: #{inspect(fields)}",
            source: state.process_name
          )

          request.candles

        candle ->
          [candle | request.candles]
      end

    request = %{request | candles: candles, idle_timer: idle_timer}
    %{state | historical_requests: Map.put(state.historical_requests, request_id, request)}
  end

  defp complete_historical(state, request_id) do
    {request, remaining} = pop_historical(state, request_id)
    candles = request.candles |> Enum.sort_by(& &1.time)
    GenServer.reply(request.from, {:ok, candles})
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

  defp maybe_broadcast(nil, _topic, _message), do: :ok

  defp maybe_broadcast(pubsub_module, topic, message) do
    if Code.ensure_loaded?(Phoenix.PubSub) do
      Phoenix.PubSub.broadcast(pubsub_module, topic, message)
    else
      :ok
    end
  end
end
