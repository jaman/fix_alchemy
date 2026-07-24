defmodule FixAlchemy do
  @moduledoc """
  FIX protocol engine for Elixir.

  Provides a complete FIX protocol client implementation with ETS-based parsing
  for high performance. Designed to be a pluggable backend for trading platforms.

  ## Quick Start

      {:ok, client} = FixAlchemy.connect(
        host: "fixdemo.fxcorporate.com",
        port: 9043,
        username: "demo_user",
        sender_comp_id: "CLIENT1",
        target_sub_id: "DEMO"
      )

      FixAlchemy.subscribe_market_data(client, ["EUR/USD", "GBP/USD"])
      FixAlchemy.order(client, "EUR/USD", 1000, :buy)

  ## Architecture

  FIXAlchemy is composed of two main components:

  - `FixAlchemy.Parser` - ETS-based FIX message parser
  - `FixAlchemy.Client` - GenServer managing FIX session lifecycle

  The parser must be initialized before use (handled automatically by the client).
  """

  alias FixAlchemy.Client

  @doc """
  Establish a FIX connection to a server.

  Returns `{:ok, pid}` on success or `{:error, reason}` on failure.

  ## Options

    * `:host` - Server hostname (required)
    * `:port` - Server port (required)
    * `:username` - FIX username (required)
    * `:sender_comp_id` - Sender component ID (required)
    * `:password` - FIX password (optional)
    * `:target_sub_id` - Target sub ID (optional)
    * `:target_comp_id` - Target component ID (default: "FXCM")
    * `:fix_version` - FIX version string (default: "FIX.4.4")
    * `:heartbeat_interval` - Heartbeat interval in seconds (default: 30)
    * `:reset_seq_number` - Reset sequence on login (default: "Y")
    * `:user_on_login` - Send username/password in logon message (default: false)
    * `:connection_id` - Unique ID for Registry naming (default: auto-generated)
    * `:spec_file` - Path to FIX spec XML file (default: from app config or FIX_SPEC_FILE env var)

  ## Examples

      {:ok, client} = FixAlchemy.connect(
        host: "fixdemo.fxcorporate.com",
        port: 9043,
        username: "demo_user",
        sender_comp_id: "CLIENT1",
        target_sub_id: "DEMO"
      )
  """
  @spec connect(keyword()) :: GenServer.on_start()
  def connect(opts) do
    opts =
      if Keyword.has_key?(opts, :connection_id) do
        opts
      else
        Keyword.put(opts, :connection_id, generate_connection_id())
      end

    connection_id = Keyword.fetch!(opts, :connection_id)
    session_type = Keyword.get(opts, :session_type, :trading)

    with {:ok, _supervisor} <-
           DynamicSupervisor.start_child(
             FixAlchemy.ClientSupervisor,
             {FixAlchemy.SessionSupervisor, opts}
           ) do
      case Registry.lookup(FixAlchemy.Registry, {connection_id, session_type}) do
        [{pid, _}] -> {:ok, pid}
        [] -> {:error, :client_not_started}
      end
    end
  end

  defp generate_connection_id do
    :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)
  end

  @doc """
  Disconnect from a FIX server.
  """
  @spec disconnect(GenServer.server()) :: :ok
  defdelegate disconnect(conn), to: Client, as: :stop

  @doc """
  Subscribe to market data for one or more instruments.

  ## Examples

      FixAlchemy.subscribe_market_data(client, "EUR/USD")
      FixAlchemy.subscribe_market_data(client, ["EUR/USD", "GBP/USD"])
  """
  @spec subscribe_market_data(GenServer.server(), binary() | [binary()]) :: :ok
  def subscribe_market_data(conn, instruments) do
    Client.subscribe_market_data(conn, instruments, nil, nil)
  end

  @doc """
  Unsubscribe from market data for one or more instruments.
  """
  @spec unsubscribe_market_data(GenServer.server(), binary() | [binary()]) :: :ok
  defdelegate unsubscribe_market_data(conn, instruments), to: Client

  @doc """
  Send a market order.

  ## Options
    * `:order_id` - Custom order ID (default: auto-generated)
    * `:account` - Account ID (default: from connection)
    * `:position_effect` - "O" (open), "C" (close) (optional)
    * `:order_type` - "1" (market), "2" (limit) (default: "1")
    * `:time_in_force` - "1" (GTC), "3" (IOC), etc. (default: "1")

  ## Examples

      FixAlchemy.order(conn, "EUR/USD", 1000, :buy)
      FixAlchemy.order(conn, "GBP/USD", 5000, :sell, position_effect: "C")
      FixAlchemy.order(conn, "USD/JPY", 2000, :buy, order_id: "custom_123")
  """
  @spec order(GenServer.server(), binary(), integer(), atom() | binary(), keyword()) :: :ok
  defdelegate order(conn, symbol, size, side, opts \\ []), to: Client

  @doc """
  Close all positions for a symbol.

  For hedging accounts, closes each position separately by ID.

  ## Options
    * `:side` - Filter by side (:buy or :sell). If not provided, closes all positions.

  ## Examples

      FixAlchemy.close_all_for_symbol(conn, "EUR/USD")
      FixAlchemy.close_all_for_symbol(conn, "USD/JPY", side: :buy)
  """
  @spec close_all_for_symbol(GenServer.server(), binary(), keyword()) :: :ok
  defdelegate close_all_for_symbol(conn, symbol, opts \\ []), to: Client

  @doc """
  Close all positions for a symbol by specifying size and side.

  For hedging accounts with multiple positions, closes each position separately.

  ## Examples

      FixAlchemy.close_position(conn, "EUR/USD", 1000)
  """
  @spec close_position(GenServer.server(), binary(), integer(), keyword()) :: :ok
  defdelegate close_position(conn, symbol, size, opts \\ []), to: Client

  @doc """
  Close a specific position by ID.

  For hedging accounts where multiple positions exist per symbol.

  ## Examples

      FixAlchemy.close_position_by_id(conn, "74615492", 1000)
  """
  @spec close_position_by_id(GenServer.server(), binary(), integer() | nil, keyword()) ::
          :ok | {:error, term()}
  defdelegate close_position_by_id(conn, position_id, size, opts \\ []), to: Client

  @doc """
  Get the account ID for a connection.
  """
  @spec get_account(GenServer.server()) :: binary()
  defdelegate get_account(conn), to: Client

  @doc """
  Get the current collateral report data.

  Contains margin, balance, and position information.
  """
  @spec get_collateral(GenServer.server()) :: map() | nil
  defdelegate get_collateral(conn), to: Client

  @doc """
  Request a new collateral report from the server.

  The report will be received asynchronously and stored in the client state.
  Use `get_collateral/1` to retrieve it.
  """
  @spec request_collateral(GenServer.server()) :: :ok
  defdelegate request_collateral(conn), to: Client

  @doc """
  Request the list of available instruments from the server.
  """
  @spec request_instruments(GenServer.server()) :: :ok
  defdelegate request_instruments(conn), to: Client

  @doc """
  List all instruments currently known to the client.
  """
  @spec list_instruments(GenServer.server()) :: [binary()]
  defdelegate list_instruments(conn), to: Client

  @doc """
  Get current market data for a specific instrument.
  """
  @spec get_instrument(GenServer.server(), binary()) :: map() | nil
  defdelegate get_instrument(conn, instrument), to: Client

  @doc """
  Request current positions from the server.

  Positions will be received asynchronously and stored in the client state.
  Use `get_positions/1` to retrieve them.

  ## Options
    * `:interval` - If provided, requests positions every N milliseconds
  """
  @spec request_positions(GenServer.server(), keyword()) :: :ok
  def request_positions(conn, opts \\ []), do: Client.request_positions(conn, opts)

  @doc """
  Get all cached positions.

  Returns a map of position_id => position data.
  For hedging accounts, multiple positions can exist for the same symbol.
  """
  @spec get_positions(GenServer.server()) :: map()
  defdelegate get_positions(conn), to: Client

  @doc """
  Get positions for a specific symbol.

  Returns a list of positions for the given symbol.
  Useful for hedging accounts where multiple positions can exist per symbol.
  """
  @spec get_positions_by_symbol(GenServer.server(), binary()) :: [map()]
  defdelegate get_positions_by_symbol(conn, symbol), to: Client

  @doc """
  Get a specific position by ID.
  """
  @spec get_position(GenServer.server(), binary()) :: map() | nil
  defdelegate get_position(conn, position_id), to: Client

  @doc """
  Request open orders from the server.

  Orders will be received asynchronously and stored in the client state.
  Use `get_orders/1` to retrieve them.
  """
  @spec request_orders(GenServer.server()) :: :ok
  defdelegate request_orders(conn), to: Client

  @doc """
  Get cached open orders.

  Returns a map of order_id => order data.
  """
  @spec get_orders(GenServer.server()) :: map()
  defdelegate get_orders(conn), to: Client

  @doc """
  Get a specific order by ID.
  """
  @spec get_order(GenServer.server(), binary()) :: map() | nil
  defdelegate get_order(conn, order_id), to: Client

  @doc """
  Cancel a pending order.

  ## Examples

      FixAlchemy.cancel_order(conn, "EUR/USD_1735480000")
  """
  @spec cancel_order(GenServer.server(), binary()) :: :ok
  defdelegate cancel_order(conn, order_id), to: Client

  @doc """
  Modify a pending order's price and/or quantity.

  ## Examples

      FixAlchemy.modify_order(conn, "EUR/USD_1735480000", price: "1.0850")
      FixAlchemy.modify_order(conn, "EUR/USD_1735480000", size: 2000)
      FixAlchemy.modify_order(conn, "EUR/USD_1735480000", price: "1.0850", size: 2000)
  """
  @spec modify_order(GenServer.server(), binary(), keyword()) :: :ok
  defdelegate modify_order(conn, order_id, opts \\ []), to: Client

  @doc """
  Place a limit order.

  ## Examples

      FixAlchemy.limit_order(conn, "EUR/USD", 1000, :buy, "1.0850")
      FixAlchemy.limit_order(conn, "GBP/USD", 5000, :sell, "1.2650", time_in_force: "3")
  """
  @spec limit_order(
          GenServer.server(),
          binary(),
          integer(),
          atom() | binary(),
          binary(),
          keyword()
        ) :: :ok
  defdelegate limit_order(conn, symbol, size, side, price, opts \\ []), to: Client

  @doc """
  Place a stop order.

  ## Examples

      FixAlchemy.stop_order(conn, "EUR/USD", 1000, :buy, "1.0900")
      FixAlchemy.stop_order(conn, "GBP/USD", 5000, :sell, "1.2600")
  """
  @spec stop_order(
          GenServer.server(),
          binary(),
          integer(),
          atom() | binary(),
          binary(),
          keyword()
        ) :: :ok
  defdelegate stop_order(conn, symbol, size, side, stop_price, opts \\ []), to: Client

  @doc """
  Get simplified account summary.

  Returns key account metrics from the collateral report.

  ## Examples

      summary = FixAlchemy.get_account_summary(conn)
      # => %{balance: "10000", equity: "10050", margin_used: "200", unrealized_pl: "50", account_id: "..."}
  """
  @spec get_account_summary(GenServer.server()) :: map() | nil
  defdelegate get_account_summary(conn), to: Client

  @doc """
  Send a custom FIX message.

  ## Examples

      FixAlchemy.send_message(conn, {"g", [{263, "1"}, {335, "2"}]})
  """
  @spec send_message(GenServer.server(), {binary(), list()}) :: :ok
  defdelegate send_message(conn, message), to: Client, as: :send_custom_message
end
