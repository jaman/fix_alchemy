defmodule TradingBackend.FIXAdapter do
  @moduledoc """
  TradingBackend implementation for FIX protocol connections.

  Wraps `FixAlchemy.Client` to provide the standardized TradingBackend interface.

  ## Connection Options

  See `FixAlchemy.connect/1` for full options. Common options:

    * `:host` - FIX server hostname (required)
    * `:port` - FIX server port (required)
    * `:username` - FIX username (required)
    * `:sender_comp_id` - Sender component ID (required)
    * `:password` - FIX password (optional)
    * `:target_sub_id` - Target sub ID (optional)
    * `:target_comp_id` - Target component ID (default: "FXCM")
    * `:fix_version` - FIX version string (default: "FIX.4.4")
    * `:spec_file` - Path to FIX spec XML file

  ## Example

      {:ok, conn} = TradingBackend.FIXAdapter.connect(
        host: "fixdemo.fxcorporate.com",
        port: 9043,
        username: "demo_user",
        sender_comp_id: "CLIENT1",
        target_sub_id: "DEMO",
        spec_file: "FIXFXCM10.xml"
      )

      TradingBackend.FIXAdapter.subscribe_market_data(conn, "EUR/USD")
      {:ok, order_id} = TradingBackend.FIXAdapter.market_order(conn, "EUR/USD", 1000, :buy)
  """

  @behaviour TradingBackend

  alias FixAlchemy

  @impl true
  def connect(opts) do
    FixAlchemy.connect(opts)
  end

  @impl true
  def disconnect(conn) do
    FixAlchemy.disconnect(conn)
    :ok
  end

  @impl true
  def connection_status(_conn) do
    :connected
  end

  @impl true
  def subscribe_market_data(conn, instruments) do
    FixAlchemy.subscribe_market_data(conn, instruments)
  end

  @impl true
  def unsubscribe_market_data(conn, instruments) do
    FixAlchemy.unsubscribe_market_data(conn, instruments)
  end

  @impl true
  def get_market_data(conn, instrument) do
    case FixAlchemy.get_instrument(conn, instrument) do
      nil -> {:error, :not_found}
      data -> {:ok, data}
    end
  end

  @impl true
  def list_instruments(conn) do
    {:ok, FixAlchemy.list_instruments(conn)}
  end

  @impl true
  def request_instruments(conn) do
    FixAlchemy.request_instruments(conn)
  end

  @impl true
  def market_order(conn, instrument, size, side, opts \\ []) do
    FixAlchemy.order(conn, instrument, size, side, opts)
    order_id = opts[:order_id] || "#{instrument}_#{DateTime.utc_now() |> DateTime.to_unix()}"
    {:ok, order_id}
  end

  @impl true
  def limit_order(conn, instrument, size, side, price, opts \\ []) do
    FixAlchemy.limit_order(conn, instrument, size, side, price, opts)
    order_id = opts[:order_id] || "#{instrument}_#{DateTime.utc_now() |> DateTime.to_unix()}"
    {:ok, order_id}
  end

  @impl true
  def stop_order(conn, instrument, size, side, stop_price, opts \\ []) do
    FixAlchemy.stop_order(conn, instrument, size, side, stop_price, opts)
    order_id = opts[:order_id] || "#{instrument}_#{DateTime.utc_now() |> DateTime.to_unix()}"
    {:ok, order_id}
  end

  @impl true
  def cancel_order(conn, order_id) do
    FixAlchemy.cancel_order(conn, order_id)
  end

  @impl true
  def modify_order(conn, order_id, opts \\ []) do
    FixAlchemy.modify_order(conn, order_id, opts)
  end

  @impl true
  def get_order(conn, order_id) do
    {:ok, FixAlchemy.get_order(conn, order_id)}
  end

  @impl true
  def get_orders(conn) do
    orders = FixAlchemy.get_orders(conn)
    {:ok, Map.values(orders)}
  end

  @impl true
  def request_orders(conn) do
    FixAlchemy.request_orders(conn)
  end

  @impl true
  def get_positions(conn) do
    positions = FixAlchemy.get_positions(conn)
    {:ok, Map.values(positions)}
  end

  @impl true
  def get_positions_by_symbol(conn, instrument) do
    {:ok, FixAlchemy.get_positions_by_symbol(conn, instrument)}
  end

  @impl true
  def get_position(conn, position_id) do
    {:ok, FixAlchemy.get_position(conn, position_id)}
  end

  @impl true
  def request_positions(conn, opts \\ []) do
    FixAlchemy.request_positions(conn, opts)
  end

  @impl true
  def close_position_by_id(conn, position_id, size, opts \\ []) do
    FixAlchemy.close_position_by_id(conn, position_id, size, opts)
  end

  @impl true
  def close_all_for_symbol(conn, instrument, opts \\ []) do
    FixAlchemy.close_all_for_symbol(conn, instrument, opts)
  end

  @impl true
  def get_account(conn) do
    {:ok, FixAlchemy.get_account(conn)}
  end

  @impl true
  def get_account_summary(conn) do
    case FixAlchemy.get_account_summary(conn) do
      nil -> {:error, :not_available}
      summary -> {:ok, summary}
    end
  end

  @impl true
  def request_collateral(conn) do
    FixAlchemy.request_collateral(conn)
  end

  @impl true
  def get_collateral(conn) do
    {:ok, FixAlchemy.get_collateral(conn)}
  end

  @impl true
  def get_historical_data(_conn, _instrument, _opts \\ []) do
    {:error, :not_implemented}
  end
end
