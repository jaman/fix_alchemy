defmodule FixAlchemy.Client do
  @moduledoc """
  GenServer-based FIX protocol session client.

  Owns the TCP socket for one FIX session: framing, logon, liveness
  (heartbeats, TestRequest probes, dead-connection detection), reconnects,
  and outbound message construction. Application messages are only partially
  processed here — the message type is extracted and the raw message is routed
  to the process responsible for it: market data to `FixAlchemy.MarketData`,
  trading state to `FixAlchemy.Portfolio`. Session-level messages (logon,
  logout, heartbeats, rejects) are handled in place.

  Start sessions through `FixAlchemy.SessionSupervisor`, which supervises this
  client alongside its handler processes.

  ## Examples

      {:ok, session} = FixAlchemy.SessionSupervisor.start_link(
        connection_id: "demo",
        host: "fix.example.com",
        port: 9043,
        username: "demo_user",
        sender_comp_id: "CLIENT1",
        target_sub_id: "DEMO"
      )

      FixAlchemy.Client.subscribe_market_data(client, ["EUR/USD", "GBP/USD"])
  """

  use GenServer
  require Logger

  alias FixAlchemy.MarketData
  alias FixAlchemy.Parser
  alias FixAlchemy.Portfolio
  alias FixAlchemy.Sequence
  alias FixAlchemy.SessionStatus

  @max_reconnect_attempts 5
  @max_reconnect_delay_ms 30_000
  @admin_msg_types ["0", "1", "2", "3", "4", "5", "A"]
  @rebuilt_header_tags ["8", "9", "35", "34", "49", "52", "56", "57", "10", "43", "122"]

  @enforce_keys [:host, :port, :username, :sender_comp_id, :target_comp_id]
  defstruct [
    :connection_id,
    :session_type,
    :host,
    :port,
    :username,
    :password,
    :sender_comp_id,
    :target_comp_id,
    :target_sub_id,
    :socket,
    :sequence,
    :store,
    :account,
    :buffer,
    :last_received,
    :last_sent,
    :test_request_pending,
    :liveness_timer,
    :spec_name,
    :spec_modules,
    :pubsub_module,
    :pubsub_topic,
    fix_version: "FIX.4.4",
    heartbeat_interval: 30,
    reset_seq_number: "Y",
    process_name: "",
    user_on_login: false,
    validate_checksum: false,
    tls: false,
    tls_opts: [],
    sequence_recovery: false,
    message_store: FixAlchemy.MessageStore.Memory,
    message_store_opts: [],
    react: &FixAlchemy.Session.Fxcm.react/3,
    logged_in: false,
    reconnect_attempts: 0,
    rejected_message_types: MapSet.new(),
    pending_subscriptions: []
  ]

  @type t :: %__MODULE__{}

  @doc """
  Start a FIX client session.

  ## Options

    * `:connection_id` - Unique connection identifier (required)
    * `:host` - Server hostname (required)
    * `:port` - Server port (required)
    * `:username` - FIX username (required)
    * `:sender_comp_id` - Sender component ID (required)
    * `:password` - FIX password (optional)
    * `:target_sub_id` - Target sub ID (optional)
    * `:target_comp_id` - Target component ID (required)
    * `:fix_version` - FIX version string (default: "FIX.4.4")
    * `:heartbeat_interval` - Heartbeat interval in seconds (default: 30)
    * `:reset_seq_number` - Reset sequence on login (default: "Y")
    * `:user_on_login` - Send username/password in logon message (default: false)
    * `:validate_checksum` - Drop inbound messages with bad checksums (default: false)
    * `:sequence_recovery` - Track inbound MsgSeqNum, request resends on gaps,
      answer inbound ResendRequests, and honour SequenceReset (default: false).
      Sessions that reset sequence numbers on every logon do not need this;
      enable it to recover messages missed across a disconnect.
    * `:message_store` - `FixAlchemy.MessageStore` implementation used to replay
      sent messages (default: `FixAlchemy.MessageStore.Memory`)
    * `:message_store_opts` - Options passed to the store's `new/1`
    * `:tls` - Connect over TLS (default: false)
    * `:tls_opts` - Extra `:ssl.tls_client_option()` entries merged over the
      defaults (verify_peer against the OS trust store, SNI from `:host`)
    * `:process_name` - Name used as Logger source metadata (default: "")
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    connection_id = Keyword.fetch!(opts, :connection_id)
    session_type = Keyword.get(opts, :session_type, :trading)
    name = {:via, Registry, {FixAlchemy.Registry, {connection_id, session_type}}}
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Stop a FIX session, including its handler processes.

  Sends a Logout (35=5) before closing when the session is logged in.
  """
  @spec stop(GenServer.server() | binary()) :: :ok
  def stop(connection_id) when is_binary(connection_id) do
    FixAlchemy.SessionSupervisor.stop(connection_id, :trading)
  end

  def stop(pid) when is_pid(pid) do
    {connection_id, session_type} = session_key(pid)
    FixAlchemy.SessionSupervisor.stop(connection_id, session_type)
  end

  @doc """
  Subscribe to market data for one or more instruments.
  """
  @spec subscribe_market_data(
          GenServer.server(),
          binary() | [binary()],
          atom(),
          String.t()
        ) :: :ok
  def subscribe_market_data(pid, instrument, pubsub_module, pubsub_topic)
      when is_binary(instrument) do
    subscribe_market_data(pid, [instrument], pubsub_module, pubsub_topic)
  end

  def subscribe_market_data(pid, instruments, pubsub_module, pubsub_topic)
      when is_list(instruments) do
    GenServer.cast(pid, {:subscribe_market_data, instruments, pubsub_module, pubsub_topic})
  end

  @doc """
  Unsubscribe from market data for one or more instruments.
  """
  @spec unsubscribe_market_data(GenServer.server(), binary() | [binary()]) :: :ok
  def unsubscribe_market_data(pid, instrument) when is_binary(instrument) do
    unsubscribe_market_data(pid, [instrument])
  end

  def unsubscribe_market_data(pid, instruments) when is_list(instruments) do
    GenServer.cast(pid, {:unsubscribe_market_data, instruments})
  end

  @doc """
  Send a custom FIX message.
  """
  @spec send_custom_message(GenServer.server(), {binary(), list()}) :: :ok
  def send_custom_message(conn, {type, fields}) do
    GenServer.cast(conn, {:send_message, type, fields})
  end

  @doc """
  Get the account ID for this connection.
  """
  @spec get_account(GenServer.server()) :: binary() | nil
  def get_account(conn) do
    GenServer.call(conn, :get_account)
  end

  @doc """
  Get the current collateral report data.
  """
  @spec get_collateral(GenServer.server()) :: map() | nil
  def get_collateral(conn) do
    {connection_id, session_type} = session_key(conn)
    Portfolio.get_collateral(connection_id, session_type)
  end

  @doc """
  Request a new collateral report from the server.
  """
  @spec request_collateral(GenServer.server()) :: :ok | {:error, :unsupported}
  def request_collateral(conn) do
    GenServer.call(conn, :request_collateral)
  end

  @doc """
  Request the list of available instruments from the server.
  """
  @spec request_instruments(GenServer.server()) :: :ok
  def request_instruments(conn) do
    send_custom_message(conn, {"x", [{320, 2}, {559, "4"}]})
  end

  @doc """
  Trading capabilities derived from this session's FIX specification.
  """
  @spec get_capabilities(GenServer.server()) :: FixAlchemy.Capabilities.t()
  def get_capabilities(conn) do
    GenServer.call(conn, :get_capabilities)
  end

  @doc """
  List all instruments currently known to this session.
  """
  @spec list_instruments(GenServer.server()) :: [binary()]
  def list_instruments(conn) do
    {connection_id, session_type} = session_key(conn)
    MarketData.list_instruments(connection_id, session_type)
  end

  @doc """
  Get market data for a specific instrument.
  """
  @spec get_instrument(GenServer.server(), binary()) :: map() | nil
  def get_instrument(conn, instrument) do
    {connection_id, session_type} = session_key(conn)
    MarketData.get_instrument(connection_id, session_type, instrument)
  end

  @doc """
  Send a market order.

  ## Options
    * `:order_id` - Custom order ID (default: auto-generated)
    * `:account` - Account ID (default: from connection)
    * `:position_effect` - "O" (open), "C" (close) (optional)
    * `:order_type` - "1" (market), "2" (limit), "3" (stop), "4" (stop limit) (default: "1")
    * `:time_in_force` - "0" (Day), "1" (GTC), "3" (IOC), "4" (FOK) (default: "1")
    * `:price` - Limit price, required for limit and stop-limit orders (tag 44)
    * `:stop_price` - Stop trigger price, required for stop and stop-limit orders (tag 99)

  ## Examples

      FixAlchemy.Client.order(conn, "EUR/USD", 1000, :buy)
      FixAlchemy.Client.order(conn, "EUR/USD", 1000, :buy, order_type: "2", price: 1.1350)
      FixAlchemy.Client.order(conn, "EUR/USD", 1000, :sell, order_type: "3", stop_price: 1.1300)
      FixAlchemy.Client.order(conn, "GBP/USD", 5000, :sell, position_effect: "C")
  """
  @spec order(GenServer.server(), binary(), integer(), atom() | binary(), keyword()) :: :ok
  def order(conn, symbol, size, side, opts \\ []) do
    order_id = opts[:order_id] || "#{symbol}_#{DateTime.utc_now() |> DateTime.to_unix()}"
    account = opts[:account] || get_account(conn)
    side = normalize_side(side)

    fields =
      [
        {1, account},
        {38, "#{size}"},
        {11, order_id},
        {40, opts[:order_type] || "1"},
        {54, side},
        {55, symbol},
        {59, opts[:time_in_force] || "1"},
        {60, timestamp()}
      ]
      |> append_field(44, opts[:price])
      |> append_field(99, opts[:stop_price])
      |> append_field(77, opts[:position_effect])
      |> append_field(9041, opts[:fxcm_pos_id])

    Logger.info("NewOrderSingle out: #{inspect(fields)}")
    send_custom_message(conn, {"D", fields})
  end

  @doc """
  Close a position by ID (for hedging accounts).

  Automatically determines the close direction based on the position.

  ## Examples

      FixAlchemy.Client.close_position_by_id(conn, "74615492", 1000)
  """
  @spec close_position_by_id(GenServer.server(), binary(), integer() | nil, keyword()) ::
          :ok | {:error, term()}
  @max_order_qty 100_000_000

  def close_position_by_id(conn, position_id, size, opts \\ []) do
    with {:ok, position} <- fetch_position(conn, position_id),
         {:ok, symbol} <- fetch_position_symbol(position, position_id) do
      close_by_provenance(conn, position, position_id, symbol, size, opts)
    end
  end

  defp close_by_provenance(conn, %{via: :report} = position, _position_id, symbol, _size, _opts) do
    size_out(conn, symbol, signed_size(position))
  end

  defp close_by_provenance(conn, position, position_id, symbol, size, opts) do
    with {:ok, signed_qty} <- resolve_signed_qty(size, position, position_id),
         {close_side, close_size} = close_order_for(signed_qty, position),
         :ok <- guard_order_qty(position_id, symbol, close_size) do
      Logger.info("Closing position #{position_id}: #{symbol} #{close_side} #{close_size}")

      opts =
        opts
        |> Keyword.put(:position_effect, "C")
        |> Keyword.put(:fxcm_pos_id, position_id)

      order(conn, symbol, close_size, close_side, opts)
    end
  end

  defp size_out(_conn, symbol, 0) do
    Logger.info("Nothing to size out for #{symbol}")
    :ok
  end

  defp size_out(conn, symbol, signed) do
    close_side = if signed > 0, do: :sell, else: :buy
    qty = abs(signed)

    case guard_order_qty(symbol, symbol, qty) do
      :ok ->
        Logger.info("Sizing out #{symbol}: #{close_side} #{qty}")
        order(conn, symbol, qty, close_side, order_type: "1")

      error ->
        error
    end
  end

  defp guard_order_qty(position_id, symbol, qty) when qty > @max_order_qty do
    Logger.error(
      "Refusing to close #{position_id} (#{symbol}): quantity #{qty} exceeds sane max " <>
        "#{@max_order_qty} — likely a notional/units mix-up, not sending."
    )

    {:error, :quantity_too_large}
  end

  defp guard_order_qty(_position_id, _symbol, _qty), do: :ok

  @doc """
  Close every position for a symbol, each one on its own terms.

  Each position closes independently — FXCM legs by `9041`, netting-broker
  positions by offsetting their own quantity — so a valid-lot leg still closes
  even when another leg is an un-closeable odd-lot remnant.
  """
  @spec close_all_for_symbol(GenServer.server(), binary(), keyword()) :: :ok
  def close_all_for_symbol(conn, symbol, opts \\ []) do
    conn
    |> get_positions_by_symbol(symbol)
    |> Enum.each(fn position ->
      close_position_by_id(conn, position.position_id, size_to_int(position.size), opts)
    end)

    :ok
  end

  @doc """
  Close all positions for a symbol by sending orders in opposite directions.

  For hedging accounts with multiple positions, closes each position separately.

  ## Examples

      FixAlchemy.Client.close_position(conn, "EUR/USD", 1000)
  """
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
  Request position report from the server.

  ## Options
    * `:interval` - If provided, requests positions every N milliseconds
  """
  @spec request_positions(GenServer.server(), keyword()) :: :ok
  def request_positions(conn, opts \\ []) do
    if interval = opts[:interval] do
      GenServer.cast(conn, {:request_positions, interval})
    else
      GenServer.cast(conn, :request_positions)
    end
  end

  @doc """
  Get all cached positions.

  Returns a map of position_id => position data.
  For hedging accounts (like FXCM), multiple positions can exist for the same symbol.
  """
  @spec get_positions(GenServer.server()) :: map()
  def get_positions(conn) do
    {connection_id, session_type} = session_key(conn)
    Portfolio.get_positions(connection_id, session_type)
  end

  @doc """
  Get positions for a specific symbol.

  Returns a list of positions for the given symbol (useful for hedging accounts).
  """
  @spec get_positions_by_symbol(GenServer.server(), binary()) :: [map()]
  def get_positions_by_symbol(conn, symbol) do
    {connection_id, session_type} = session_key(conn)
    Portfolio.get_positions_by_symbol(connection_id, session_type, symbol)
  end

  @doc """
  Get a specific position by ID.
  """
  @spec get_position(GenServer.server(), binary()) :: map() | nil
  def get_position(conn, position_id) do
    {connection_id, session_type} = session_key(conn)
    Portfolio.get_position(connection_id, session_type, position_id)
  end

  @doc """
  Request open orders from the server.
  """
  @spec request_orders(GenServer.server()) :: :ok
  def request_orders(conn) do
    GenServer.cast(conn, :request_orders)
  end

  @doc """
  Get cached open orders.
  """
  @spec get_orders(GenServer.server()) :: map()
  def get_orders(conn) do
    {connection_id, session_type} = session_key(conn)
    Portfolio.get_orders(connection_id, session_type)
  end

  @doc """
  Get a specific order by ID.

  Returns the cached order data or nil if not found.
  """
  @spec get_order(GenServer.server(), binary()) :: map() | nil
  def get_order(conn, order_id) do
    {connection_id, session_type} = session_key(conn)
    Portfolio.get_order(connection_id, session_type, order_id)
  end

  @doc """
  Send a contingency order group (35=E NewOrderList).

  `contingency` is `:oco`, `:oto`, `:els`, or a raw integer for venue-specific
  ContingencyType values. Orders are maps with `:symbol`, `:quantity`,
  `:side`, and optionally `:type` (default `:market`), `:price`,
  `:stop_price`, `:tif` (default `:gtc`), `:position_effect`, and `:pos_id`.
  All members share one ClOrdLinkID.
  """
  @spec order_list(GenServer.server(), atom() | integer(), [map()]) :: :ok
  def order_list(conn, contingency, orders) when is_list(orders) and orders != [] do
    account = get_account(conn)
    list_id = "list_#{System.unique_integer([:positive])}"

    fields =
      [
        {66, list_id},
        {1385, contingency_code(contingency)},
        {68, length(orders)},
        {73, length(orders)}
      ] ++ list_member_fields(orders, list_id, account)

    send_custom_message(conn, {"E", fields})
  end

  @doc """
  Place an entry order with attached stop loss and/or take profit.

  The entry executes at market unless `:entry_type`/`:price`/`:entry_stop`
  say otherwise; protective orders are placed on the opposite side and
  linked in one contingency group (`:els` by default, override with
  `:contingency`).

  ## Options

    * `:stop_loss` - Stop trigger price for the protective stop
    * `:take_profit` - Limit price for the profit target
    * `:entry_type` - `:market` (default), `:limit`, `:stop`, `:stop_limit`
    * `:price` - Entry limit price (limit / stop-limit entries)
    * `:entry_stop` - Entry stop trigger (stop / stop-limit entries)
    * `:tif` - Time in force for all members (default `:gtc`)
    * `:account` - Account override

  ## Examples

      FixAlchemy.Client.bracket_order(conn, "EUR/USD", 1000, :buy,
        stop_loss: 1.1300,
        take_profit: 1.1500
      )
  """
  @spec bracket_order(GenServer.server(), binary(), integer(), atom(), keyword()) ::
          :ok | {:error, :no_protection_given}
  def bracket_order(conn, symbol, quantity, side, opts) do
    protection =
      protective_orders(
        symbol,
        quantity,
        side,
        opts[:stop_loss],
        opts[:take_profit],
        opts[:tif] || :gtc,
        nil
      )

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

  Places closing orders on the opposite side referencing the position
  (FXCMPosID 9041). Both given → an OCO pair; one given → a single order.

  ## Options

    * `:stop_loss` - Stop trigger price
    * `:take_profit` - Limit price
    * `:tif` - Time in force (default `:gtc`)
  """
  @spec attach_protection(GenServer.server(), map(), keyword()) ::
          :ok | {:error, :no_protection_given}
  def attach_protection(conn, position, opts) do
    orders =
      protective_orders(
        position.symbol,
        position.quantity,
        position.side,
        opts[:stop_loss],
        opts[:take_profit],
        opts[:tif] || :gtc,
        position[:pos_id]
      )

    case orders do
      [] -> {:error, :no_protection_given}
      [single] -> place_protective_single(conn, single)
      pair -> order_list(conn, :oco, pair)
    end
  end

  @doc """
  Cancel a working order (35=F).

  ## Examples

      FixAlchemy.Client.cancel_order(conn, "EUR/USD_1735480000")
  """
  @spec cancel_order(GenServer.server(), binary()) :: :ok | {:error, :order_not_found}
  def cancel_order(conn, order_id) do
    with_tracked_order(conn, order_id, fn order ->
      send_custom_message(
        conn,
        {"F",
         [
           {41, order[:cl_ord_id] || order[:order_id]},
           {11, "cxl_#{System.unique_integer([:positive])}"},
           {1, order[:account]},
           {55, order[:symbol]},
           {54, order[:side]},
           {38, order[:order_qty]},
           {60, timestamp()}
         ]}
      )
    end)
  end

  @doc """
  Amend a working order's price, stop price, or quantity (35=G).

  ## Options

    * `:price` - New limit price (tag 44)
    * `:stop_price` - New stop trigger price (tag 99)
    * `:quantity` - New order quantity (tag 38, defaults to the current quantity)

  ## Examples

      FixAlchemy.Client.modify_order(conn, "EUR/USD_1735480000", price: "1.0850")
      FixAlchemy.Client.modify_order(conn, "EUR/USD_1735480000", stop_price: "1.0800", quantity: 2000)
  """
  @spec modify_order(GenServer.server(), binary(), keyword()) ::
          :ok | {:error, :order_not_found}
  def modify_order(conn, order_id, opts \\ []) do
    with_tracked_order(conn, order_id, fn order ->
      fields =
        [
          {41, order[:cl_ord_id] || order[:order_id]},
          {11, "rpl_#{System.unique_integer([:positive])}"},
          {1, order[:account]},
          {55, order[:symbol]},
          {54, order[:side]},
          {40, order[:ord_type]},
          {38, opts[:quantity] || opts[:size] || order[:order_qty]},
          {59, order[:time_in_force] || "1"},
          {60, timestamp()}
        ]
        |> append_field(44, opts[:price] || order[:price])
        |> append_field(99, opts[:stop_price] || order[:stop_px])

      send_custom_message(conn, {"G", fields})
    end)
  end

  @doc """
  Place a limit order.

  ## Examples

      FixAlchemy.Client.limit_order(conn, "EUR/USD", 1000, :buy, "1.0850")
      FixAlchemy.Client.limit_order(conn, "GBP/USD", 5000, :sell, "1.2650", time_in_force: "3")
  """
  @spec limit_order(
          GenServer.server(),
          binary(),
          integer(),
          atom() | binary(),
          binary(),
          keyword()
        ) :: :ok
  def limit_order(conn, symbol, size, side, price, opts \\ []) do
    fields = [
      {1, opts[:account] || get_account(conn)},
      {38, "#{size}"},
      {11, opts[:order_id] || "#{symbol}_#{DateTime.utc_now() |> DateTime.to_unix()}"},
      {40, "2"},
      {44, "#{price}"},
      {54, normalize_side(side)},
      {55, symbol},
      {59, opts[:time_in_force] || "1"},
      {60, timestamp()}
    ]

    fields =
      if opts[:position_effect] do
        fields ++ [{77, opts[:position_effect]}]
      else
        fields
      end

    send_custom_message(conn, {"D", fields})
  end

  @doc """
  Place a stop order.

  ## Examples

      FixAlchemy.Client.stop_order(conn, "EUR/USD", 1000, :buy, "1.0900")
      FixAlchemy.Client.stop_order(conn, "GBP/USD", 5000, :sell, "1.2600")
  """
  @spec stop_order(
          GenServer.server(),
          binary(),
          integer(),
          atom() | binary(),
          binary(),
          keyword()
        ) :: :ok
  def stop_order(conn, symbol, size, side, stop_price, opts \\ []) do
    fields = [
      {1, opts[:account] || get_account(conn)},
      {38, "#{size}"},
      {11, opts[:order_id] || "#{symbol}_#{DateTime.utc_now() |> DateTime.to_unix()}"},
      {40, "3"},
      {54, normalize_side(side)},
      {55, symbol},
      {59, opts[:time_in_force] || "1"},
      {60, timestamp()},
      {99, "#{stop_price}"}
    ]

    fields =
      if opts[:position_effect] do
        fields ++ [{77, opts[:position_effect]}]
      else
        fields
      end

    send_custom_message(conn, {"D", fields})
  end

  @doc """
  Get account summary in platform standard format.

  Returns key account metrics from the collateral report.
  """
  @spec get_account_summary(GenServer.server()) :: map() | nil
  def get_account_summary(conn) do
    {connection_id, session_type} = session_key(conn)
    Portfolio.get_account_summary(connection_id, session_type)
  end

  @doc """
  Fetch historical candles over this FIX session.

  Sends an FXCM historical MarketDataRequest snapshot and collects one candle
  per snapshot response. See `FixAlchemy.MarketData.request_historical_candles/4`
  for options.

  ## Examples

      FixAlchemy.Client.request_historical_candles(conn, "EUR/USD",
        interval: 1,
        from: ~U[2026-07-22 10:00:00Z],
        to: ~U[2026-07-22 12:00:00Z]
      )
  """
  @spec request_historical_candles(GenServer.server(), binary(), keyword()) ::
          {:ok, [map()]} | {:error, term()}
  def request_historical_candles(conn, symbol, opts \\ []) do
    {connection_id, session_type} = session_key(conn)
    MarketData.request_historical_candles(connection_id, session_type, symbol, opts)
  end

  @impl true
  def init(opts) do
    {spec_name, spec_modules} = Parser.init(opts)

    state =
      __MODULE__
      |> struct!(Keyword.take(opts, session_option_keys()))
      |> Map.merge(%{
        session_type: Keyword.get(opts, :session_type, :trading),
        host: opts |> Keyword.fetch!(:host) |> to_charlist(),
        buffer: <<>>,
        sequence: Sequence.new(),
        spec_name: spec_name,
        spec_modules: spec_modules
      })

    state = %{state | store: state.message_store.new(state.message_store_opts)}

    {:ok, state, {:continue, :connect}}
  end

  @impl true
  def handle_continue(:connect, state) do
    attempt_connect(state)
  end

  @impl true
  def terminate(reason, state) do
    if state.socket do
      if state.logged_in do
        send_message(state, "5", [])
      end

      transport_close(state)
    end

    SessionStatus.mark_down(state.connection_id, state.session_type, reason)
    :ok
  end

  @impl true
  def handle_info(:connect, state) do
    attempt_connect(state)
  end

  @impl true
  def handle_info(:login, %{user_on_login: false} = state) do
    Logger.info("Logging in", source: state.process_name)

    state =
      send_message(state, "A", [
        {98, 0},
        {108, state.heartbeat_interval},
        {141, state.reset_seq_number}
      ])

    {:noreply, state}
  end

  @impl true
  def handle_info(:login, %{user_on_login: true} = state) do
    Logger.info("Logging in with credentials", source: state.process_name)

    state =
      send_message(state, "A", [
        {98, 0},
        {108, state.heartbeat_interval},
        {141, state.reset_seq_number},
        {553, state.username},
        {554, state.password}
      ])

    {:noreply, state}
  end

  @impl true
  def handle_info({:tcp, _socket, msg}, state), do: handle_socket_data(msg, state)

  @impl true
  def handle_info({:ssl, _socket, msg}, state), do: handle_socket_data(msg, state)

  @impl true
  def handle_info({:tcp_closed, _socket}, state), do: handle_socket_closed(state)

  @impl true
  def handle_info({:ssl_closed, _socket}, state), do: handle_socket_closed(state)

  @impl true
  def handle_info({:tcp_error, _socket, reason}, state), do: handle_socket_error(reason, state)

  @impl true
  def handle_info({:ssl_error, _socket, reason}, state), do: handle_socket_error(reason, state)

  @impl true
  def handle_info(:liveness_tick, state) do
    case check_liveness(state) do
      {:noreply, state} -> {:noreply, schedule_liveness(state)}
      other -> other
    end
  end

  @impl true
  def handle_info({:sequence_failure, reason}, state) do
    Logger.error("Disconnecting after sequence failure: #{inspect(reason)}",
      source: state.process_name
    )

    begin_reconnect(state, reason)
  end

  @impl true
  def handle_info(:refresh_positions, state) do
    GenServer.cast(self(), :request_positions)
    {:noreply, state}
  end

  @impl true
  def handle_info(_info, state) do
    {:noreply, state}
  end

  @impl true
  def handle_cast({:subscribe_market_data, instruments, pubsub_module, pubsub_topic}, state) do
    MarketData.set_pubsub(state.connection_id, state.session_type, pubsub_module)
    state = %{state | pubsub_module: pubsub_module, pubsub_topic: pubsub_topic}

    if state.logged_in do
      {:noreply, send_market_data_request(state, instruments)}
    else
      Logger.warning(
        "Cannot subscribe to market data - not logged in yet, adding to pending list",
        source: state.process_name
      )

      pending = state.pending_subscriptions ++ instruments
      {:noreply, %{state | pending_subscriptions: pending}}
    end
  end

  @impl true
  def handle_cast({:unsubscribe_market_data, instruments}, state) do
    state =
      Enum.reduce(instruments, state, fn instrument, state ->
        send_message(state, "V", [
          {262, "md_#{instrument}"},
          {263, "2"},
          {264, "1"},
          {265, "1"},
          {267, "2"},
          {269, "0"},
          {269, "1"},
          {146, "1"},
          {55, instrument}
        ])
      end)

    {:noreply, state}
  end

  @impl true
  def handle_cast({:send_message, type, fields}, state) do
    {:noreply, send_message(state, type, fields)}
  end

  @impl true
  def handle_cast(:request_positions, state) do
    {:noreply, send_position_request(state)}
  end

  @impl true
  def handle_cast({:request_positions, interval}, state) do
    send(self(), :refresh_positions)
    Process.send_after(self(), :refresh_positions, interval)
    {:noreply, state}
  end

  @impl true
  def handle_cast(:request_orders, state) do
    {:noreply, send_order_request(state)}
  end

  @impl true
  def handle_call(:get_account, _from, state) do
    {:reply, state.account, state}
  end

  @impl true
  def handle_call(:get_capabilities, _from, state) do
    [fields_module, _groups_module, messages_module] = state.spec_modules
    {:reply, FixAlchemy.Capabilities.from_spec(fields_module, messages_module), state}
  end

  @impl true
  def handle_call(:session_key, _from, state) do
    {:reply, {state.connection_id, state.session_type}, state}
  end

  @impl true
  def handle_call(:request_collateral, _from, state) do
    if MapSet.member?(state.rejected_message_types, "BB") do
      {:reply, {:error, :unsupported}, state}
    else
      {:reply, :ok, send_message(state, "BB", [{263, "1"}, {909, "3"}])}
    end
  end

  defp handle_socket_data(msg, state) do
    {buffer, messages} = Parser.parse(state.buffer <> msg)
    messages = drop_invalid_checksums(messages, state)

    state = Enum.reduce(messages, state, &dispatch_inbound/2)

    state = %{
      state
      | buffer: buffer,
        last_received: System.system_time(:millisecond),
        test_request_pending: nil
    }

    activate_once(state)
    {:noreply, state}
  end

  defp dispatch_inbound(raw_msg, %{sequence_recovery: false} = state) do
    raw_msg
    |> Parser.extract_msg_type()
    |> handle_typed_message(raw_msg, state)
  end

  defp dispatch_inbound(raw_msg, state) do
    msg_type = Parser.extract_msg_type(raw_msg)
    fields = Parser.split_fields(raw_msg)

    if msg_type == "4" do
      apply_inbound_sequence_reset(state, fields, raw_msg)
    else
      check_inbound_sequence(state, msg_type, fields, raw_msg)
    end
  end

  defp apply_inbound_sequence_reset(state, fields, raw_msg) do
    case int_field(fields, "36") do
      nil ->
        handle_typed_message("4", raw_msg, state)

      new_seq ->
        Logger.info("SequenceReset received, expecting inbound #{new_seq}",
          source: state.process_name
        )

        %{state | sequence: Sequence.reset_inbound_to(state.sequence, new_seq)}
        |> release_queued_messages()
    end
  end

  defp check_inbound_sequence(state, msg_type, fields, raw_msg) do
    seq = int_field(fields, "34")
    poss_dup? = field_value(fields, "43") == "Y"

    case Sequence.receive_inbound(state.sequence, seq, raw_msg, poss_dup?) do
      {:process, sequence} ->
        %{state | sequence: sequence}
        |> then(&handle_typed_message(msg_type, raw_msg, &1))
        |> release_queued_messages()

      {:queued, sequence} ->
        %{state | sequence: sequence}

      {:ignore, sequence} ->
        Logger.debug("Ignoring duplicate message with seq #{seq}", source: state.process_name)
        %{state | sequence: sequence}

      {:gap, begin_seq, end_seq, sequence} ->
        Logger.warning(
          "Inbound sequence gap: expected #{begin_seq}, received #{seq}. Requesting resend.",
          source: state.process_name
        )

        %{state | sequence: sequence}
        |> send_message("2", [{7, begin_seq}, {16, end_seq}])

      {:too_low, expected, sequence} ->
        text = "MsgSeqNum too low, expecting #{expected} but received #{seq}"
        Logger.error(text, source: state.process_name)

        %{state | sequence: sequence}
        |> send_message("5", [{58, text}])
        |> then(&begin_disconnect(&1, :sequence_too_low))
    end
  end

  defp release_queued_messages(state) do
    {released, sequence} = Sequence.release(state.sequence)

    Enum.reduce(released, %{state | sequence: sequence}, fn raw_msg, state ->
      handle_typed_message(Parser.extract_msg_type(raw_msg), raw_msg, state)
    end)
  end

  defp begin_disconnect(state, reason) do
    send(self(), {:sequence_failure, reason})
    state
  end

  defp handle_socket_closed(state) do
    Logger.error("Connection closed", source: state.process_name)
    begin_reconnect(%{state | socket: nil}, :tcp_closed)
  end

  defp handle_socket_error(reason, state) do
    Logger.error("Transport error: #{inspect(reason)}", source: state.process_name)
    begin_reconnect(%{state | socket: nil}, {:tcp_error, reason})
  end

  defp attempt_connect(state) do
    case transport_connect(state) do
      {:ok, socket} ->
        Logger.info("TCP connected to #{state.host}:#{state.port} [#{state.session_type}]",
          source: state.process_name
        )

        SessionStatus.put(state.connection_id, state.session_type, :connected)
        now = System.system_time(:millisecond)
        send(self(), :login)

        state = %{
          state
          | socket: socket,
            sequence: reset_sequence_on_connect(state),
            store: reset_store_on_connect(state),
            buffer: <<>>,
            logged_in: false,
            test_request_pending: nil,
            last_received: now,
            last_sent: now
        }

        {:noreply, schedule_liveness(state)}

      {:error, reason} ->
        Logger.error("Failed to connect: #{inspect(reason)}", source: state.process_name)
        begin_reconnect(state, connect_failure_reason(state, reason))
    end
  end

  defp reset_sequence_on_connect(%{reset_seq_number: "Y"}), do: Sequence.new()
  defp reset_sequence_on_connect(%{sequence: sequence}), do: sequence

  defp reset_store_on_connect(%{reset_seq_number: "Y"} = state) do
    state.message_store.reset(state.store)
  end

  defp reset_store_on_connect(%{store: store}), do: store

  defp connect_failure_reason(state, reason) do
    "TCP connect to #{state.host}:#{state.port} failed: #{inspect(reason)}"
  end

  defp begin_reconnect(state, reason) do
    if state.socket, do: transport_close(state)
    SessionStatus.mark_down(state.connection_id, state.session_type, reason)

    state = %{
      cancel_liveness(state)
      | socket: nil,
        logged_in: false,
        buffer: <<>>,
        test_request_pending: nil
    }

    attempts = state.reconnect_attempts + 1

    if attempts > @max_reconnect_attempts do
      {:stop, {:reconnect_failed, reason}, state}
    else
      delay = reconnect_delay(attempts)

      Logger.info("Reconnecting in #{delay}ms (attempt #{attempts}/#{@max_reconnect_attempts})",
        source: state.process_name
      )

      SessionStatus.put(state.connection_id, state.session_type, :connecting)
      Process.send_after(self(), :connect, delay)
      {:noreply, %{state | reconnect_attempts: attempts}}
    end
  end

  defp reconnect_delay(attempts) do
    min(1_000 * Integer.pow(2, attempts - 1), @max_reconnect_delay_ms)
  end

  defp check_liveness(%{socket: nil} = state), do: {:noreply, state}

  defp check_liveness(state) do
    now = System.system_time(:millisecond)
    interval_ms = state.heartbeat_interval * 1_000

    state =
      if now - state.last_sent >= interval_ms do
        send_message(state, "0", [])
      else
        state
      end

    cond do
      state.test_request_pending && now - state.test_request_pending >= interval_ms ->
        Logger.error("No response to TestRequest, connection considered dead",
          source: state.process_name
        )

        begin_reconnect(state, :heartbeat_timeout)

      is_nil(state.test_request_pending) && now - state.last_received >= interval_ms ->
        state = send_message(state, "1", [{112, "ping_#{now}"}])
        {:noreply, %{state | test_request_pending: now}}

      true ->
        {:noreply, state}
    end
  end

  defp schedule_liveness(%{socket: nil} = state), do: state

  defp schedule_liveness(state) do
    state = cancel_liveness(state)
    delay = max(next_liveness_deadline(state) - System.system_time(:millisecond), 0)
    %{state | liveness_timer: Process.send_after(self(), :liveness_tick, delay)}
  end

  defp next_liveness_deadline(state) do
    interval_ms = state.heartbeat_interval * 1_000
    send_deadline = state.last_sent + interval_ms

    receive_deadline =
      case state.test_request_pending do
        nil -> state.last_received + interval_ms
        pending_since -> pending_since + interval_ms
      end

    min(send_deadline, receive_deadline)
  end

  defp cancel_liveness(%{liveness_timer: nil} = state), do: state

  defp cancel_liveness(state) do
    Process.cancel_timer(state.liveness_timer)
    %{state | liveness_timer: nil}
  end

  defp drop_invalid_checksums(messages, %{validate_checksum: false}), do: messages

  defp drop_invalid_checksums(messages, state) do
    Enum.filter(messages, fn message ->
      if Parser.checksum_valid?(message) do
        true
      else
        Logger.error("Dropping message with invalid checksum: #{inspect(message)}",
          source: state.process_name
        )

        false
      end
    end)
  end

  defp handle_typed_message("A", raw_msg, state) do
    Logger.info("Logon accepted", source: state.process_name)
    run_reaction(:logon, raw_msg, %{state | reconnect_attempts: 0})
  end

  defp handle_typed_message("0", _raw_msg, state), do: state

  defp handle_typed_message("1", raw_msg, state) do
    fields =
      case List.keyfind(Parser.split_fields(raw_msg), "112", 0) do
        {"112", test_req_id} -> [{112, test_req_id}]
        nil -> []
      end

    send_message(state, "0", fields)
  end

  defp handle_typed_message("5", raw_msg, state) do
    msg = decode(raw_msg, state)
    text = Map.get(msg, :text)

    reason =
      if state.logged_in do
        "Server logged out#{if text, do: ": #{text}"}"
      else
        "Logon rejected#{if text, do: ": #{text}"}"
      end

    Logger.error("Logout received: #{reason}", source: state.process_name)
    SessionStatus.mark_down(state.connection_id, state.session_type, reason)
    %{state | logged_in: false}
  end

  defp handle_typed_message("3", raw_msg, state) do
    msg = decode(raw_msg, state)
    ref_msg_type = Map.get(msg, :ref_msg_type)
    session_reject_reason = Map.get(msg, :session_reject_reason)

    Logger.error(
      "Message rejected by server: type=#{ref_msg_type}, seq=#{Map.get(msg, :ref_seq_num)}, " <>
        "reason=#{Map.get(msg, :text)} (code: #{session_reject_reason})",
      source: state.process_name
    )

    if session_reject_reason == "11" and ref_msg_type do
      Logger.warning("Message type #{ref_msg_type} not supported by server, will not retry",
        source: state.process_name
      )

      %{state | rejected_message_types: MapSet.put(state.rejected_message_types, ref_msg_type)}
    else
      state
    end
  end

  defp handle_typed_message("2", raw_msg, %{sequence_recovery: true} = state) do
    fields = Parser.split_fields(raw_msg)
    begin_seq = int_field(fields, "7") || 1
    last_sent = Sequence.peek_outbound(state.sequence) - 1

    end_seq =
      case int_field(fields, "16") do
        nil -> last_sent
        0 -> last_sent
        requested -> min(requested, last_sent)
      end

    Logger.info("ResendRequest received for #{begin_seq}-#{end_seq}", source: state.process_name)
    replay_range(state, begin_seq, end_seq)
  end

  defp handle_typed_message(msg_type, raw_msg, state) do
    run_reaction(msg_type, raw_msg, state)
  end

  defp run_reaction(trigger, raw_msg, state) do
    trigger
    |> state.react.(raw_msg, reaction_context(state))
    |> Enum.reduce(state, &apply_command/2)
  end

  defp reaction_context(state) do
    Map.take(state, [
      :account,
      :username,
      :password,
      :target_sub_id,
      :session_type,
      :connection_id,
      :user_on_login,
      :logged_in,
      :rejected_message_types
    ])
  end

  defp apply_command({:send, msg_type, fields}, state), do: send_message(state, msg_type, fields)
  defp apply_command({:account, account}, state), do: %{state | account: account}
  defp apply_command(:logged_in, state), do: mark_logged_in(state)

  defp mark_logged_in(%{logged_in: true} = state), do: state

  defp mark_logged_in(state) do
    SessionStatus.put(state.connection_id, state.session_type, :logged_in)

    %{state | logged_in: true}
    |> process_pending_subscriptions()
  end

  defp process_pending_subscriptions(%{pending_subscriptions: []} = state), do: state

  defp process_pending_subscriptions(state) do
    Logger.info("Processing #{length(state.pending_subscriptions)} pending subscriptions",
      source: state.process_name
    )

    state
    |> send_market_data_request(state.pending_subscriptions)
    |> Map.put(:pending_subscriptions, [])
  end

  defp send_position_request(state) do
    send_message(state, "AN", [
      {710, "pos_#{System.system_time(:millisecond)}"},
      {724, "0"},
      {263, "1"},
      {1, state.account},
      {60, timestamp()},
      {581, "1"},
      {715, DateTime.utc_now() |> DateTime.to_date() |> Date.to_iso8601(:basic)}
    ])
  end

  defp send_order_request(state) do
    send_message(state, "AF", [
      {584, "orders_#{System.system_time(:millisecond)}"},
      {585, "7"}
    ])
  end

  defp send_market_data_request(state, instruments) do
    no_symbols = length(instruments)
    symbols = Enum.map(instruments, &{55, &1})

    send_message(
      state,
      "V",
      [
        {262, "md_#{no_symbols}"},
        {263, "1"},
        {264, "1"},
        {265, "1"},
        {267, "2"},
        {269, "0"},
        {269, "1"},
        {146, "#{no_symbols}"}
      ] ++ symbols
    )
  end

  defp send_message(%{socket: nil} = state, msg_type, _fields) do
    Logger.warning("Not connected, dropping outbound #{msg_type}", source: state.process_name)
    state
  end

  defp send_message(state, msg_type, fields) do
    if MapSet.member?(state.rejected_message_types, msg_type) do
      Logger.debug("Skipping send of #{msg_type} - message type rejected by server",
        source: state.process_name
      )

      state
    else
      {seq, sequence} = Sequence.next_outbound(state.sequence)
      emit(%{state | sequence: sequence}, msg_type, fields, seq)
    end
  end

  defp emit(state, msg_type, fields, seq) do
    msg =
      ([
         {35, msg_type},
         {34, seq},
         {49, state.sender_comp_id},
         {52, timestamp()},
         {56, state.target_comp_id},
         {57, state.target_sub_id}
       ] ++ fields)
      |> Enum.reject(fn {_tag, value} -> is_nil(value) or value == "" end)
      |> Enum.map(fn {tag, value} -> "#{tag}=#{value}" end)
      |> Enum.join(<<1>>)

    msg = <<1>> <> msg
    length = byte_size(msg)
    msg = "8=#{state.fix_version}" <> <<1>> <> "9=#{length}" <> msg <> <<1>>

    checksum = Parser.calculate_checksum(msg)
    full_msg = msg <> "10=#{checksum}" <> <<1>>

    transport_send(state, full_msg)

    state
    |> store_sent(seq, full_msg)
    |> Map.put(:last_sent, System.system_time(:millisecond))
  end

  defp store_sent(%{sequence_recovery: false} = state, _seq, _message), do: state

  defp store_sent(state, seq, message) do
    %{state | store: state.message_store.put(state.store, seq, message)}
  end

  defp replay_range(state, begin_seq, end_seq) when begin_seq > end_seq, do: state

  defp replay_range(state, begin_seq, end_seq) do
    replayable =
      state.store
      |> state.message_store.fetch_range(begin_seq, end_seq)
      |> Enum.reject(fn {_seq, message} ->
        Parser.extract_msg_type(message) in @admin_msg_types
      end)

    {state, gap_start} =
      Enum.reduce(replayable, {state, begin_seq}, fn {seq, message}, {state, gap_start} ->
        state =
          state
          |> fill_gap(gap_start, seq)
          |> resend_stored(seq, message)

        {state, seq + 1}
      end)

    fill_gap(state, gap_start, end_seq + 1)
  end

  defp fill_gap(state, gap_start, next_seq) when gap_start >= next_seq, do: state

  defp fill_gap(state, gap_start, next_seq) do
    emit(state, "4", [{123, "Y"}, {36, next_seq}, {43, "Y"}], gap_start)
  end

  defp resend_stored(state, seq, message) do
    fields = Parser.split_fields(message)
    msg_type = field_value(fields, "35")
    orig_sending_time = field_value(fields, "52")

    body =
      fields
      |> Enum.reject(fn {tag, _value} -> tag in @rebuilt_header_tags end)
      |> Enum.map(fn {tag, value} -> {tag, value} end)

    emit(state, msg_type, body ++ [{43, "Y"}, {122, orig_sending_time}], seq)
  end

  defp field_value(fields, tag) do
    case List.keyfind(fields, tag, 0) do
      {^tag, value} -> value
      nil -> nil
    end
  end

  defp int_field(fields, tag) do
    with value when is_binary(value) <- field_value(fields, tag),
         {number, ""} <- Integer.parse(value) do
      number
    else
      _absent_or_invalid -> nil
    end
  end

  defp session_option_keys do
    %__MODULE__{host: nil, port: nil, username: nil, sender_comp_id: nil, target_comp_id: nil}
    |> Map.from_struct()
    |> Map.keys()
  end

  defp transport_connect(%{tls: false} = state) do
    :gen_tcp.connect(state.host, state.port, [:binary, active: :once])
  end

  defp transport_connect(state) do
    :ssl.connect(state.host, state.port, [:binary, active: :once] ++ tls_options(state))
  end

  defp tls_options(state) do
    base = [verify: :verify_peer, depth: 3, server_name_indication: state.host]

    base =
      if Keyword.has_key?(state.tls_opts, :cacerts) or
           Keyword.has_key?(state.tls_opts, :cacertfile) or
           state.tls_opts[:verify] == :verify_none do
        base
      else
        Keyword.put(base, :cacerts, :public_key.cacerts_get())
      end

    Keyword.merge(base, state.tls_opts)
  end

  defp transport_send(%{tls: false} = state, data), do: :gen_tcp.send(state.socket, data)
  defp transport_send(state, data), do: :ssl.send(state.socket, data)

  defp transport_close(%{tls: false} = state), do: :gen_tcp.close(state.socket)
  defp transport_close(state), do: :ssl.close(state.socket)

  defp activate_once(%{socket: nil} = state), do: state

  defp activate_once(%{tls: false} = state) do
    :inet.setopts(state.socket, active: :once)
    state
  end

  defp activate_once(state) do
    :ssl.setopts(state.socket, active: :once)
    state
  end

  defp decode(raw_msg, state), do: Parser.process_message(raw_msg, state.spec_name)

  defp session_key(conn), do: GenServer.call(conn, :session_key)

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

  defp signed_size(position) do
    magnitude = position |> Map.get(:size, "0") |> size_to_int() |> abs()

    case Map.get(position, :side) do
      side when side in [:sell, :short] -> -magnitude
      _long -> magnitude
    end
  end

  defp size_to_int(size) when is_integer(size), do: size

  defp size_to_int(size) when is_binary(size) do
    case Integer.parse(size) do
      {int, _rest} -> int
      :error -> 0
    end
  end

  defp size_to_int(_size), do: 0

  defp append_field(fields, _tag, nil), do: fields
  defp append_field(fields, tag, value), do: fields ++ [{tag, "#{value}"}]

  defp contingency_code(:oco), do: 1
  defp contingency_code(:oto), do: 2
  defp contingency_code(:els), do: 3
  defp contingency_code(code) when is_integer(code), do: code

  defp list_member_fields(orders, link_id, account) do
    orders
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {order, seq} ->
      [
        {11, order[:cl_ord_id] || "#{link_id}_#{seq}"},
        {67, seq},
        {583, link_id},
        {1, order[:account] || account},
        {55, order.symbol},
        {54, normalize_side(order.side)},
        {60, timestamp()},
        {38, "#{order.quantity}"},
        {40, order_type_code(order[:type] || :market)},
        {59, tif_code(order[:tif] || :gtc)}
      ]
      |> append_field(44, order[:price])
      |> append_field(99, order[:stop_price])
      |> append_field(77, order[:position_effect])
      |> append_field(9041, order[:pos_id])
    end)
  end

  defp protective_orders(symbol, quantity, side, stop_loss, take_profit, tif, pos_id) do
    closing_side = opposite(side)
    position_effect = if pos_id, do: "C", else: nil

    base = %{
      symbol: symbol,
      quantity: quantity,
      side: closing_side,
      tif: tif,
      position_effect: position_effect,
      pos_id: pos_id
    }

    stop =
      if stop_loss, do: [Map.merge(base, %{type: :stop, stop_price: stop_loss})], else: []

    profit =
      if take_profit, do: [Map.merge(base, %{type: :limit, price: take_profit})], else: []

    stop ++ profit
  end

  defp place_protective_single(conn, order) do
    fields =
      [
        {1, order[:account] || get_account(conn)},
        {38, "#{order.quantity}"},
        {11, "prot_#{System.unique_integer([:positive])}"},
        {40, order_type_code(order.type)},
        {54, normalize_side(order.side)},
        {55, order.symbol},
        {59, tif_code(order[:tif] || :gtc)},
        {60, timestamp()}
      ]
      |> append_field(44, order[:price])
      |> append_field(99, order[:stop_price])
      |> append_field(77, order[:position_effect])
      |> append_field(9041, order[:pos_id])

    send_custom_message(conn, {"D", fields})
  end

  defp order_type_code(type) when is_atom(type),
    do: FixAlchemy.Capabilities.order_type_code(type) || "1"

  defp order_type_code(code) when is_binary(code), do: code

  defp tif_code(tif) when is_atom(tif), do: FixAlchemy.Capabilities.tif_code(tif) || "1"
  defp tif_code(code) when is_binary(code), do: code

  defp opposite(side) when side in [:buy, 1, "1", "buy", "B"], do: :sell
  defp opposite(_side), do: :buy

  defp with_tracked_order(conn, order_id, fun) do
    {connection_id, session_type} = session_key(conn)

    case Portfolio.get_order(connection_id, session_type, order_id) do
      nil ->
        Logger.warning(
          "Order #{inspect(order_id)} not tracked; known orders: " <>
            inspect(Map.keys(Portfolio.get_orders(connection_id, session_type)))
        )

        {:error, :order_not_found}

      order ->
        Logger.info(
          "Acting on order #{inspect(order_id)}: cl_ord_id=#{inspect(order[:cl_ord_id])} " <>
            "order_id=#{inspect(order[:order_id])} symbol=#{inspect(order[:symbol])}"
        )

        fun.(order)
    end
  end

  defp normalize_side(side) when side in [1, "buy", "b", "Buy", "BUY", "B", :buy], do: 1
  defp normalize_side(side) when side in [2, "sell", "s", "Sell", "SELL", "S", :sell], do: 2
  defp normalize_side(_side), do: nil

  defp timestamp do
    <<ret::binary-size(21), _::binary>> =
      DateTime.utc_now()
      |> Calendar.strftime("%Y%m%d-%H:%M:%S.%f")

    ret
  end
end
