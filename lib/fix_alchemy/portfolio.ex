defmodule FixAlchemy.Portfolio do
  @moduledoc """
  Base for a per-session portfolio subscriber.

  `use FixAlchemy.Portfolio` gives a GenServer that owns positions, orders,
  and account state for one FIX session. It subscribes to the session's
  execution, position, and reject message types on the `FixAlchemy.Client`
  dispatch bus and processes each off the socket loop, so trading state and the
  TCP session survive independently of any single message's decoding.

  The defaults implement plain-FIX portfolio tracking: working orders from
  ExecutionReports, net-per-symbol positions from fills and PositionReports, and
  an account summary derived from the account in force.

  ## Accounts

  A session holds every account the venue names on the messages it sends, in the
  order they were first seen. `list_accounts/2` returns them; `get_account/2`
  returns the one in force — the account `set_active_account/3` selected, else
  the first reported, else the `:account` given at start, which applies only
  while the venue has reported none. `set_active_account/3` accepts an account
  drawn from `list_accounts/2` and rejects any other with
  `{:error, :unknown_account}`.

  An adapter records an account the base does not see with `observe_account/2`,
  and files a CollateralReport under the account it belongs to with
  `put_collateral/3`; `collateral/1` reads back the report for the account in
  force.

  A broker adapter overrides the callbacks with `@impl FixAlchemy.Portfolio` to
  add proprietary identity (e.g. a position id tag), collateral handling, or
  extra message types, while reusing the get/broadcast machinery:

      defmodule MyBroker.Portfolio do
        use FixAlchemy.Portfolio

        @impl FixAlchemy.Portfolio
        def subscribed_types, do: super() ++ ["BA"]

        @impl FixAlchemy.Portfolio
        def handle_message("BA", raw, meta, state), do: apply_collateral(raw, state)
        def handle_message(type, raw, meta, state), do: super(type, raw, meta, state)
      end

  ## Adapter state

  State the base does not model — a trade blotter, per-asset-class bookkeeping —
  goes in the `:extra` map, read back with `get_extra/2,3`:

      def handle_message("AE", raw, _meta, state) do
        trade = raw |> FixAlchemy.Portfolio.decode(state) |> Map.delete(:raw)
        update_in(state.extra, &Map.update(&1, :trades, [trade], fn ts -> [trade | ts] end))
      end

  `:extra` is deliberately outside the change-detection that broadcasts positions,
  orders, and the account summary, so holding state there costs nothing per
  message. An adapter that wants its own updates published calls
  `FixAlchemy.Portfolio.broadcast/3`.
  """

  require Logger

  alias FixAlchemy.Parser

  @doc "Message types this portfolio subscribes to (default execution/position/reject)."
  @callback subscribed_types() :: [binary()]

  @doc "Handle a dispatched message, returning the new state."
  @callback handle_message(type :: binary(), raw :: binary(), meta :: map(), state :: term()) ::
              term()

  @doc "Fold an ExecutionReport into the positions map."
  @callback apply_execution_report(
              positions :: map(),
              msg :: map(),
              order :: map(),
              order_id :: binary() | nil,
              state :: term()
            ) :: map()

  @doc "Fold a PositionReport into the positions map."
  @callback apply_position_report(positions :: map(), raw_msg :: binary(), state :: term()) ::
              map()

  @doc "Build the backend-neutral account summary from current state."
  @callback build_account_summary(state :: term()) :: map() | nil

  @doc """
  Realized P&L for a position that has just closed.

  `closed` is the position as it stood before the message that closed it;
  `msg` is that decoded message. The default answers from the prices the
  session saw. A venue that states the figure itself overrides this and
  returns what it stated.
  """
  @callback realized_pnl(closed :: map(), msg :: map(), state :: term()) :: float()

  @doc "Normalize the tracked orders map for broadcast."
  @callback summarize_orders(orders :: map()) :: [map()]

  @closed_order_statuses ["2", "4", "7", "8", "C"]

  @doc "The account this session's orders and account reads use."
  @spec get_account(binary(), FixAlchemy.SessionConfig.name()) :: binary() | nil
  def get_account(connection_id, session_name),
    do: GenServer.call(via(connection_id, session_name), :get_account)

  @doc """
  The accounts this session holds, in the order the venue first named them.

  Falls back to the `:account` the session was started with while the venue has
  named none, and is empty when neither is known.
  """
  @spec list_accounts(binary(), FixAlchemy.SessionConfig.name()) :: [binary()]
  def list_accounts(connection_id, session_name),
    do: GenServer.call(via(connection_id, session_name), :list_accounts)

  @doc """
  Select the account this session's orders and account reads use.

  `account` must be one of `list_accounts/2`.
  """
  @spec set_active_account(binary(), FixAlchemy.SessionConfig.name(), binary()) ::
          :ok | {:error, :unknown_account}
  def set_active_account(connection_id, session_name, account),
    do: GenServer.call(via(connection_id, session_name), {:set_active_account, account})

  @spec get_positions(binary(), FixAlchemy.SessionConfig.name()) :: map()
  def get_positions(connection_id, session_name),
    do: GenServer.call(via(connection_id, session_name), :get_positions)

  @spec get_positions_by_symbol(binary(), FixAlchemy.SessionConfig.name(), binary()) :: [map()]
  def get_positions_by_symbol(connection_id, session_name, symbol),
    do: GenServer.call(via(connection_id, session_name), {:get_positions_by_symbol, symbol})

  @spec get_position(binary(), FixAlchemy.SessionConfig.name(), binary()) :: map() | nil
  def get_position(connection_id, session_name, position_id),
    do: GenServer.call(via(connection_id, session_name), {:get_position, position_id})

  @spec get_orders(binary(), FixAlchemy.SessionConfig.name()) :: map()
  def get_orders(connection_id, session_name),
    do: GenServer.call(via(connection_id, session_name), :get_orders)

  @spec get_order(binary(), FixAlchemy.SessionConfig.name(), binary()) :: map() | nil
  def get_order(connection_id, session_name, order_id),
    do: GenServer.call(via(connection_id, session_name), {:get_order, order_id})

  @spec get_collateral(binary(), FixAlchemy.SessionConfig.name()) :: map() | nil
  def get_collateral(connection_id, session_name),
    do: GenServer.call(via(connection_id, session_name), :get_collateral)

  @spec get_account_summary(binary(), FixAlchemy.SessionConfig.name()) :: map() | nil
  def get_account_summary(connection_id, session_name),
    do: GenServer.call(via(connection_id, session_name), :get_account_summary)

  @doc """
  Adapter-owned state the base does not model.

  Returns the whole `:extra` map, or the value under `key` when given.
  """
  @spec get_extra(binary(), FixAlchemy.SessionConfig.name()) :: map()
  def get_extra(connection_id, session_name),
    do: GenServer.call(via(connection_id, session_name), :get_extra)

  @spec get_extra(binary(), FixAlchemy.SessionConfig.name(), term()) :: term()
  def get_extra(connection_id, session_name, key),
    do: GenServer.call(via(connection_id, session_name), {:get_extra, key})

  @doc """
  The accounts `state` holds, in the order they were first seen.

  The account `state` was started with stands in while the venue has named none.
  """
  @spec accounts(term()) :: [binary()]
  def accounts(%{accounts: []} = state), do: List.wrap(present(state.default_account))
  def accounts(state), do: state.accounts

  @doc "The account `state`'s orders and account reads use."
  @spec active_account(term()) :: binary() | nil
  def active_account(state), do: state.active_account || List.first(accounts(state))

  @doc """
  Record `account` as one the venue has named.

  Blank and already-known accounts leave `state` as it is.
  """
  @spec observe_account(term(), binary() | nil) :: term()
  def observe_account(state, account) do
    case present(account) do
      nil -> state
      known -> %{state | accounts: append_new(state.accounts, known)}
    end
  end

  defp append_new(accounts, account) do
    if account in accounts, do: accounts, else: accounts ++ [account]
  end

  @doc """
  File a CollateralReport under the account it reports on.

  A report naming no account is filed as the session's own, read back when the
  account in force has no report of its own.
  """
  @spec put_collateral(term(), binary() | nil, map()) :: term()
  def put_collateral(state, account, report) do
    state = observe_account(state, account)
    %{state | collaterals: Map.put(state.collaterals, present(account), report)}
  end

  @doc "The CollateralReport for the account in force."
  @spec collateral(term()) :: map() | nil
  def collateral(state) do
    Map.get(state.collaterals, active_account(state)) || Map.get(state.collaterals, nil)
  end

  @doc false
  def observe_reported_account(state, raw_msg) do
    case List.keyfind(Parser.split_fields(raw_msg), "1", 0) do
      {"1", account} -> observe_account(state, account)
      nil -> state
    end
  end

  defp present(value) when is_binary(value) and value != "", do: value
  defp present(_value), do: nil

  @doc false
  def registry_key(connection_id, session_name), do: {connection_id, session_name, :portfolio}

  @doc false
  def via(connection_id, session_name),
    do: {:via, Registry, {FixAlchemy.Registry, registry_key(connection_id, session_name)}}

  @doc "Decode a raw message into a field map using the session's dictionary."
  @spec decode(binary(), term()) :: map()
  def decode(raw_msg, state), do: Parser.process_message(raw_msg, state.spec_name)

  @doc false
  def update_orders(orders, nil, _order, _msg), do: orders

  def update_orders(orders, order_id, order, msg) do
    leaves_qty = Map.get(msg, :leaves_qty, "0")
    ord_status = Map.get(msg, :ord_status)
    active? = leaves_qty != "0" && ord_status not in @closed_order_statuses

    orders = drop_superseded(orders, msg, order_id)

    cond do
      active? && order_id -> Map.put(orders, order_id, order)
      active? -> orders
      true -> drop_order(orders, msg)
    end
  end

  defp drop_superseded(orders, msg, order_id) do
    case Map.get(msg, :orig_cl_ord_id) do
      nil ->
        orders

      ^order_id ->
        orders

      orig ->
        orders
        |> Enum.reject(fn {key, tracked} ->
          key == orig or Map.get(tracked, :cl_ord_id) == orig or
            Map.get(tracked, :order_id) == orig
        end)
        |> Map.new()
    end
  end

  @doc false
  def drop_order(orders, msg) do
    ids =
      [Map.get(msg, :order_id), Map.get(msg, :orig_cl_ord_id), Map.get(msg, :cl_ord_id)]
      |> Enum.reject(&is_nil/1)
      |> MapSet.new()

    orders
    |> Enum.reject(fn {key, tracked} ->
      MapSet.member?(ids, key) or
        MapSet.member?(ids, Map.get(tracked, :order_id)) or
        MapSet.member?(ids, Map.get(tracked, :cl_ord_id))
    end)
    |> Map.new()
  end

  @doc "Net signed quantity from a position report's long and short quantities."
  @spec net_quantity(binary() | integer() | nil, binary() | integer() | nil) :: integer()
  def net_quantity(long_qty, short_qty) do
    case signed_int(long_qty) do
      0 -> -abs(signed_int(short_qty))
      long -> long
    end
  end

  @doc false
  def signed_int(nil), do: 0
  def signed_int(value) when is_integer(value), do: value

  def signed_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, _remainder} -> int
      :error -> 0
    end
  end

  @doc false
  def signed_size(position) do
    magnitude = position |> Map.get(:size, "0") |> signed_int() |> abs()

    case Map.get(position, :side) do
      side when side in [:sell, :short] -> -magnitude
      _long -> magnitude
    end
  end

  @doc "Parse a FIX numeric field into a float, defaulting to `0.0`."
  @spec parse_float(binary() | number() | nil) :: float()
  def parse_float(nil), do: 0.0

  def parse_float(value) when is_binary(value) do
    case Float.parse(value) do
      {float, _remainder} -> float
      :error -> 0.0
    end
  end

  def parse_float(value) when is_number(value), do: value

  @doc false
  def apply_standard_fill(positions, msg) do
    symbol = Map.get(msg, :symbol)
    exec_type = Map.get(msg, :exec_type)
    last_qty = signed_int(Map.get(msg, :last_qty) || Map.get(msg, :last_shares))

    cond do
      is_nil(symbol) -> positions
      exec_type not in ["1", "2", "F"] -> positions
      last_qty <= 0 -> positions
      true -> net_fill_into(positions, symbol, signed_fill(msg, last_qty), msg)
    end
  end

  defp signed_fill(msg, last_qty) do
    case Map.get(msg, :side) do
      "1" -> last_qty
      _sell -> -last_qty
    end
  end

  defp net_fill_into(positions, symbol, delta, msg) do
    current = Map.get(positions, symbol)
    current_net = if current, do: signed_size(current), else: 0
    new_net = current_net + delta

    if new_net == 0 do
      Map.delete(positions, symbol)
    else
      Map.put(positions, symbol, %{
        symbol: symbol,
        size: Integer.to_string(abs(new_net)),
        side: if(new_net > 0, do: :buy, else: :sell),
        avg_price: Map.get(msg, :avg_px) || Map.get(msg, :last_px),
        via: :fill,
        position_id: symbol,
        order_id: Map.get(msg, :order_id) || Map.get(msg, :cl_ord_id),
        last_update: DateTime.utc_now(),
        data: %{}
      })
    end
  end

  @doc false
  def apply_standard_position_report(positions, raw_msg) do
    fields = raw_msg |> Parser.split_fields() |> Map.new()
    symbol = Map.get(fields, "55")
    net = net_quantity(Map.get(fields, "704"), Map.get(fields, "705"))

    cond do
      is_nil(symbol) ->
        positions

      net == 0 ->
        Map.delete(positions, symbol)

      true ->
        Map.put(positions, symbol, %{
          symbol: symbol,
          size: Integer.to_string(abs(net)),
          side: if(net >= 0, do: :buy, else: :sell),
          via: :report,
          avg_price: Map.get(fields, "730"),
          unrealized_pl: Map.get(fields, "900"),
          position_id: symbol,
          order_id: nil,
          last_update: DateTime.utc_now(),
          data: %{}
        })
    end
  end

  @doc false
  def standard_account_summary(state) do
    case active_account(state) do
      nil ->
        nil

      account ->
        realized = Map.get(state, :realized_pnl, 0.0)

        %{
          account_id: account,
          balance: 0.0,
          equity: 0.0,
          margin_used: 0.0,
          margin_available: 0.0,
          currency: nil,
          unrealized_pnl: 0.0,
          realized_pnl: realized,
          total_pnl: realized
        }
    end
  end

  @doc """
  Realized P&L for `closed`, read from the prices the session saw.

  The close price is `msg`'s last fill price, else its average price. Answers
  `0.0` when either side of the comparison is missing, so a venue that states
  neither costs nothing rather than inventing a figure.
  """
  @spec standard_realized_pnl(map(), map()) :: float()
  def standard_realized_pnl(closed, msg) do
    entry = position_float(Map.get(closed, :avg_price))
    exit_price = position_float(Map.get(msg, :last_px) || Map.get(msg, :avg_px))
    quantity = position_float(Map.get(closed, :size))

    realized(entry, exit_price, quantity, Map.get(closed, :side))
  end

  defp realized(entry, exit_price, quantity, side)
       when is_float(entry) and is_float(exit_price) and is_float(quantity) do
    (exit_price - entry) * quantity * direction(side)
  end

  defp realized(_entry, _exit_price, _quantity, _side), do: 0.0

  defp direction(:sell), do: -1.0
  defp direction(_buy), do: 1.0

  defp position_float(value) when is_float(value), do: value
  defp position_float(value) when is_integer(value), do: value * 1.0

  defp position_float(value) when is_binary(value) do
    case Float.parse(value) do
      {parsed, _rest} -> parsed
      :error -> nil
    end
  end

  defp position_float(_value), do: nil

  @doc """
  The positions in `before` that `remaining` no longer holds.

  A position that only changed size is still held and is not returned.
  """
  @spec closed_out(map(), map()) :: [map()]
  def closed_out(before, remaining) do
    for {id, position} <- before, not Map.has_key?(remaining, id), do: position
  end

  @doc false
  def broadcast_diffs(old, new, order_summaries, old_summary, new_summary) do
    if new.positions != old.positions,
      do: broadcast(new, "position_raw:", {:position_update, new.positions})

    if new.orders != old.orders,
      do: broadcast(new, "orders:", {:orders_update, order_summaries})

    if account_choice(old) != account_choice(new),
      do: broadcast(new, "account:", {:account_update, accounts(new), active_account(new)})

    if new_summary != old_summary,
      do: broadcast(new, "account:", {:account_update, new_summary})

    :ok
  end

  defp account_choice(state), do: {accounts(state), active_account(state)}

  @doc """
  Publish `message` on `topic_prefix <> connection_id`.

  For adapter-owned updates the base does not detect; positions, orders, and the
  account summary are already broadcast on change. No-op without a PubSub module.
  """
  @spec broadcast(term(), binary(), term()) :: :ok
  def broadcast(state, topic_prefix, message) do
    FixAlchemy.PubSub.broadcast(
      state.pubsub_module,
      topic_prefix <> state.connection_id,
      message
    )
  end

  @doc false
  def build_state(module, opts) do
    {spec_name, _modules} = Parser.init(opts)
    connection_id = Keyword.fetch!(opts, :connection_id)
    session_name = Keyword.get(opts, :session_name, :trading)

    FixAlchemy.Session.subscribe_types(
      connection_id,
      session_name,
      self(),
      module.subscribed_types()
    )

    struct!(module,
      connection_id: connection_id,
      session_name: session_name,
      spec_name: spec_name,
      process_name: Keyword.get(opts, :process_name, ""),
      pubsub_module: Keyword.get(opts, :pubsub_module),
      default_account: Keyword.get(opts, :account)
    )
  end

  @doc false
  def positions_by_symbol(state, symbol) do
    state.positions
    |> Enum.filter(fn {_id, position} -> position.symbol == symbol end)
    |> Enum.map(fn {_id, position} -> position end)
  end

  @doc false
  def find_order(state, order_id) do
    Map.get(state.orders, order_id) ||
      Enum.find_value(state.orders, fn {_key, order} ->
        if Map.get(order, :order_id) == order_id, do: order
      end)
  end

  @doc false
  def on_execution_report(module, raw_msg, state) do
    msg = decode(raw_msg, state)
    order = Map.delete(msg, :raw)
    order_id = Map.get(msg, :cl_ord_id) || Map.get(msg, :order_id)

    orders = update_orders(state.orders, order_id, order, msg)
    positions = module.apply_execution_report(state.positions, msg, order, order_id, state)
    state = observe_account(state, Map.get(msg, :account))

    %{accrue_realized(module, state, positions, msg) | orders: orders}
  end

  @doc false
  def on_position_report(module, raw_msg, state) do
    state = observe_reported_account(state, raw_msg)
    positions = module.apply_position_report(state.positions, raw_msg, state)

    accrue_realized(module, state, positions, decode(raw_msg, state))
  end

  defp accrue_realized(module, state, positions, msg) do
    realized =
      state.positions
      |> closed_out(positions)
      |> Enum.reduce(0.0, fn closed, sum -> sum + module.realized_pnl(closed, msg, state) end)

    %{state | positions: positions, realized_pnl: state.realized_pnl + realized}
  end

  @doc false
  def on_cancel_reject(raw_msg, state) do
    msg = decode(raw_msg, state)

    Logger.warning(
      "OrderCancelReject: order=#{Map.get(msg, :orig_cl_ord_id) || Map.get(msg, :cl_ord_id)}, " <>
        "reason=#{Map.get(msg, :cxl_rej_reason)}, text='#{Map.get(msg, :text)}'",
      source: state.process_name
    )

    state
  end

  @doc false
  def on_positions_ack(raw_msg, state) do
    msg = decode(raw_msg, state)
    fields = raw_msg |> Parser.split_fields() |> Map.new()

    Logger.debug(
      "RequestForPositionsAck received: #{Map.get(fields, "727", "unstated")} positions, " <>
        "text='#{Map.get(msg, :text)}'",
      source: state.process_name
    )

    flatten_if_empty(fields, state)
  end

  defp flatten_if_empty(fields, state) do
    if answers_nothing_open?(fields) and state.positions != %{} do
      Logger.info(
        "Broker reports no open positions; dropping #{map_size(state.positions)} held locally",
        source: state.process_name
      )

      %{state | positions: %{}}
    else
      state
    end
  end

  defp answers_nothing_open?(fields) do
    Map.get(fields, "728", "0") == "0" and Map.get(fields, "727") == "0"
  end

  @doc false
  def on_business_reject(raw_msg, state) do
    msg = decode(raw_msg, state)

    Logger.error(
      "BusinessMessageReject [#{state.session_name}]: seq=#{Map.get(msg, :ref_seq_num)}, " <>
        "type=#{Map.get(msg, :ref_msg_type)}, " <>
        "reason=#{Map.get(msg, :business_reject_reason)}, text='#{Map.get(msg, :text)}'",
      source: state.process_name
    )

    state
  end

  @doc false
  def broadcast_change(module, old, new) do
    broadcast_diffs(
      old,
      new,
      module.summarize_orders(new.orders),
      module.build_account_summary(old),
      module.build_account_summary(new)
    )

    new
  end

  defmacro __using__(_opts) do
    quote do
      use GenServer
      @behaviour FixAlchemy.Portfolio

      alias FixAlchemy.Portfolio, as: Base

      defstruct [
        :connection_id,
        :session_name,
        :spec_name,
        :process_name,
        :pubsub_module,
        :default_account,
        :active_account,
        accounts: [],
        collaterals: %{},
        positions: %{},
        orders: %{},
        extra: %{},
        realized_pnl: 0.0
      ]

      @type t :: %__MODULE__{}

      @spec start_link(keyword()) :: GenServer.on_start()
      def start_link(opts) do
        connection_id = Keyword.fetch!(opts, :connection_id)
        session_name = Keyword.get(opts, :session_name, :trading)
        key = Base.registry_key(connection_id, session_name)

        GenServer.start_link(__MODULE__, opts, name: {:via, Registry, {FixAlchemy.Registry, key}})
      end

      @impl GenServer
      def init(opts), do: {:ok, Base.build_state(__MODULE__, opts)}

      @impl GenServer
      def handle_info({:fix, type, raw, meta}, state) do
        {:noreply,
         Base.broadcast_change(__MODULE__, state, handle_message(type, raw, meta, state))}
      end

      def handle_info(_info, state), do: {:noreply, state}

      @impl GenServer
      def handle_call(:get_account, _from, state),
        do: {:reply, Base.active_account(state), state}

      def handle_call(:list_accounts, _from, state), do: {:reply, Base.accounts(state), state}

      def handle_call({:set_active_account, account}, _from, state) do
        if account in Base.accounts(state) do
          chosen = Base.broadcast_change(__MODULE__, state, %{state | active_account: account})
          {:reply, :ok, chosen}
        else
          {:reply, {:error, :unknown_account}, state}
        end
      end

      def handle_call(:get_positions, _from, state), do: {:reply, state.positions, state}

      def handle_call({:get_positions_by_symbol, symbol}, _from, state),
        do: {:reply, Base.positions_by_symbol(state, symbol), state}

      def handle_call({:get_position, position_id}, _from, state),
        do: {:reply, Map.get(state.positions, position_id), state}

      def handle_call(:get_orders, _from, state), do: {:reply, state.orders, state}

      def handle_call({:get_order, order_id}, _from, state),
        do: {:reply, Base.find_order(state, order_id), state}

      def handle_call(:get_collateral, _from, state),
        do: {:reply, Base.collateral(state), state}

      def handle_call(:get_account_summary, _from, state),
        do: {:reply, build_account_summary(state), state}

      def handle_call(:get_extra, _from, state), do: {:reply, state.extra, state}

      def handle_call({:get_extra, key}, _from, state),
        do: {:reply, Map.get(state.extra, key), state}

      @impl FixAlchemy.Portfolio
      def subscribed_types, do: ["8", "9", "AP", "AO", "j"]

      @impl FixAlchemy.Portfolio
      def summarize_orders(orders), do: FixAlchemy.Orders.summarize_all(orders)

      @impl FixAlchemy.Portfolio
      def handle_message("8", raw_msg, _meta, state),
        do: Base.on_execution_report(__MODULE__, raw_msg, state)

      def handle_message("9", raw_msg, _meta, state), do: Base.on_cancel_reject(raw_msg, state)

      def handle_message("AP", raw_msg, _meta, state),
        do: Base.on_position_report(__MODULE__, raw_msg, state)

      def handle_message("AO", raw_msg, _meta, state), do: Base.on_positions_ack(raw_msg, state)

      def handle_message("j", raw_msg, _meta, state), do: Base.on_business_reject(raw_msg, state)

      def handle_message(_type, _raw, _meta, state), do: state

      @impl FixAlchemy.Portfolio
      def apply_execution_report(positions, msg, _order, _order_id, _state),
        do: Base.apply_standard_fill(positions, msg)

      @impl FixAlchemy.Portfolio
      def apply_position_report(positions, raw_msg, _state),
        do: Base.apply_standard_position_report(positions, raw_msg)

      @impl FixAlchemy.Portfolio
      def build_account_summary(state), do: Base.standard_account_summary(state)

      @impl FixAlchemy.Portfolio
      def realized_pnl(closed, msg, _state), do: Base.standard_realized_pnl(closed, msg)

      defoverridable FixAlchemy.Portfolio
    end
  end
end
