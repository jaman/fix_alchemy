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
          required: false,
          description:
            "FIX trading server hostname (leave empty for a market-data-only connection)"
        },
        %{
          name: :port,
          type: :integer,
          label: "Port (Trading)",
          required: false,
          description: "FIX trading server port"
        },
        %{
          name: :host_md,
          type: :string,
          label: "Host (Market Data)",
          required: false,
          description:
            "FIX market data server hostname (leave empty to share the trading session, or fill only these fields for a market-data-only connection)"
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
          required: false,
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
          name: :tls,
          type: :boolean,
          label: "TLS",
          required: false,
          default: false,
          description: "Connect over TLS (verifies the server against the OS trust store)"
        },
        %{
          name: :sequence_recovery,
          type: :boolean,
          label: "Sequence Recovery",
          required: false,
          default: false,
          description:
            "Track inbound MsgSeqNum, request resends on gaps, and replay sent messages on request. Leave off when the session resets sequence numbers on every logon."
        },
        %{
          name: :fix_spec_path,
          type: :string,
          label: "FIX Spec Path",
          required: false,
          description: "Path to FIX XML spec file (e.g., FIX44.xml)"
        },
        %{
          name: :two_step_login,
          type: :boolean,
          label: "Two-Step Login",
          required: false,
          default: false,
          description: "Send credentials in login message"
        },
        %{
          name: :historical_source,
          type: :select,
          label: "Historical Candles",
          required: false,
          options: [
            %{label: "FXCM CandleData (public, delayed)", value: "fxcm_candledata"},
            %{label: "FXCM fxlite platform (current)", value: "fxcm_fxlite"},
            %{label: "FIX session (native)", value: "fix_session"},
            %{label: "Custom module", value: "custom"},
            %{label: "None", value: "none"}
          ],
          description: "Source for chart history; FIX itself carries no historical data"
        },
        %{
          name: :historical_module,
          type: :string,
          label: "Historical Module",
          required: false,
          description:
            "Elixir module implementing FixAlchemy.HistoricalCandles (when source is Custom)"
        },
        %{
          name: :fxlite_username,
          type: :string,
          label: "fxlite Username",
          required: false,
          description: "FXCM platform login for fxlite historical data (defaults to Username)"
        },
        %{
          name: :fxlite_password,
          type: :password,
          label: "fxlite Password",
          required: false,
          description: "FXCM platform password (defaults to Password)"
        },
        %{
          name: :fxlite_url,
          type: :string,
          label: "fxlite Server URL",
          required: false,
          description: "Hosts.jsp base URL (default https://www.fxcorporate.com)"
        },
        %{
          name: :fxlite_connection,
          type: :string,
          label: "fxlite Connection",
          required: false,
          description: "fxlite connection name, e.g. Demo or Real (default Demo)"
        }
      ]
    }
  end

  @doc """
  Start a FIX connection.

  Starts one FIX client per configured session (trading and/or market data)
  independently: the connection is considered up if at least one session
  starts, and per-session outcomes are recorded in `FixAlchemy.SessionStatus`.
  """
  def connect(connection_id, config) do
    case configured_sessions(config) do
      [] ->
        {:error, :no_session_configured}

      sessions ->
        FixAlchemy.SessionStatus.clear(connection_id)
        base_opts = build_base_opts(connection_id, config)

        results =
          Enum.map(sessions, fn session_type ->
            FixAlchemy.SessionStatus.put(connection_id, session_type, :connecting)

            {session_type,
             start_session(
               {connection_id, session_type},
               session_opts(base_opts, session_type, config)
             )}
          end)

        for {session_type, {:error, reason}} <- results do
          FixAlchemy.SessionStatus.mark_down(connection_id, session_type, reason)
        end

        started = for {session_type, {:ok, pid}} <- results, do: {session_type, pid}

        case started do
          [] ->
            {:error,
             {:all_sessions_failed, for({type, {:error, reason}} <- results, do: {type, reason})}}

          [{_type, first_pid} | _rest] ->
            if List.keymember?(started, :trading, 0) do
              start_position_tracker(connection_id, config)
            end

            {:ok, first_pid}
        end
    end
  end

  @doc """
  Derive which FIX sessions a connection config defines.

  A session is configured when its full field group (host, port, and sender
  comp id) is present and non-blank. Any combination is valid: trading only,
  market data only, or both; an empty market data group means market data
  rides the trading session.
  """
  @spec configured_sessions(keyword()) :: [:trading | :md]
  def configured_sessions(config) do
    trading? =
      present?(config[:host]) and present?(config[:port]) and present?(config[:sender_comp_id])

    md? =
      present?(config[:host_md]) and present?(config[:port_md]) and
        present?(config[:sender_comp_id_md])

    Enum.filter([trading: trading?, md: md?], fn {_type, configured?} -> configured? end)
    |> Enum.map(&elem(&1, 0))
  end

  defp present?(nil), do: false
  defp present?(""), do: false
  defp present?(_value), do: true

  defp build_base_opts(connection_id, config) do
    base_opts =
      if Keyword.has_key?(config, :two_step_login) do
        value = Keyword.get(config, :two_step_login)
        config |> Keyword.delete(:two_step_login) |> Keyword.put(:user_on_login, not value)
      else
        config
      end

    base_opts =
      if Keyword.has_key?(base_opts, :fix_spec_path) do
        spec_file = Keyword.get(base_opts, :fix_spec_path)
        base_opts |> Keyword.delete(:fix_spec_path) |> Keyword.put(:spec_file, spec_file)
      else
        case Application.get_env(:fix_alchemy, :spec_file) do
          nil -> base_opts
          spec_file -> Keyword.put(base_opts, :spec_file, spec_file)
        end
      end

    base_opts
    |> Keyword.put(:connection_id, connection_id)
    |> Keyword.put(:pubsub_module, TradeAlchemy.PubSub)
    |> Keyword.put(:pubsub_topic, "position:#{connection_id}")
    |> Keyword.put(:handlers, [FixAlchemy.MarketData, FixAlchemy.Portfolio])
    |> Keyword.delete(:sender_comp_id_md)
    |> Keyword.delete(:host_md)
    |> Keyword.delete(:port_md)
  end

  defp session_opts(base_opts, :trading, _config) do
    Keyword.put(base_opts, :session_type, :trading)
  end

  defp session_opts(base_opts, :md, config) do
    base_opts
    |> Keyword.put(:session_type, :md)
    |> Keyword.put(:sender_comp_id, Keyword.get(config, :sender_comp_id_md))
    |> Keyword.put(:host, Keyword.get(config, :host_md))
    |> Keyword.put(:port, Keyword.get(config, :port_md))
  end

  defp start_session(registry_key, opts) do
    case Registry.lookup(FixAlchemy.Registry, registry_key) do
      [{pid, _}] when is_pid(pid) ->
        {:ok, pid}

      [] ->
        child_spec = {FixAlchemy.SessionSupervisor, opts}

        with {:ok, _supervisor} <-
               DynamicSupervisor.start_child(FixAlchemy.ClientSupervisor, child_spec) do
          case Registry.lookup(FixAlchemy.Registry, registry_key) do
            [{pid, _}] -> {:ok, pid}
            [] -> {:error, :client_not_started}
          end
        end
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
    Logger.debug("FixAlchemy: Stopping FIX sessions for connection: #{connection_id}")

    FixAlchemy.SessionSupervisor.stop(connection_id, :trading)
    FixAlchemy.SessionSupervisor.stop(connection_id, :md)

    case Registry.lookup(FixAlchemy.Registry, {connection_id, :position_tracker}) do
      [{pid, _}] ->
        DynamicSupervisor.terminate_child(FixAlchemy.ClientSupervisor, pid)

      [] ->
        :ok
    end

    FixAlchemy.SessionStatus.clear(connection_id)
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
    if order_params[:stop_loss] || order_params[:take_profit] do
      send_bracket_order(connection_id, order_params)
    else
      send_single_order(connection_id, order_params)
    end
  end

  @doc """
  Attach stop loss and/or take profit to an open position.
  """
  def attach_protection(connection_id, position, opts) do
    with_client(connection_id, fn pid ->
      case FixAlchemy.Client.attach_protection(pid, position, opts) do
        :ok -> {:ok, position}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  defp send_single_order(connection_id, order_params) do
    with_client(connection_id, fn pid ->
      order_id = "#{order_params.symbol}_#{DateTime.utc_now() |> DateTime.to_unix()}"

      result =
        FixAlchemy.Client.order(
          pid,
          order_params.symbol,
          order_params.quantity,
          order_params.side,
          account: order_params.account,
          order_id: order_id,
          order_type:
            FixAlchemy.Capabilities.order_type_code(order_params[:order_type] || :market),
          time_in_force: FixAlchemy.Capabilities.tif_code(order_params[:tif] || :gtc),
          price: order_params[:price],
          stop_price: order_params[:stop_price]
        )

      case result do
        :ok ->
          {:ok,
           %{
             order_id: order_id,
             status: :pending,
             filled_quantity: 0.0,
             average_fill_price: 0.0
           }}

        other ->
          other
      end
    end)
  end

  defp send_bracket_order(connection_id, order_params) do
    with_client(connection_id, fn pid ->
      result =
        FixAlchemy.Client.bracket_order(
          pid,
          order_params.symbol,
          order_params.quantity,
          order_params.side,
          entry_type: order_params[:order_type] || :market,
          price: order_params[:price],
          entry_stop: order_params[:stop_price],
          stop_loss: order_params[:stop_loss],
          take_profit: order_params[:take_profit],
          tif: order_params[:tif] || :gtc
        )

      case result do
        :ok ->
          {:ok, %{order_id: nil, status: :pending, filled_quantity: 0.0, average_fill_price: 0.0}}

        other ->
          other
      end
    end)
  end

  @doc """
  Trading capabilities derived from the connection's FIX specification.
  """
  def get_capabilities(connection_id) do
    with_client(connection_id, fn pid ->
      {:ok, FixAlchemy.Client.get_capabilities(pid)}
    end)
  end

  @doc """
  Working orders for the connection, normalized via `FixAlchemy.Orders`.
  """
  def get_orders(connection_id) do
    with_client(connection_id, fn _pid ->
      {:ok,
       FixAlchemy.Orders.summarize_all(FixAlchemy.Portfolio.get_orders(connection_id, :trading))}
    end)
  end

  @doc """
  Cancel a working order (35=F).
  """
  def cancel_order(connection_id, order_id) do
    with_client(connection_id, fn pid ->
      case FixAlchemy.Client.cancel_order(pid, order_id) do
        :ok -> {:ok, order_id}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  @doc """
  Amend a working order's price, stop price, or quantity (35=G).
  """
  def modify_order(connection_id, order_id, changes) do
    with_client(connection_id, fn pid ->
      case FixAlchemy.Client.modify_order(pid, order_id, changes) do
        :ok -> {:ok, order_id}
        {:error, reason} -> {:error, reason}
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

  @doc """
  Return per-session status for a connection.

  Combines process liveness with the last recorded `FixAlchemy.SessionStatus`
  transition, so a session that died keeps reporting why it went down.
  """
  def get_status(connection_id) do
    sessions =
      [:trading, :md]
      |> Enum.reduce(%{}, fn session_type, acc ->
        case session_status(connection_id, session_type) do
          nil -> acc
          status -> Map.put(acc, session_type, status)
        end
      end)

    if sessions == %{} do
      {:error, :not_found}
    else
      {:ok,
       %{
         sessions: sessions,
         alive: Enum.any?(sessions, fn {_type, status} -> status.alive end),
         logged_in: Enum.any?(sessions, fn {_type, status} -> status.state == :logged_in end)
       }}
    end
  end

  defp session_status(connection_id, session_type) do
    registered =
      case Registry.lookup(FixAlchemy.Registry, {connection_id, session_type}) do
        [{pid, _}] when is_pid(pid) -> Process.alive?(pid)
        [] -> false
      end

    stored = FixAlchemy.SessionStatus.get(connection_id, session_type)

    case {registered, stored} do
      {false, nil} ->
        nil

      {true, nil} ->
        %{state: :connected, error: nil, alive: true}

      {true, %{state: state, error: error}} ->
        %{state: state, error: error, alive: state != :down}

      {false, %{error: error}} ->
        %{state: :down, error: error, alive: false}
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

  @doc """
  Fetch historical candles via the connection's configured historical source.

  Callers pass the connection's `backend_config` as `opts[:config]`; the
  source chain is resolved through `FixAlchemy.HistoricalCandles.resolve/1`
  and tried in order until one succeeds.
  """
  def get_historical_candles(connection_id, symbol, opts) do
    config = Keyword.get(opts, :config, %{})
    opts = Keyword.put(opts, :connection_id, connection_id)

    case FixAlchemy.HistoricalCandles.resolve(config) do
      [] ->
        {:error, :not_supported}

      modules ->
        Enum.reduce_while(modules, {:error, :not_supported}, fn module, _last_error ->
          case module.fetch_candles(symbol, opts) do
            {:ok, candles} -> {:halt, {:ok, candles}}
            {:error, reason} -> {:cont, {:error, reason}}
          end
        end)
    end
  end

  defp with_client(connection_id, fun) do
    with_client(connection_id, :trading, fun)
  end

  defp with_client(connection_id, session_type, fun) do
    case Registry.lookup(FixAlchemy.Registry, {connection_id, session_type}) do
      [{pid, _}] when is_pid(pid) ->
        fun.(pid)

      [] when session_type == :md ->
        case Registry.lookup(FixAlchemy.Registry, {connection_id, :trading}) do
          [{pid, _}] when is_pid(pid) -> fun.(pid)
          [] -> {:error, :not_found}
        end

      [] ->
        case Registry.lookup(FixAlchemy.Registry, {connection_id, :md}) do
          [_entry] -> {:error, :no_trading_session}
          [] -> {:error, :not_found}
        end
    end
  end
end
