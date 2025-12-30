defmodule TradingBackend do
  @moduledoc """
  Behavior defining a common interface for trading backends.

  Enables swapping between different broker protocols (FIX, REST, WebSocket)
  while maintaining a consistent API for the trading platform.

  ## Supported Backends

  - FIX Protocol (FXCM, Interactive Brokers, etc.) - via `TradingBackend.FIXAdapter`
  - REST APIs (Oanda, Alpaca, etc.) - TBD
  - WebSocket APIs - TBD

  ## Usage

      # Connect to a backend
      {:ok, conn} = TradingBackend.FIXAdapter.connect(
        host: "fixdemo.fxcorporate.com",
        port: 9043,
        username: "demo",
        sender_comp_id: "CLIENT1"
      )

      # Subscribe to market data
      TradingBackend.FIXAdapter.subscribe_market_data(conn, ["EUR/USD", "GBP/USD"])

      # Place orders
      {:ok, order_id} = TradingBackend.FIXAdapter.market_order(conn, "EUR/USD", 1000, :buy)
      {:ok, order_id} = TradingBackend.FIXAdapter.limit_order(conn, "GBP/USD", 2000, :sell, "1.2650")

      # Get positions
      {:ok, positions} = TradingBackend.FIXAdapter.get_positions(conn)

  ## Multi-Connection Support

  Backends return connection handles that can be used concurrently.
  The platform can maintain multiple connections to different brokers:

      {:ok, fxcm_conn} = TradingBackend.FIXAdapter.connect(fxcm_opts)
      {:ok, oanda_conn} = TradingBackend.OandaAdapter.connect(oanda_opts)

      # Both connections work independently
      TradingBackend.FIXAdapter.market_order(fxcm_conn, "EUR/USD", 1000, :buy)
      TradingBackend.OandaAdapter.market_order(oanda_conn, "EUR/USD", 1000, :buy)
  """

  @type connection :: pid() | term()
  @type instrument :: String.t()
  @type order_id :: String.t()
  @type position_id :: String.t()
  @type side :: :buy | :sell
  @type order_type :: :market | :limit | :stop

  @doc """
  Establish connection to the trading backend.

  Returns `{:ok, connection}` on success or `{:error, reason}` on failure.

  ## Options

  Backend-specific. See individual adapter documentation.
  """
  @callback connect(opts :: keyword()) :: {:ok, connection} | {:error, term()}

  @doc """
  Disconnect from the trading backend.

  Closes the connection and releases resources.
  """
  @callback disconnect(connection) :: :ok

  @doc """
  Get current connection status.

  Returns one of: `:connected`, `:disconnected`, `:connecting`, `:reconnecting`
  """
  @callback connection_status(connection) :: atom()

  @doc """
  Subscribe to real-time market data for instruments.

  Instruments can be a single symbol or list of symbols.
  Updates are received asynchronously and cached in the connection state.
  """
  @callback subscribe_market_data(connection, instrument | [instrument]) ::
              :ok | {:error, term()}

  @doc """
  Unsubscribe from real-time market data.
  """
  @callback unsubscribe_market_data(connection, instrument | [instrument]) ::
              :ok | {:error, term()}

  @doc """
  Get current market data for an instrument.

  Returns cached data from subscriptions. Subscribe first with `subscribe_market_data/2`.

  ## Response Format

      {:ok, %{
        symbol: "EUR/USD",
        bid: "1.0828",
        ask: "1.0829",
        timestamp: ~U[2025-01-01 12:00:00Z]
      }}
  """
  @callback get_market_data(connection, instrument) :: {:ok, map()} | {:error, term()}

  @doc """
  List all available instruments.

  May require calling `request_instruments/1` first depending on backend.
  """
  @callback list_instruments(connection) :: {:ok, [instrument]} | {:error, term()}

  @doc """
  Request instrument list from server.

  Some backends require an explicit request before `list_instruments/1` returns data.
  """
  @callback request_instruments(connection) :: :ok | {:error, term()}

  @doc """
  Place a market order.

  ## Options

    * `:order_id` - Custom order ID (default: auto-generated)
    * `:position_effect` - "O" (open), "C" (close)
    * `:time_in_force` - Order duration ("1" = GTC, "3" = IOC, etc.)

  Returns `{:ok, order_id}` on success.
  """
  @callback market_order(connection, instrument, size :: integer(), side, opts :: keyword()) ::
              {:ok, order_id} | {:error, term()}

  @doc """
  Place a limit order.

  ## Options

  Same as `market_order/5` plus:
    * `:price` - Limit price (may be required or optional depending on backend)
  """
  @callback limit_order(
              connection,
              instrument,
              size :: integer(),
              side,
              price :: String.t(),
              opts :: keyword()
            ) :: {:ok, order_id} | {:error, term()}

  @doc """
  Place a stop order.

  ## Options

  Same as `market_order/5`.
  """
  @callback stop_order(
              connection,
              instrument,
              size :: integer(),
              side,
              stop_price :: String.t(),
              opts :: keyword()
            ) :: {:ok, order_id} | {:error, term()}

  @doc """
  Cancel a pending order.
  """
  @callback cancel_order(connection, order_id) :: :ok | {:error, term()}

  @doc """
  Modify a pending order.

  ## Options

    * `:price` - New limit price
    * `:size` - New order size
    * `:stop_price` - New stop price
  """
  @callback modify_order(connection, order_id, opts :: keyword()) :: :ok | {:error, term()}

  @doc """
  Get a specific order by ID.

  Returns cached order data or nil if not found.
  """
  @callback get_order(connection, order_id) :: {:ok, map() | nil} | {:error, term()}

  @doc """
  Get all open orders.

  Returns a list of order maps. May require calling `request_orders/1` first.
  """
  @callback get_orders(connection) :: {:ok, [map()]} | {:error, term()}

  @doc """
  Request open orders from server.

  Some backends require an explicit request before `get_orders/1` returns data.
  """
  @callback request_orders(connection) :: :ok | {:error, term()}

  @doc """
  Get all open positions.

  Returns a list of position maps. May require calling `request_positions/1` first.

  ## Response Format

      {:ok, [
        %{
          position_id: "12345",
          symbol: "EUR/USD",
          side: :buy,
          size: "1000",
          avg_price: "1.0850",
          unrealized_pl: "50.00"
        }
      ]}
  """
  @callback get_positions(connection) :: {:ok, [map()]} | {:error, term()}

  @doc """
  Get positions for a specific instrument.
  """
  @callback get_positions_by_symbol(connection, instrument) :: {:ok, [map()]} | {:error, term()}

  @doc """
  Get a specific position by ID.
  """
  @callback get_position(connection, position_id) :: {:ok, map() | nil} | {:error, term()}

  @doc """
  Request positions from server.

  Some backends require an explicit request before `get_positions/1` returns data.
  """
  @callback request_positions(connection, opts :: keyword()) :: :ok | {:error, term()}

  @doc """
  Close a position by ID.

  For hedging accounts where multiple positions exist per symbol.
  """
  @callback close_position_by_id(connection, position_id, size :: integer(), opts :: keyword()) ::
              :ok | {:error, term()}

  @doc """
  Close all positions for an instrument.

  ## Options

    * `:side` - Only close positions on this side (:buy or :sell)
  """
  @callback close_all_for_symbol(connection, instrument, opts :: keyword()) ::
              :ok | {:error, term()}

  @doc """
  Get account information.

  Returns account ID and other backend-specific data.
  """
  @callback get_account(connection) :: {:ok, String.t() | map()} | {:error, term()}

  @doc """
  Get account summary with key metrics.

  ## Response Format

      {:ok, %{
        account_id: "12345",
        balance: "10000.00",
        equity: "10050.00",
        margin_used: "200.00",
        margin_available: "9800.00",
        unrealized_pl: "50.00"
      }}
  """
  @callback get_account_summary(connection) :: {:ok, map()} | {:error, term()}

  @doc """
  Request account/collateral data from server.

  Some backends require an explicit request before account data is available.
  """
  @callback request_collateral(connection) :: :ok | {:error, term()}

  @doc """
  Get collateral report with detailed margin and position information.
  """
  @callback get_collateral(connection) :: {:ok, map() | nil} | {:error, term()}

  @doc """
  Get historical price data for an instrument.

  **TBD**: Different backends provide historical data differently:
  - Some via FIX protocol (limited support)
  - Some via separate REST APIs
  - Some require third-party data providers

  ## Options (Proposed)

    * `:timeframe` - Candle interval ("M1", "M5", "H1", "D1", etc.)
    * `:from` - Start datetime
    * `:to` - End datetime
    * `:count` - Number of candles to retrieve

  ## Response Format (Proposed)

      {:ok, [
        %{
          timestamp: ~U[2025-01-01 12:00:00Z],
          open: "1.0850",
          high: "1.0860",
          low: "1.0845",
          close: "1.0855",
          volume: "1000000"
        }
      ]}

  ## Implementation Notes

  Backends should document how they provide historical data:
  - FIX backends: May not support historical data via FIX; may need separate REST API
  - REST backends: Usually have dedicated historical data endpoints
  - Hybrid approach: Use third-party data provider (e.g., Alpha Vantage, Polygon.io)
  """
  @callback get_historical_data(connection, instrument, opts :: keyword()) ::
              {:ok, [map()]} | {:error, :not_implemented | term()}
end
