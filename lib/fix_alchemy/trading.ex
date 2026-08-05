defmodule FixAlchemy.Trading do
  @moduledoc """
  Generic FIX order-entry and account-read API.

  Every function takes the session's `FixAlchemy.Client` pid, resolves its
  `{connection_id, session_name}`, and either sends a FIX message through the
  engine or reads state a subscriber (`FixAlchemy.Portfolio` /
  `FixAlchemy.MarketData`) has accumulated. Outbound orders use named atom
  fields resolved to tags through the connection's dictionary; only standard FIX
  fields are built here.

  Venues that require their own tags on an order pass them as `:extra_fields`, a
  list of `{tag, value}` appended verbatim:

      FixAlchemy.Trading.order(conn, "EUR/USD", 1000, :sell,
        position_effect: "C",
        extra_fields: [{9041, "74615492"}]
      )

  This is the baseline `:fix` backend's order entry. Broker adapters reuse it and
  supply their own position identity and close semantics on top.
  """

  require Logger

  alias FixAlchemy.Client
  alias FixAlchemy.MarketData
  alias FixAlchemy.Portfolio

  @max_order_qty 100_000_000

  @doc """
  Send a market or price-typed order (35=D).

  Returns `{:error, :account_unknown}` if the account is not yet known — orders
  are gated on account discovery.
  """
  @spec order(GenServer.server(), binary(), integer(), atom() | binary(), keyword()) ::
          :ok | {:error, :account_unknown}
  def order(conn, symbol, size, side, opts \\ []) do
    with_account(conn, opts, fn account ->
      order_id = opts[:order_id] || "#{symbol}_#{DateTime.utc_now() |> DateTime.to_unix()}"

      fields =
        [
          {:account, account},
          {:order_qty, "#{size}"},
          {:cl_ord_id, order_id},
          {:ord_type, opts[:order_type] || "1"},
          {:side, normalize_side(side)},
          {:symbol, symbol},
          {:time_in_force, opts[:time_in_force] || "1"},
          {:transact_time, timestamp()}
        ]
        |> append_field(:price, opts[:price])
        |> append_field(:stop_px, opts[:stop_price])
        |> append_field(:position_effect, opts[:position_effect])
        |> append_extra(opts[:extra_fields])

      send_custom_message(conn, {"D", fields})
    end)
  end

  @doc "Place a limit order (35=D, OrdType=2)."
  @spec limit_order(
          GenServer.server(),
          binary(),
          integer(),
          atom() | binary(),
          binary(),
          keyword()
        ) :: :ok | {:error, :account_unknown}
  def limit_order(conn, symbol, size, side, price, opts \\ []) do
    with_account(conn, opts, fn account ->
      fields =
        [
          {:account, account},
          {:order_qty, "#{size}"},
          {:cl_ord_id,
           opts[:order_id] || "#{symbol}_#{DateTime.utc_now() |> DateTime.to_unix()}"},
          {:ord_type, "2"},
          {:price, "#{price}"},
          {:side, normalize_side(side)},
          {:symbol, symbol},
          {:time_in_force, opts[:time_in_force] || "1"},
          {:transact_time, timestamp()}
        ]
        |> append_field(:position_effect, opts[:position_effect])

      send_custom_message(conn, {"D", fields})
    end)
  end

  @doc "Place a stop order (35=D, OrdType=3)."
  @spec stop_order(
          GenServer.server(),
          binary(),
          integer(),
          atom() | binary(),
          binary(),
          keyword()
        ) :: :ok | {:error, :account_unknown}
  def stop_order(conn, symbol, size, side, stop_price, opts \\ []) do
    with_account(conn, opts, fn account ->
      fields =
        [
          {:account, account},
          {:order_qty, "#{size}"},
          {:cl_ord_id,
           opts[:order_id] || "#{symbol}_#{DateTime.utc_now() |> DateTime.to_unix()}"},
          {:ord_type, "3"},
          {:side, normalize_side(side)},
          {:symbol, symbol},
          {:time_in_force, opts[:time_in_force] || "1"},
          {:transact_time, timestamp()},
          {:stop_px, "#{stop_price}"}
        ]
        |> append_field(:position_effect, opts[:position_effect])

      send_custom_message(conn, {"D", fields})
    end)
  end

  @doc """
  Close a position by id with an offsetting order (position effect close).

  Sends a market order on the opposite side for the position's quantity. A
  broker adapter overrides this to use proprietary close semantics.
  """
  @spec close_position_by_id(GenServer.server(), binary(), integer() | nil, keyword()) ::
          :ok | {:error, term()}
  def close_position_by_id(conn, position_id, size, opts \\ []) do
    with {:ok, position} <- fetch_position(conn, position_id),
         {:ok, symbol} <- fetch_position_symbol(position, position_id),
         {:ok, signed_qty} <- resolve_signed_qty(size, position, position_id) do
      {close_side, close_size} = close_order_for(signed_qty, position)

      cond do
        close_size == 0 ->
          :ok

        close_size > @max_order_qty ->
          Logger.error(
            "Refusing to close #{position_id} (#{symbol}): quantity #{close_size} exceeds " <>
              "sane max #{@max_order_qty}, not sending."
          )

          {:error, :quantity_too_large}

        true ->
          order(conn, symbol, close_size, close_side, Keyword.put(opts, :position_effect, "C"))
      end
    end
  end

  @doc "Close every position for a symbol with offsetting orders."
  @spec close_all_for_symbol(GenServer.server(), binary(), keyword()) :: :ok
  def close_all_for_symbol(conn, symbol, opts \\ []) do
    conn
    |> get_positions_by_symbol(symbol)
    |> Enum.each(fn position ->
      close_position_by_id(conn, position.position_id, size_to_int(position.size), opts)
    end)

    :ok
  end

  @doc "Close all positions for a symbol by sending offsetting orders."
  @spec close_position(GenServer.server(), binary(), integer(), keyword()) :: :ok
  def close_position(conn, symbol, size, opts \\ []) do
    case get_positions_by_symbol(conn, symbol) do
      [] ->
        Logger.warning("No positions found for #{symbol}, defaulting close to sell")
        order(conn, symbol, size, :sell, Keyword.put(opts, :position_effect, "C"))

      positions ->
        Enum.each(positions, fn position ->
          close_side =
            case position.side do
              :buy -> :sell
              :sell -> :buy
              :long -> :sell
              :short -> :buy
            end

          order(conn, symbol, size, close_side, Keyword.put(opts, :position_effect, "C"))
        end)
    end
  end

  @doc """
  Send a contingency order group (35=E NewOrderList).

  `contingency` is `:oco`, `:oto`, `:els`, or a raw integer. Orders are maps
  with `:symbol`, `:quantity`, `:side`, and optionally `:type` (default
  `:market`), `:price`, `:stop_price`, `:tif` (default `:gtc`),
  `:position_effect`, and `:extra_fields`. All members share one ClOrdLinkID.
  """
  @spec order_list(GenServer.server(), atom() | integer(), [map()]) ::
          :ok | {:error, :account_unknown}
  def order_list(conn, contingency, orders) when is_list(orders) and orders != [] do
    with_account(conn, [], fn account ->
      list_id = "list_#{System.unique_integer([:positive])}"

      fields =
        [
          {:list_id, list_id},
          {1385, contingency_code(contingency)},
          {:tot_no_orders, length(orders)},
          {:no_orders, length(orders)}
        ] ++ list_member_fields(orders, list_id, account)

      send_custom_message(conn, {"E", fields})
    end)
  end

  @doc """
  Place an entry order with attached stop loss and/or take profit.

  ## Options

    * `:stop_loss` / `:take_profit` - protective prices
    * `:entry_type` - `:market` (default), `:limit`, `:stop`, `:stop_limit`
    * `:price` / `:entry_stop` - entry prices
    * `:tif` - time in force (default `:gtc`)
    * `:contingency` - group type (default `:els`)
  """
  @spec bracket_order(GenServer.server(), binary(), integer(), atom(), keyword()) ::
          :ok | {:error, :no_protection_given}
  def bracket_order(conn, symbol, quantity, side, opts) do
    protection =
      %{
        symbol: symbol,
        quantity: quantity,
        side: opposite(side),
        tif: opts[:tif] || :gtc,
        position_effect: nil,
        extra_fields: nil
      }
      |> protective_orders(opts[:stop_loss], opts[:take_profit])

    if protection == [] do
      {:error, :no_protection_given}
    else
      entry = %{
        symbol: symbol,
        quantity: quantity,
        side: side,
        type: opts[:entry_type] || :market,
        price: opts[:price],
        stop_price: opts[:entry_stop],
        tif: opts[:tif] || :gtc
      }

      order_list(conn, opts[:contingency] || :els, [entry | protection])
    end
  end

  @doc """
  Attach stop loss and/or take profit to an open position.

  Both given → an OCO pair; one given → a single closing order. Orders carry
  PositionEffect close; a venue that identifies the position with a proprietary
  tag passes it as `position[:extra_fields]`.
  """
  @spec attach_protection(GenServer.server(), map(), keyword()) ::
          :ok | {:error, :no_protection_given}
  def attach_protection(conn, position, opts) do
    orders =
      %{
        symbol: position.symbol,
        quantity: position.quantity,
        side: opposite(position.side),
        tif: opts[:tif] || :gtc,
        position_effect: "C",
        extra_fields: position[:extra_fields]
      }
      |> protective_orders(opts[:stop_loss], opts[:take_profit])

    case orders do
      [] -> {:error, :no_protection_given}
      [single] -> place_protective_single(conn, single)
      pair -> order_list(conn, :oco, pair)
    end
  end

  @doc "Cancel a working order (35=F)."
  @spec cancel_order(GenServer.server(), binary()) :: :ok | {:error, :order_not_found}
  def cancel_order(conn, order_id) do
    with_tracked_order(conn, order_id, fn order ->
      send_custom_message(
        conn,
        {"F",
         [
           {:order_id, order[:order_id]},
           {:orig_cl_ord_id, order[:cl_ord_id] || order[:order_id]},
           {:cl_ord_id, "cxl_#{System.unique_integer([:positive])}"},
           {:account, order[:account]},
           {:symbol, order[:symbol]},
           {:side, order[:side]},
           {:order_qty, order[:order_qty]},
           {:transact_time, timestamp()}
         ]}
      )
    end)
  end

  @doc "Amend a working order's price, stop price, or quantity (35=G)."
  @spec modify_order(GenServer.server(), binary(), keyword()) :: :ok | {:error, :order_not_found}
  def modify_order(conn, order_id, opts \\ []) do
    with_tracked_order(conn, order_id, fn order ->
      fields =
        [
          {:order_id, order[:order_id]},
          {:orig_cl_ord_id, order[:cl_ord_id] || order[:order_id]},
          {:cl_ord_id, "rpl_#{System.unique_integer([:positive])}"},
          {:account, order[:account]},
          {:symbol, order[:symbol]},
          {:side, order[:side]},
          {:ord_type, order[:ord_type]},
          {:order_qty, opts[:quantity] || opts[:size] || order[:order_qty]},
          {:time_in_force, order[:time_in_force] || "1"},
          {:transact_time, timestamp()}
        ]
        |> append_field(:price, opts[:price] || order[:price])
        |> append_field(:stop_px, opts[:stop_price] || order[:stop_px])

      send_custom_message(conn, {"G", fields})
    end)
  end

  @doc "Request a position report (35=AN)."
  @spec request_positions(GenServer.server(), keyword()) :: :ok
  def request_positions(conn, _opts \\ []) do
    account = get_account(conn)

    send_custom_message(
      conn,
      {"AN",
       [
         {710, "pos_#{System.system_time(:millisecond)}"},
         {724, "0"},
         {263, "1"},
         {1, account},
         {60, timestamp()},
         {581, "1"},
         {715, DateTime.utc_now() |> DateTime.to_date() |> Date.to_iso8601(:basic)}
       ]}
    )
  end

  @doc "Request open orders (35=AF)."
  @spec request_orders(GenServer.server()) :: :ok
  def request_orders(conn) do
    send_custom_message(
      conn,
      {"AF", [{584, "orders_#{System.system_time(:millisecond)}"}, {585, "7"}]}
    )
  end

  @doc "Request a fresh CollateralInquiry (35=BB)."
  @spec request_collateral(GenServer.server()) :: :ok
  def request_collateral(conn) do
    send_custom_message(conn, {"BB", [{263, "1"}, {909, "3"}]})
  end

  @doc "Request the security list (35=x)."
  @spec request_instruments(GenServer.server()) :: :ok
  def request_instruments(conn) do
    send_custom_message(conn, {"x", [{320, 2}, {559, "4"}]})
  end

  @doc """
  Subscribe to streaming market data for instruments (35=V).

  Each instrument is registered as a logon-persistent send on the engine
  (`FixAlchemy.Client.register_logon_send/3`), so the MarketDataRequest is sent
  once the session is logged in and re-sent on every reconnect — the retry lives
  in the engine, not here.
  """
  @spec subscribe_market_data(GenServer.server(), binary() | [binary()]) :: :ok
  def subscribe_market_data(conn, instrument) when is_binary(instrument) do
    subscribe_market_data(conn, [instrument])
  end

  def subscribe_market_data(conn, instruments) when is_list(instruments) do
    Enum.each(instruments, fn symbol ->
      Client.register_logon_send(conn, {:market_data, symbol}, {"V", md_request_fields(symbol)})
    end)
  end

  @doc "Unsubscribe from streaming market data for instruments (35=V)."
  @spec unsubscribe_market_data(GenServer.server(), binary() | [binary()]) :: :ok
  def unsubscribe_market_data(conn, instrument) when is_binary(instrument) do
    unsubscribe_market_data(conn, [instrument])
  end

  def unsubscribe_market_data(conn, instruments) when is_list(instruments) do
    Enum.each(instruments, fn symbol ->
      Client.cancel_logon_send(conn, {:market_data, symbol})
      send_custom_message(conn, {"V", md_unsubscribe_fields(symbol)})
    end)
  end

  @doc "Fetch historical candles over the session (see `FixAlchemy.MarketData`)."
  @spec request_historical_candles(GenServer.server(), binary(), keyword()) ::
          {:ok, [map()]} | {:error, term()}
  def request_historical_candles(conn, symbol, opts \\ []) do
    {connection_id, session_name} = session_key(conn)
    MarketData.request_historical_candles(connection_id, session_name, symbol, opts)
  end

  @doc "The account this session's orders and account reads use."
  @spec get_account(GenServer.server()) :: binary() | nil
  def get_account(conn) do
    {connection_id, session_name} = session_key(conn)
    Portfolio.get_account(connection_id, session_name)
  end

  @doc """
  The accounts this session holds, in the order the venue first named them.

  Any of them may be passed as `set_active_account/2`'s account, or as an
  order's `:account` option.
  """
  @spec list_accounts(GenServer.server()) :: [binary()]
  def list_accounts(conn) do
    {connection_id, session_name} = session_key(conn)
    Portfolio.list_accounts(connection_id, session_name)
  end

  @doc """
  Select the account this session's orders and account reads use.

  `account` must be one of `list_accounts/1`.
  """
  @spec set_active_account(GenServer.server(), binary()) :: :ok | {:error, :unknown_account}
  def set_active_account(conn, account) do
    {connection_id, session_name} = session_key(conn)
    Portfolio.set_active_account(connection_id, session_name, account)
  end

  @spec get_positions(GenServer.server()) :: map()
  def get_positions(conn) do
    {connection_id, session_name} = session_key(conn)
    Portfolio.get_positions(connection_id, session_name)
  end

  @spec get_positions_by_symbol(GenServer.server(), binary()) :: [map()]
  def get_positions_by_symbol(conn, symbol) do
    {connection_id, session_name} = session_key(conn)
    Portfolio.get_positions_by_symbol(connection_id, session_name, symbol)
  end

  @spec get_position(GenServer.server(), binary()) :: map() | nil
  def get_position(conn, position_id) do
    {connection_id, session_name} = session_key(conn)
    Portfolio.get_position(connection_id, session_name, position_id)
  end

  @spec get_orders(GenServer.server()) :: map()
  def get_orders(conn) do
    {connection_id, session_name} = session_key(conn)
    Portfolio.get_orders(connection_id, session_name)
  end

  @spec get_order(GenServer.server(), binary()) :: map() | nil
  def get_order(conn, order_id) do
    {connection_id, session_name} = session_key(conn)
    Portfolio.get_order(connection_id, session_name, order_id)
  end

  @spec get_collateral(GenServer.server()) :: map() | nil
  def get_collateral(conn) do
    {connection_id, session_name} = session_key(conn)
    Portfolio.get_collateral(connection_id, session_name)
  end

  @spec get_account_summary(GenServer.server()) :: map() | nil
  def get_account_summary(conn) do
    {connection_id, session_name} = session_key(conn)
    Portfolio.get_account_summary(connection_id, session_name)
  end

  @spec list_instruments(GenServer.server()) :: [binary()]
  def list_instruments(conn) do
    {connection_id, session_name} = session_key(conn)
    MarketData.list_instruments(connection_id, session_name)
  end

  @spec get_instrument(GenServer.server(), binary()) :: map() | nil
  def get_instrument(conn, instrument) do
    {connection_id, session_name} = session_key(conn)
    MarketData.get_instrument(connection_id, session_name, instrument)
  end

  @spec get_capabilities(GenServer.server()) :: FixAlchemy.Capabilities.t()
  def get_capabilities(conn), do: Client.get_capabilities(conn)

  defp md_request_fields(symbol) do
    [
      {262, "md_#{symbol}"},
      {263, "1"},
      {264, "1"},
      {265, "1"},
      {267, "2"},
      {269, "0"},
      {269, "1"},
      {146, "1"},
      {55, symbol}
    ]
  end

  defp md_unsubscribe_fields(symbol) do
    [
      {262, "md_#{symbol}"},
      {263, "2"},
      {264, "1"},
      {265, "1"},
      {267, "2"},
      {269, "0"},
      {269, "1"},
      {146, "1"},
      {55, symbol}
    ]
  end

  defp send_custom_message(conn, message), do: Client.send_custom_message(conn, message)

  defp session_key(conn), do: Client.session_key(conn)

  @doc """
  Run `fun` with the account an order is to be sent for.

  The account is `opts[:account]` when the caller names one, else the account
  selected with `set_active_account/2`, else the first the venue named, else the
  `:account` the session was started with. Returns
  `{:error, :account_unknown}` when none of those is known, which is how order
  entry is gated on account discovery.
  """
  @spec with_account(GenServer.server(), keyword(), (binary() -> result)) ::
          result | {:error, :account_unknown}
        when result: term()
  def with_account(conn, opts, fun) do
    case opts[:account] || get_account(conn) do
      account when is_binary(account) and account != "" -> fun.(account)
      _account_unknown -> {:error, :account_unknown}
    end
  end

  @doc false
  def timestamp do
    <<ret::binary-size(21), _::binary>> =
      DateTime.utc_now() |> Calendar.strftime("%Y%m%d-%H:%M:%S.%f")

    ret
  end

  @doc false
  def normalize_side(side) when side in [1, "buy", "b", "Buy", "BUY", "B", :buy], do: 1
  def normalize_side(side) when side in [2, "sell", "s", "Sell", "SELL", "S", :sell], do: 2
  def normalize_side(_side), do: nil

  @doc false
  def size_to_int(size) when is_integer(size), do: size

  def size_to_int(size) when is_binary(size) do
    case Integer.parse(size) do
      {int, _rest} -> int
      :error -> 0
    end
  end

  def size_to_int(_size), do: 0

  defp fetch_position(conn, position_id) do
    case get_position(conn, position_id) do
      nil ->
        Logger.error("Position #{position_id} not found, cannot close")
        {:error, :position_not_found}

      position ->
        {:ok, position}
    end
  end

  defp fetch_position_symbol(position, position_id) do
    case position[:symbol] do
      nil ->
        Logger.error("Position #{position_id} has no symbol: #{inspect(position)}")
        {:error, :no_symbol}

      symbol ->
        {:ok, symbol}
    end
  end

  defp resolve_signed_qty(size, _position, _position_id) when is_integer(size), do: {:ok, size}

  defp resolve_signed_qty(nil, position, position_id) do
    case position[:size] do
      nil ->
        Logger.error("Could not determine position size for #{position_id}: #{inspect(position)}")
        {:error, :no_size}

      size when is_binary(size) ->
        {:ok, String.to_integer(size)}

      size when is_integer(size) ->
        {:ok, size}
    end
  end

  defp close_order_for(signed_qty, position) do
    long? =
      cond do
        signed_qty < 0 -> false
        position[:side] in [:sell, :short] -> false
        true -> true
      end

    close_side = if long?, do: :sell, else: :buy
    {close_side, abs(signed_qty)}
  end

  defp append_field(fields, _tag, nil), do: fields
  defp append_field(fields, tag, value), do: fields ++ [{tag, "#{value}"}]

  defp append_extra(fields, nil), do: fields

  defp append_extra(fields, extra) when is_list(extra),
    do: fields ++ Enum.map(extra, fn {tag, value} -> {tag, "#{value}"} end)

  defp contingency_code(:oco), do: 1
  defp contingency_code(:oto), do: 2
  defp contingency_code(:els), do: 3
  defp contingency_code(code) when is_integer(code), do: code

  defp list_member_fields(orders, link_id, account) do
    orders
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {order, seq} ->
      [
        {:cl_ord_id, order[:cl_ord_id] || "#{link_id}_#{seq}"},
        {:list_seq_no, seq},
        {:cl_ord_link_id, link_id},
        {:account, order[:account] || account},
        {:symbol, order.symbol},
        {:side, normalize_side(order.side)},
        {:transact_time, timestamp()},
        {:order_qty, "#{order.quantity}"},
        {:ord_type, order_type_code(order[:type] || :market)},
        {:time_in_force, tif_code(order[:tif] || :gtc)}
      ]
      |> append_field(:price, order[:price])
      |> append_field(:stop_px, order[:stop_price])
      |> append_field(:position_effect, order[:position_effect])
      |> append_extra(order[:extra_fields])
    end)
  end

  defp protective_orders(base, stop_loss, take_profit) do
    stop = if stop_loss, do: [Map.merge(base, %{type: :stop, stop_price: stop_loss})], else: []
    profit = if take_profit, do: [Map.merge(base, %{type: :limit, price: take_profit})], else: []

    stop ++ profit
  end

  defp place_protective_single(conn, order) do
    with_account(conn, [account: order[:account]], fn account ->
      fields =
        [
          {:account, account},
          {:order_qty, "#{order.quantity}"},
          {:cl_ord_id, "prot_#{System.unique_integer([:positive])}"},
          {:ord_type, order_type_code(order.type)},
          {:side, normalize_side(order.side)},
          {:symbol, order.symbol},
          {:time_in_force, tif_code(order[:tif] || :gtc)},
          {:transact_time, timestamp()}
        ]
        |> append_field(:price, order[:price])
        |> append_field(:stop_px, order[:stop_price])
        |> append_field(:position_effect, order[:position_effect])
        |> append_extra(order[:extra_fields])

      send_custom_message(conn, {"D", fields})
    end)
  end

  defp order_type_code(type) when is_atom(type),
    do: FixAlchemy.Capabilities.order_type_code(type) || "1"

  defp order_type_code(code) when is_binary(code), do: code

  defp tif_code(tif) when is_atom(tif), do: FixAlchemy.Capabilities.tif_code(tif) || "1"
  defp tif_code(code) when is_binary(code), do: code

  defp opposite(side) when side in [:buy, 1, "1", "buy", "B"], do: :sell
  defp opposite(_side), do: :buy

  defp with_tracked_order(conn, order_id, fun) do
    {connection_id, session_name} = session_key(conn)

    case Portfolio.get_order(connection_id, session_name, order_id) do
      nil ->
        Logger.warning(
          "Order #{inspect(order_id)} not tracked; known orders: " <>
            inspect(Map.keys(Portfolio.get_orders(connection_id, session_name)))
        )

        {:error, :order_not_found}

      order ->
        fun.(order)
    end
  end
end
