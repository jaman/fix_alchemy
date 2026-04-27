defmodule FixAlchemy.TradingBackend do
  @moduledoc """
  TradeAlchemy backend registration for FIX protocol.

  Provides configuration schema for FIX connections.
  Auto-discovered by TradeAlchemy when FixAlchemy is added as a dependency.

  This module implements the TradeAlchemy.TradingBackend protocol by providing
  `backend_config/0` and `__backend__/0` functions. No explicit `use` is needed
  to avoid circular dependencies.
  """

  @doc """
  Marker function for backend discovery.

  TradeAlchemy scans for modules implementing this function to discover backends.
  """
  def __backend__, do: true

  @doc """
  Return backend configuration for TradeAlchemy.

  Automatically called during backend discovery.
  """
  def backend_config do
    %{
      id: :fix,
      name: "FIX Protocol",
      fields: [
        %{
          name: :host,
          type: :string,
          label: "Host (Trading)",
          required: true,
          description: "FIX trading server hostname"
        },
        %{
          name: :port,
          type: :integer,
          label: "Port (Trading)",
          required: true,
          description: "FIX trading server port"
        },
        %{
          name: :host_md,
          type: :string,
          label: "Host (Market Data)",
          required: false,
          description: "FIX market data server hostname (leave empty for single session)"
        },
        %{
          name: :port_md,
          type: :integer,
          label: "Port (Market Data)",
          required: false,
          description: "FIX market data server port"
        },
        %{
          name: :username,
          type: :string,
          label: "Username",
          required: true
        },
        %{
          name: :password,
          type: :password,
          label: "Password",
          required: false
        },
        %{
          name: :account,
          type: :string,
          label: "Account ID",
          required: false,
          description: "Account ID (if not auto-discovered via CollateralReport)"
        },
        %{
          name: :sender_comp_id,
          type: :string,
          label: "Sender Comp ID (Trading)",
          required: true,
          description: "FIX SenderCompID for trading session"
        },
        %{
          name: :sender_comp_id_md,
          type: :string,
          label: "Sender Comp ID (Market Data)",
          required: false,
          description: "FIX SenderCompID for market data session (leave empty for single session)"
        },
        %{
          name: :target_comp_id,
          type: :string,
          label: "Target Comp ID",
          required: false,
          description: "FIX TargetCompID (default: FXCM)"
        },
        %{
          name: :target_sub_id,
          type: :string,
          label: "Target Sub ID",
          required: false,
          description: "FIX TargetSubID"
        },
        %{
          name: :heartbeat_interval,
          type: :integer,
          label: "Heartbeat Interval (sec)",
          required: false,
          default: 30
        },
        %{
          name: :fix_spec_path,
          type: :string,
          label: "FIX Spec Path",
          required: false,
          description: "Path to FIX XML spec file (e.g., FIXFXCM10.xml)"
        },
        %{
          name: :two_step_login,
          type: :boolean,
          label: "Two-Step Login",
          required: false,
          default: false,
          description: "Send credentials in login message"
        }
      ]
    }
  end

  @doc """
  Start a FIX connection.

  Starts a FIX client process for the given connection ID with the provided configuration.
  """
  def connect(connection_id, config) do
    require Logger
    #    Logger.debug("FixAlchemy: Starting FIX client for connection: #{connection_id}")

    base_opts = config

    base_opts =
      if Keyword.has_key?(base_opts, :two_step_login) do
        value = Keyword.get(base_opts, :two_step_login)
        base_opts |> Keyword.delete(:two_step_login) |> Keyword.put(:user_on_login, not value)
      else
        base_opts
      end

    base_opts =
      if Keyword.has_key?(base_opts, :fix_spec_path) do
        spec_file = Keyword.get(base_opts, :fix_spec_path)
        base_opts |> Keyword.delete(:fix_spec_path) |> Keyword.put(:spec_file, spec_file)
      else
        spec_file = Path.join([File.cwd!(), "..", "FIXFXCM10.xml"]) |> Path.expand()
        Keyword.put(base_opts, :spec_file, spec_file)
      end

    sender_comp_id_md = Keyword.get(config, :sender_comp_id_md)
    host_md = Keyword.get(config, :host_md)
    port_md = Keyword.get(config, :port_md)

    dual_session =
      sender_comp_id_md != nil && sender_comp_id_md != "" &&
        host_md != nil && host_md != "" &&
        port_md != nil

    base_opts =
      base_opts
      |> Keyword.put(:connection_id, connection_id)
      |> Keyword.put(:pubsub_module, TradeAlchemy.PubSub)
      |> Keyword.put(:pubsub_topic, "position:#{connection_id}")
      |> Keyword.delete(:sender_comp_id_md)
      |> Keyword.delete(:host_md)
      |> Keyword.delete(:port_md)

    if dual_session do
      #      Logger.debug("FixAlchemy: Starting dual-session mode (trading + MD)")
      #      Logger.debug("  Trading: #{Keyword.get(config, :host)}:#{Keyword.get(config, :port)}")
      #      Logger.debug("  MD: #{host_md}:#{port_md}")

      trading_opts = Keyword.put(base_opts, :session_type, :trading)

      md_opts =
        base_opts
        |> Keyword.put(:session_type, :md)
        |> Keyword.put(:sender_comp_id, sender_comp_id_md)
        |> Keyword.put(:host, host_md)
        |> Keyword.put(:port, port_md)

      with {:ok, trading_pid} <- start_session({connection_id, :trading}, trading_opts),
           {:ok, _md_pid} <- start_session({connection_id, :md}, md_opts),
           {:ok, _tracker_pid} <- start_position_tracker(connection_id, config) do
        {:ok, trading_pid}
      end
    else
      #      Logger.debug("FixAlchemy: Starting single-session mode")
      trading_opts = Keyword.put(base_opts, :session_type, :trading)

      with {:ok, trading_pid} <- start_session({connection_id, :trading}, trading_opts),
           {:ok, _tracker_pid} <- start_position_tracker(connection_id, config) do
        {:ok, trading_pid}
      end
    end
  end

  defp start_session(registry_key, opts) do
    case Registry.lookup(FixAlchemy.Registry, registry_key) do
      [{pid, _}] when is_pid(pid) ->
        {:error, {:already_started, pid}}

      [] ->
        child_spec = {FixAlchemy.Client, opts}
        DynamicSupervisor.start_child(FixAlchemy.ClientSupervisor, child_spec)
    end
  end

  defp start_position_tracker(connection_id, config) do
    case Registry.lookup(FixAlchemy.Registry, {connection_id, :position_tracker}) do
      [{pid, _}] when is_pid(pid) ->
        {:ok, pid}

      [] ->
        tracker_opts = [
          connection_id: connection_id,
          base_currency: Keyword.get(config, :base_currency, "USD"),
          initial_balance: Keyword.get(config, :initial_balance, 10_000.0)
        ]

        child_spec = {FixAlchemy.PositionTracker, tracker_opts}
        DynamicSupervisor.start_child(FixAlchemy.ClientSupervisor, child_spec)
    end
  end

  @doc """
  Stop a FIX connection.

  Stops the FIX client process for the given connection ID.
  """
  def disconnect(connection_id) do
    require Logger
    Logger.debug("FixAlchemy: Stopping FIX client for connection: #{connection_id}")

    case Registry.lookup(FixAlchemy.Registry, {connection_id, :trading}) do
      [{pid, _}] ->
        DynamicSupervisor.terminate_child(FixAlchemy.ClientSupervisor, pid)

      [] ->
        :ok
    end

    case Registry.lookup(FixAlchemy.Registry, {connection_id, :md}) do
      [{pid, _}] ->
        DynamicSupervisor.terminate_child(FixAlchemy.ClientSupervisor, pid)

      [] ->
        :ok
    end

    case Registry.lookup(FixAlchemy.Registry, {connection_id, :position_tracker}) do
      [{pid, _}] ->
        DynamicSupervisor.terminate_child(FixAlchemy.ClientSupervisor, pid)

      [] ->
        :ok
    end

    :ok
  end

  def subscribe_market_data(connection_id, symbols, pubsub_module, pubsub_topic) do
    with_client(connection_id, :md, fn pid ->
      FixAlchemy.Client.subscribe_market_data(pid, symbols, pubsub_module, pubsub_topic)
    end)
  end

  def unsubscribe_market_data(connection_id, symbols) do
    with_client(connection_id, :md, fn pid ->
      FixAlchemy.Client.unsubscribe_market_data(pid, symbols)
    end)
  end

  def set_active_account(_connection_id, _account) do
    :ok
  end

  def send_order(connection_id, order_params) do
    with_client(connection_id, fn pid ->
      order_id = "#{order_params.symbol}_#{DateTime.utc_now() |> DateTime.to_unix()}"

      result = FixAlchemy.Client.order(
        pid,
        order_params.symbol,
        order_params.quantity,
        order_params.side,
        account: order_params.account,
        order_id: order_id
      )

      case result do
        :ok ->
          {:ok, %{
            order_id: order_id,
            status: :pending,
            filled_quantity: 0.0,
            average_fill_price: 0.0
          }}
        other -> other
      end
    end)
  end

  def close_position(connection_id, position_id) do
    with_client(connection_id, fn pid ->
      FixAlchemy.Client.close_position_by_id(pid, position_id, nil)
    end)
  end

  def close_all_for_instrument(connection_id, symbol) do
    with_client(connection_id, fn pid ->
      FixAlchemy.Client.close_all_for_symbol(pid, symbol)
    end)
  end

  def close_all_for_side(connection_id, symbol, side) do
    with_client(connection_id, fn pid ->
      FixAlchemy.Client.close_all_for_symbol(pid, symbol, side: side)
    end)
  end

  def get_account_info(connection_id) do
    with_client(connection_id, fn pid ->
      {:ok, FixAlchemy.Client.get_account_summary(pid)}
    end)
  end

  @doc """
  Get positions in platform standard format.

  ## TradingBackend Standard Format

  Returns positions with:
    - broker_position_id: String (unique position identifier)
    - symbol: String (platform format with /, e.g. "EUR/USD")
    - side: :long | :short
    - quantity: Float (position size)
    - entry_price: Float (average entry price)
    - current_price: Float (current market price, same as entry if unavailable)
    - unrealized_pnl: Float (unrealized P&L, 0 if unavailable)
  """
  def get_positions(connection_id) do
    with_client(connection_id, fn pid ->
      positions = FixAlchemy.Client.get_positions(pid)

      transformed_positions =
        positions
        |> Enum.map(fn {_id, pos} -> transform_position_to_platform(pos) end)

      {:ok, transformed_positions}
    end)
  end

  defp transform_position_to_platform(pos) do
    entry_price = parse_position_float(pos.avg_price)
    side = if pos.side == :buy, do: :long, else: :short

    %{
      id: pos.position_id || "unknown",
      symbol: pos.symbol || "N/A",
      side: side,
      quantity: parse_position_float(pos.size),
      entry_price: entry_price,
      current_price: entry_price,
      unrealized_pnl: parse_position_float(pos.unrealized_pl),
      order_id: nil
    }
  end

  defp parse_position_float(nil), do: 0.0

  defp parse_position_float(value) when is_binary(value) do
    case Float.parse(value) do
      {float, _} -> float
      :error -> 0.0
    end
  end

  defp parse_position_float(value) when is_number(value), do: value

  def request_collateral(connection_id) do
    with_client(connection_id, fn pid ->
      FixAlchemy.Client.request_collateral(pid)
    end)
  end

  def get_status(connection_id) do
    case Registry.lookup(FixAlchemy.Registry, {connection_id, :trading}) do
      [{pid, _}] when is_pid(pid) ->
        alive = Process.alive?(pid)

        if alive do
          try do
            state = :sys.get_state(pid, 1000)
            {:ok, %{pid: pid, alive: true, logged_in: state.logged_in}}
          rescue
            _ -> {:ok, %{pid: pid, alive: true, details: "timeout"}}
          end
        else
          {:ok, %{pid: pid, alive: false}}
        end

      [] ->
        {:error, :not_found}
    end
  end

  def list_subscriptions(connection_id) do
    with_client(connection_id, :md, fn pid ->
      market_data = FixAlchemy.Client.list_instruments(pid)
      {:ok, %{market_data: market_data}}
    end)
  end

  def get_trade_history(_connection_id, _opts \\ []) do
    {:ok, []}
  end

  defp with_client(connection_id, fun) do
    with_client(connection_id, :trading, fun)
  end

  defp with_client(connection_id, session_type, fun) do
    case Registry.lookup(FixAlchemy.Registry, {connection_id, session_type}) do
      [{pid, _}] when is_pid(pid) ->
        fun.(pid)

      [] when session_type == :md ->
        with_client(connection_id, :trading, fun)

      [] ->
        {:error, :not_found}
    end
  end
end
