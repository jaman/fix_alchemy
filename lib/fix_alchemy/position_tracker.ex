defmodule FixAlchemy.PositionTracker do
  @moduledoc """
  Tracks positions and calculates P&L for FIX connections.

  Subscribes to position updates from FIX Client and market data updates,
  calculates unrealized P&L, and broadcasts enriched position and account data.
  """

  use GenServer
  require Logger

  defstruct [
    :connection_id,
    :base_currency,
    positions: %{},
    current_prices: %{},
    initial_balance: 10_000.0,
    realized_pnl: 0.0
  ]

  def start_link(opts) do
    connection_id = Keyword.fetch!(opts, :connection_id)
    name = {:via, Registry, {FixAlchemy.Registry, {connection_id, :position_tracker}}}
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  def child_spec(opts) do
    %{
      id: {__MODULE__, Keyword.fetch!(opts, :connection_id)},
      start: {__MODULE__, :start_link, [opts]},
      restart: :temporary
    }
  end

  @impl true
  def init(opts) do
    connection_id = Keyword.fetch!(opts, :connection_id)
    base_currency = Keyword.get(opts, :base_currency, "USD")
    initial_balance = Keyword.get(opts, :initial_balance, 10_000.0)

    if connected?() do
      Phoenix.PubSub.subscribe(TradeAlchemy.PubSub, "position_raw:#{connection_id}")
    end

    state = %__MODULE__{
      connection_id: connection_id,
      base_currency: base_currency,
      initial_balance: initial_balance,
      positions: %{},
      current_prices: %{},
      realized_pnl: 0.0
    }

    #    Logger.info("PositionTracker started for connection: #{connection_id}")
    {:ok, state}
  end

  defp connected?, do: Process.whereis(Phoenix.PubSub) != nil

  @impl true
  def handle_info({:position_update, positions}, state) do
    #    Logger.debug("PositionTracker received positions: #{inspect(Map.keys(positions))} positions")
    positions_map = normalize_positions(positions)

    Logger.debug(
      "Normalized positions: #{inspect(positions_map |> Map.values() |> Enum.map(&Map.take(&1, [:id, :symbol, :quantity, :entry_price])))}"
    )

    old_symbols = state.positions |> Map.values() |> Enum.map(& &1.symbol) |> MapSet.new()
    new_symbols = positions_map |> Map.values() |> Enum.map(& &1.symbol) |> MapSet.new()

    to_subscribe = MapSet.difference(new_symbols, old_symbols) |> MapSet.to_list()
    to_unsubscribe = MapSet.difference(old_symbols, new_symbols) |> MapSet.to_list()

    Enum.each(to_subscribe, fn symbol ->
      Logger.debug("PositionTracker subscribing to market data for #{symbol}")

      topic = "instruments:#{state.connection_id}:#{symbol}"
      Phoenix.PubSub.subscribe(TradeAlchemy.PubSub, topic)

      case TradeAlchemy.Trading.SubscriptionManager.subscribe(
             self(),
             topic,
             %{source: :position_tracker}
           ) do
        {:ok, :created} ->
          Logger.debug("First subscriber - requesting market data from broker for #{symbol}")

          case FixAlchemy.TradingBackend.subscribe_market_data(
                 state.connection_id,
                 [symbol],
                 TradeAlchemy.PubSub,
                 topic
               ) do
            :ok ->
              Logger.debug("Successfully requested market data for #{symbol}")

            {:error, reason} ->
              Logger.warning("Failed to request market data for #{symbol}: #{inspect(reason)}")
              Process.send_after(self(), {:retry_subscribe, symbol}, 2000)
          end

        {:ok, :joined} ->
          Logger.debug("Joined existing subscription for #{symbol}")

        {:error, reason} ->
          Logger.warning("Failed to register subscription for #{symbol}: #{inspect(reason)}")
      end
    end)

    Enum.each(to_unsubscribe, fn symbol ->
      Logger.debug("PositionTracker unsubscribing from market data for #{symbol}")

      topic = "instruments:#{state.connection_id}:#{symbol}"
      Phoenix.PubSub.unsubscribe(TradeAlchemy.PubSub, topic)

      case TradeAlchemy.Trading.SubscriptionManager.unsubscribe(self(), topic) do
        {:ok, :destroyed} ->
          Logger.debug("Last subscriber left - unsubscribing from broker for #{symbol}")
          FixAlchemy.TradingBackend.unsubscribe_market_data(state.connection_id, [symbol])

        {:ok, :left} ->
          Logger.debug("Other subscribers remain for #{symbol}, keeping broker subscription")

        {:error, reason} ->
          Logger.warning("Failed to unregister subscription for #{symbol}: #{inspect(reason)}")
      end
    end)

    positions_with_pnl =
      calculate_all_pnl(positions_map, state.current_prices, state.base_currency)

    new_state = %{state | positions: positions_with_pnl}

    broadcast_positions(new_state)
    broadcast_account_update(new_state)

    {:noreply, new_state}
  end

  @impl true
  def handle_info({:market_data_update, _connection_id, symbol, data}, state) do
    price_data = %{
      bid: parse_float(Map.get(data, :bid)),
      ask: parse_float(Map.get(data, :ask))
    }

    #    Logger.debug("PositionTracker received market data for #{symbol}: bid=#{price_data.bid}, ask=#{price_data.ask}")

    new_current_prices = Map.put(state.current_prices, symbol, price_data)

    positions_with_pnl =
      calculate_all_pnl(state.positions, new_current_prices, state.base_currency)

    new_state = %{state | positions: positions_with_pnl, current_prices: new_current_prices}

    _total_pnl = positions_with_pnl |> Map.values() |> Enum.map(& &1.unrealized_pnl) |> Enum.sum()

    broadcast_positions(new_state)
    broadcast_account_update(new_state)

    {:noreply, new_state}
  end

  @impl true
  def handle_info({:retry_subscribe, symbol}, state) do
    Logger.debug("Retrying market data subscription for #{symbol}")

    case FixAlchemy.TradingBackend.subscribe_market_data(
           state.connection_id,
           [symbol],
           TradeAlchemy.PubSub,
           "instruments:#{state.connection_id}:#{symbol}"
         ) do
      :ok ->
        Logger.debug("Successfully subscribed to market data for #{symbol} on retry")

      {:error, reason} ->
        Logger.warning("Retry failed for #{symbol}: #{inspect(reason)}. Will retry again.")
        Process.send_after(self(), {:retry_subscribe, symbol}, 2000)
    end

    {:noreply, state}
  end

  @impl true
  def handle_info(_msg, state) do
    {:noreply, state}
  end

  defp normalize_positions(positions) when is_map(positions) do
    positions
    |> Enum.map(fn {id, pos} ->
      {id, normalize_position(pos)}
    end)
    |> Map.new()
  end

  defp normalize_position(pos) when is_map(pos) do
    data = if Map.has_key?(pos, :data), do: pos.data, else: pos

    pos_id =
      Map.get(data, :position_id) || Map.get(data, :fxcm_pos_id) || Map.get(pos, :position_id) ||
        Map.get(pos, :fxcm_pos_id)

    quantity = parse_float(Map.get(data, :size) || Map.get(pos, :size)) || 0.0

    entry =
      parse_float(
        Map.get(data, :avg_price) || Map.get(data, :settl_price) || Map.get(pos, :avg_price)
      ) || 0.0

    %{
      id: pos_id,
      symbol: Map.get(data, :symbol) || Map.get(pos, :symbol),
      side: normalize_side(Map.get(data, :side) || Map.get(pos, :side)),
      quantity: quantity,
      entry_price: entry,
      current_price: entry,
      unrealized_pnl: 0.0,
      order_id: Map.get(data, :order_id) || Map.get(pos, :order_id)
    }
  end

  defp normalize_side(nil), do: :buy
  defp normalize_side(side) when side in [:buy, "buy", "1"], do: :buy
  defp normalize_side(side) when side in [:sell, "sell", "2"], do: :sell
  defp normalize_side(side) when side in [:long, "long"], do: :buy
  defp normalize_side(side) when side in [:short, "short"], do: :sell
  defp normalize_side(_), do: :buy

  defp calculate_all_pnl(positions, current_prices, base_currency) do
    positions
    |> Enum.map(fn {id, pos} ->
      {pnl, current_price} = calculate_position_pnl(pos, current_prices, base_currency)

      updated_pos =
        pos
        |> Map.put(:unrealized_pnl, pnl)
        |> Map.put(:current_price, current_price)

      {id, updated_pos}
    end)
    |> Map.new()
  end

  defp calculate_position_pnl(position, current_prices, base_currency) do
    symbol = position.symbol
    price_data = Map.get(current_prices, symbol)

    if price_data && position.entry_price && position.quantity do
      current_price =
        case position.side do
          :buy -> price_data.bid
          :sell -> price_data.ask
        end

      price_diff =
        case position.side do
          :buy -> current_price - position.entry_price
          :sell -> position.entry_price - current_price
        end

      pnl =
        calculate_pnl_in_base_currency(
          symbol,
          price_diff,
          current_price,
          position.quantity,
          base_currency,
          current_prices
        )

      {pnl, current_price}
    else
      {0.0, position.entry_price}
    end
  end

  defp calculate_pnl_in_base_currency(
         symbol,
         price_diff,
         _current_price,
         quantity,
         base_currency,
         current_prices
       ) do
    cond do
      quote_currency_is_base?(symbol, base_currency) ->
        price_diff * quantity

      base_currency_is_base?(symbol, base_currency) ->
        price_diff * quantity

      true ->
        calculate_cross_pair_pnl(symbol, price_diff, quantity, base_currency, current_prices)
    end
  end

  defp calculate_cross_pair_pnl(symbol, price_diff, quantity, base_currency, current_prices) do
    quote_currency = String.slice(symbol, -3, 3)
    conversion_pair = "#{base_currency}#{quote_currency}"

    case Map.get(current_prices, conversion_pair) do
      nil ->
        0.0

      conversion_price ->
        pnl_in_quote = price_diff * quantity
        pnl_in_quote / conversion_price.bid
    end
  end

  defp quote_currency_is_base?(symbol, base_currency) do
    String.ends_with?(symbol, base_currency)
  end

  defp base_currency_is_base?(symbol, base_currency) do
    String.starts_with?(symbol, base_currency)
  end

  defp parse_float(nil), do: nil
  defp parse_float(val) when is_float(val), do: val
  defp parse_float(val) when is_integer(val), do: val * 1.0

  defp parse_float(val) when is_binary(val) do
    case Float.parse(val) do
      {num, _} -> num
      :error -> nil
    end
  end

  defp parse_float(_), do: nil

  defp broadcast_positions(state) do
    positions_by_symbol =
      state.positions
      |> Map.values()
      |> Enum.map(fn pos -> Map.put(pos, :connection_id, state.connection_id) end)
      |> Enum.group_by(& &1.symbol)

    Phoenix.PubSub.broadcast(
      TradeAlchemy.PubSub,
      "position:#{state.connection_id}",
      {:position_update, positions_by_symbol}
    )
  end

  defp broadcast_account_update(state) do
    total_unrealized_pnl =
      state.positions
      |> Map.values()
      |> Enum.map(& &1.unrealized_pnl)
      |> Enum.sum()

    balance = state.initial_balance + state.realized_pnl
    equity = balance + total_unrealized_pnl

    account_data = %{
      balance: balance,
      equity: equity,
      unrealized_pnl: total_unrealized_pnl,
      realized_pnl: state.realized_pnl,
      total_pnl: state.realized_pnl + total_unrealized_pnl,
      margin_used: 0.0,
      margin_available: equity,
      base_currency: state.base_currency
    }

    Phoenix.PubSub.broadcast(
      TradeAlchemy.PubSub,
      "account:#{state.connection_id}",
      {:account_update, account_data}
    )
  end
end
