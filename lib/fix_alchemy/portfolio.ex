defmodule FixAlchemy.Portfolio do
  @moduledoc """
  Per-session portfolio state handler.

  Owns positions, orders, collateral, and account discovery for one FIX
  session. Execution and position reports are processed here, off the session
  process, so trading state and the TCP session survive independently of any
  single message's decoding.
  """

  use GenServer
  require Logger

  alias FixAlchemy.Parser

  @compile {:no_warn_undefined, Phoenix.PubSub}

  @closed_order_statuses ["2", "4", "7", "8", "C"]

  defstruct [
    :connection_id,
    :session_type,
    :spec_name,
    :process_name,
    :pubsub_module,
    :account,
    :collateral,
    positions: %{},
    orders: %{}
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
          "Portfolio handler unavailable for #{connection_id}/#{session_type}, dropping #{msg_type}"
        )
    end
  end

  @spec get_positions(binary(), atom()) :: map()
  def get_positions(connection_id, session_type) do
    GenServer.call(via(connection_id, session_type), :get_positions)
  end

  @spec get_positions_by_symbol(binary(), atom(), binary()) :: [map()]
  def get_positions_by_symbol(connection_id, session_type, symbol) do
    GenServer.call(via(connection_id, session_type), {:get_positions_by_symbol, symbol})
  end

  @spec get_position(binary(), atom(), binary()) :: map() | nil
  def get_position(connection_id, session_type, position_id) do
    GenServer.call(via(connection_id, session_type), {:get_position, position_id})
  end

  @spec get_orders(binary(), atom()) :: map()
  def get_orders(connection_id, session_type) do
    GenServer.call(via(connection_id, session_type), :get_orders)
  end

  @spec get_order(binary(), atom(), binary()) :: map() | nil
  def get_order(connection_id, session_type, order_id) do
    GenServer.call(via(connection_id, session_type), {:get_order, order_id})
  end

  @spec get_collateral(binary(), atom()) :: map() | nil
  def get_collateral(connection_id, session_type) do
    GenServer.call(via(connection_id, session_type), :get_collateral)
  end

  @spec get_account_summary(binary(), atom()) :: map() | nil
  def get_account_summary(connection_id, session_type) do
    GenServer.call(via(connection_id, session_type), :get_account_summary)
  end

  @impl true
  def init(opts) do
    {spec_name, _modules} = Parser.init(opts)

    state = %__MODULE__{
      connection_id: Keyword.fetch!(opts, :connection_id),
      session_type: Keyword.get(opts, :session_type, :trading),
      spec_name: spec_name,
      process_name: Keyword.get(opts, :process_name, ""),
      pubsub_module: Keyword.get(opts, :pubsub_module),
      account: Keyword.get(opts, :account)
    }

    {:ok, state}
  end

  @impl true
  def handle_cast({:fix_message, "8", raw_msg}, state) do
    Logger.info("ExecutionReport raw: #{String.replace(raw_msg, <<1>>, "|")}",
      source: state.process_name
    )

    msg = decode(raw_msg, state)
    order = Map.delete(msg, :raw)
    order_id = Map.get(msg, :cl_ord_id) || Map.get(msg, :order_id)

    orders = update_orders(state.orders, order_id, order, msg)
    positions = apply_execution_report(state.positions, msg, order, order_id, state)

    broadcast_if_changed(state, positions)
    broadcast_orders_if_changed(state, orders)
    {:noreply, %{state | orders: orders, positions: positions}}
  end

  @impl true
  def handle_cast({:fix_message, "9", raw_msg}, state) do
    msg = decode(raw_msg, state)

    Logger.warning(
      "OrderCancelReject: order=#{Map.get(msg, :orig_cl_ord_id) || Map.get(msg, :cl_ord_id)}, " <>
        "reason=#{Map.get(msg, :cxl_rej_reason)}, text='#{Map.get(msg, :text)}'",
      source: state.process_name
    )

    {:noreply, state}
  end

  @impl true
  def handle_cast({:fix_message, "AP", raw_msg}, state) do
    positions = apply_position_report(state.positions, raw_msg, state)
    broadcast_if_changed(state, positions)
    {:noreply, %{state | positions: positions}}
  end

  @impl true
  def handle_cast({:fix_message, "AO", raw_msg}, state) do
    msg = decode(raw_msg, state)

    Logger.debug(
      "RequestForPositionsAck received: #{Map.get(msg, :tot_num_reports, "0")} positions, " <>
        "text='#{Map.get(msg, :text)}'",
      source: state.process_name
    )

    {:noreply, state}
  end

  @impl true
  def handle_cast({:fix_message, "BA", raw_msg}, state) do
    msg = decode(raw_msg, state)
    account = Map.get(msg, :account)

    Logger.info(
      "CollateralReport raw: #{String.replace(raw_msg, <<1>>, "|")}",
      source: state.process_name
    )

    {:noreply, %{state | account: account || state.account, collateral: Map.delete(msg, :raw)}}
  end

  @impl true
  def handle_cast({:fix_message, "BG", raw_msg}, state) do
    msg = decode(raw_msg, state)
    {:noreply, %{state | collateral: Map.delete(msg, :raw)}}
  end

  @impl true
  def handle_cast({:fix_message, "j", raw_msg}, state) do
    msg = decode(raw_msg, state)

    Logger.error(
      "BusinessMessageReject: seq=#{Map.get(msg, :ref_seq_num)}, " <>
        "type=#{Map.get(msg, :ref_msg_type)}, " <>
        "reason=#{Map.get(msg, :business_reject_reason)}, text='#{Map.get(msg, :text)}'",
      source: state.process_name
    )

    {:noreply, state}
  end

  @impl true
  def handle_call(:get_positions, _from, state) do
    {:reply, state.positions, state}
  end

  @impl true
  def handle_call({:get_positions_by_symbol, symbol}, _from, state) do
    positions =
      state.positions
      |> Enum.filter(fn {_id, position} -> position.symbol == symbol end)
      |> Enum.map(fn {_id, position} -> position end)

    {:reply, positions, state}
  end

  @impl true
  def handle_call({:get_position, position_id}, _from, state) do
    {:reply, Map.get(state.positions, position_id), state}
  end

  @impl true
  def handle_call(:get_orders, _from, state) do
    {:reply, state.orders, state}
  end

  @impl true
  def handle_call({:get_order, order_id}, _from, state) do
    order =
      Map.get(state.orders, order_id) ||
        Enum.find_value(state.orders, fn {_key, order} ->
          if Map.get(order, :order_id) == order_id, do: order
        end)

    {:reply, order, state}
  end

  @impl true
  def handle_call(:get_collateral, _from, state) do
    {:reply, state.collateral, state}
  end

  @impl true
  def handle_call(:get_account_summary, _from, state) do
    {:reply, build_account_summary(state), state}
  end

  defp registry_key(connection_id, session_type),
    do: {connection_id, session_type, :portfolio}

  defp via(connection_id, session_type),
    do: {:via, Registry, {FixAlchemy.Registry, registry_key(connection_id, session_type)}}

  defp decode(raw_msg, state), do: Parser.process_message(raw_msg, state.spec_name)

  defp update_orders(orders, nil, _order, _msg), do: orders

  defp update_orders(orders, order_id, order, msg) do
    leaves_qty = Map.get(msg, :leaves_qty, "0")
    ord_status = Map.get(msg, :ord_status)
    active? = leaves_qty != "0" && ord_status not in @closed_order_statuses

    if active?, do: Map.put(orders, order_id, order), else: Map.delete(orders, order_id)
  end

  defp apply_execution_report(positions, msg, order, order_id, state) do
    ord_status = Map.get(msg, :ord_status)
    exec_type = Map.get(msg, :exec_type)
    symbol = Map.get(msg, :symbol)
    status_report? = exec_type == "I" || Map.get(msg, :mass_status_req_id) != nil

    cond do
      !(symbol && ord_status in ["1", "2"] && !status_report?) ->
        positions

      Map.get(msg, :fxcm_pos_id) == nil ->
        positions

      true ->
        apply_fill(positions, msg, order, order_id, state)
    end
  end

  defp apply_fill(positions, msg, order, order_id, state) do
    symbol = Map.get(msg, :symbol)
    side = Map.get(msg, :side)
    cum_qty = Map.get(msg, :cum_qty) || Map.get(msg, :last_qty) || "0"
    avg_px = Map.get(msg, :avg_px) || Map.get(msg, :last_px)

    position_id = Map.get(msg, :fxcm_pos_id)

    remaining_qty =
      remaining_quantity(Map.get(positions, position_id), Map.get(msg, :fxcm_ord_type), cum_qty)

    Logger.info(
      "ExecutionReport: symbol=#{symbol}, status=#{Map.get(msg, :ord_status)}, " <>
        "type=#{Map.get(msg, :exec_type)}, pos_id=#{position_id}, qty=#{cum_qty}, " <>
        "remaining=#{remaining_qty}, side=#{side}",
      source: state.process_name
    )

    if remaining_qty == "0" do
      Logger.info("Position closed via ExecutionReport: #{position_id}",
        source: state.process_name
      )

      Map.delete(positions, position_id)
    else
      position = %{
        symbol: symbol,
        size: remaining_qty,
        side: if(side == "1", do: :buy, else: :sell),
        avg_price: avg_px,
        via: :fill,
        position_id: position_id,
        order_id: order_id,
        last_update: DateTime.utc_now(),
        data: order
      }

      Map.put(positions, position_id, position)
    end
  end

  defp remaining_quantity(current_position, "CM", cum_qty) when not is_nil(current_position) do
    case {Integer.parse(Map.get(current_position, :size, "0")), Integer.parse(cum_qty)} do
      {{current, _}, {closed, _}} -> "#{max(0, current - closed)}"
      _ -> "0"
    end
  end

  defp remaining_quantity(_current_position, _ord_type, cum_qty), do: cum_qty

  defp apply_position_report(positions, raw_msg, state) do
    Logger.info("PositionReport raw: #{String.replace(raw_msg, <<1>>, "|")}",
      source: state.process_name
    )

    field_map = raw_msg |> Parser.split_fields() |> Map.new()

    symbol = Map.get(field_map, "55")
    pos_id = Map.get(field_map, "9041") || Map.get(field_map, "721")
    long_qty = Map.get(field_map, "704")
    short_qty = Map.get(field_map, "705")

    msg = decode(raw_msg, state)
    close_cl_ord_id = Map.get(msg, :fxcm_close_cl_ord_id)
    close_pnl = Map.get(msg, :fxcm_pos_close_pnl)
    pos_req_type = Map.get(msg, :pos_req_type)

    net = net_quantity(long_qty, short_qty)
    size = Integer.to_string(abs(net))
    side = if net >= 0, do: :buy, else: :sell

    Logger.info(
      "PositionReport: symbol=#{symbol}, pos_id=#{pos_id}, #{side} #{size} (net #{net}), " <>
        "req_type=#{inspect(pos_req_type)}",
      source: state.process_name
    )

    cond do
      !pos_id ->
        Logger.warning("PositionReport missing pos_id, not storing", source: state.process_name)
        positions

      close_cl_ord_id || close_pnl ->
        Logger.info("Position closed via PositionReport (close indicators present): #{pos_id}",
          source: state.process_name
        )

        Map.delete(positions, pos_id)

      pos_req_type == "1" ->
        Logger.debug("Skipping trade report (not a position snapshot): #{pos_id}",
          source: state.process_name
        )

        positions

      net == 0 ->
        Logger.info("Position closed via PositionReport (qty=0): #{pos_id}",
          source: state.process_name
        )

        Map.delete(positions, pos_id)

      true ->
        position = %{
          symbol: symbol,
          size: size,
          side: side,
          via: :report,
          avg_price: open_price(field_map, msg),
          unrealized_pl: Map.get(field_map, "900") || Map.get(msg, :settl_curr_amt),
          position_id: pos_id,
          order_id: Map.get(msg, :order_id),
          last_update: DateTime.utc_now(),
          data: Map.delete(msg, :raw)
        }

        Map.put(positions, pos_id, position)
    end
  end

  defp build_account_summary(%{collateral: collateral}) when is_map(collateral) do
    balance = parse_float(Map.get(collateral, :end_cash))
    equity = nonzero_or(parse_float(Map.get(collateral, :total_net_value)), balance)
    margin_used = parse_float(Map.get(collateral, :fxcm_used_margin))
    usable = nonzero_or(parse_float(Map.get(collateral, :margin_excess)), equity - margin_used)

    %{
      account_id: Map.get(collateral, :account) || "N/A",
      balance: balance,
      equity: equity,
      margin_used: margin_used,
      margin_available: usable,
      currency: presence(Map.get(collateral, :currency)),
      unrealized_pnl: 0.0
    }
  end

  defp build_account_summary(%{account: account}) when is_binary(account) and account != "" do
    %{
      account_id: account,
      balance: 0.0,
      equity: 0.0,
      margin_used: 0.0,
      margin_available: 0.0,
      currency: nil,
      unrealized_pnl: 0.0
    }
  end

  defp build_account_summary(_state), do: nil

  defp nonzero_or(value, fallback) when value == 0.0, do: fallback
  defp nonzero_or(value, _fallback), do: value

  defp presence(value) when is_binary(value) and value != "", do: value
  defp presence(_value), do: nil

  defp open_price(field_map, msg) do
    case parse_float(Map.get(field_map, "9121")) do
      price when price > 0 -> price
      _zero -> Map.get(msg, :settlement_price) || Map.get(msg, :settl_price)
    end
  end

  defp net_quantity(long_qty, short_qty) do
    case signed_int(long_qty) do
      0 -> -abs(signed_int(short_qty))
      long -> long
    end
  end

  defp signed_int(nil), do: 0
  defp signed_int(value) when is_integer(value), do: value

  defp signed_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, _remainder} -> int
      :error -> 0
    end
  end

  defp parse_float(nil), do: 0.0

  defp parse_float(value) when is_binary(value) do
    case Float.parse(value) do
      {float, _remainder} -> float
      :error -> 0.0
    end
  end

  defp parse_float(value) when is_number(value), do: value

  defp broadcast_orders_if_changed(state, orders) do
    if orders != state.orders do
      maybe_broadcast(
        state.pubsub_module,
        "orders:#{state.connection_id}",
        {:orders_update, FixAlchemy.Orders.summarize_all(orders)}
      )
    end
  end

  defp broadcast_if_changed(state, positions) do
    if positions != state.positions do
      maybe_broadcast(
        state.pubsub_module,
        "position_raw:#{state.connection_id}",
        {:position_update, positions}
      )
    end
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
