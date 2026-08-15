defmodule FixAlchemy.Backend do
  @moduledoc """
  Base for a platform trading backend over the FIX engine.

  `use FixAlchemy.Backend` gives a module the full backend API the
  platform calls — `connect/2`, `send_order/2`, `get_positions/1`, and the rest —
  plus the `__backend__/0` marker that makes it auto-discoverable. The baseline
  `:fix` backend is this module's defaults: generic connection fields, the plain
  `FixAlchemy.{Session,MarketData,Portfolio}.Plain` handlers, `FixAlchemy.Trading`
  as the order surface, and readiness on logon.

  A broker adapter overrides the callbacks with `@impl FixAlchemy.Backend`
  to change its config schema, handler set, readiness, trading surface, or the
  extras it starts per connection — the connection/dispatch plumbing is shared:

      defmodule MyBroker.TradingBackend do
        use FixAlchemy.Backend

        @impl FixAlchemy.Backend
        def backend_config, do: %{FixAlchemy.Backend.default_config() | id: :mybroker}

        @impl FixAlchemy.Backend
        def trading_module, do: MyBroker
      end
  """

  require Logger

  alias FixAlchemy.SessionConfig

  @doc "Config schema exposed to the platform for connection setup."
  @callback backend_config() :: map()

  @doc "Per-session subscriber modules supervised with each client."
  @callback handlers() :: [module()]

  @doc "Whether sessions defer readiness until the adapter calls `Client.ready/1`."
  @callback defer_ready?() :: boolean()

  @doc "The order-entry/read module used for this backend."
  @callback trading_module() :: module()

  @doc """
  The connection's positions as of now, with the account they sit in.

  Returns `%{positions: map(), account: map() | nil}`, and
  `%{positions: %{}, account: nil}` when nothing is running for the connection.

  The default answers from the session's portfolio, which prices nothing beyond
  what the venue reported. A backend that tracks quotes overrides this to price
  the positions at the moment of asking.
  """
  @callback position_snapshot(connection_id :: binary()) :: %{
              positions: map(),
              account: map() | nil
            }

  @doc "Start any per-connection extras once a trading session is up."
  @callback start_extras(connection_id :: binary(), config :: keyword()) :: any()

  @doc "Stop any per-connection extras on disconnect."
  @callback stop_extras(connection_id :: binary()) :: any()

  @doc "Fetch historical candles for a symbol (default: unsupported)."
  @callback get_historical_candles(
              connection_id :: binary(),
              symbol :: binary(),
              opts :: keyword()
            ) ::
              {:ok, [map()]} | {:error, term()}

  @doc """
  Decimal places a price may carry for an instrument.

  The default derives it from the security list's point size (FXCM's
  `fxcm_sym_point_size`). A venue that expresses precision differently overrides
  this with `@impl FixAlchemy.Backend`.
  """
  @callback get_instrument_precision(connection_id :: binary(), symbol :: binary()) ::
              {:ok, non_neg_integer()} | {:error, term()}

  @doc """
  Build what `config` needs before a session using it starts.

  Generates and caches the dictionaries `config` names. Repeat calls reuse what
  is already built.

  Returns `{:error, reason}` when a named dictionary cannot be built.
  """
  @spec prepare(keyword() | map()) :: :ok | {:error, term()}
  def prepare(config) do
    config
    |> normalize_config()
    |> put_dictionaries()
    |> FixAlchemy.Parser.init()

    :ok
  rescue
    error -> {:error, error}
  end

  @spec connect(module(), binary(), keyword()) :: {:ok, pid()} | {:error, term()}
  def connect(impl, connection_id, config) do
    case configured_sessions(config) do
      [] -> {:error, :no_session_configured}
      sessions -> connect_sessions(impl, connection_id, config, sessions)
    end
  end

  @doc """
  The sessions a connection config declares, in declaration order.

  Delegates to `FixAlchemy.SessionConfig.from_connection_config/1`: a config
  listing sessions under `:sessions` gets those; one carrying the flat
  `host`/`port`/`sender_comp_id` and `host_md`/`port_md`/`sender_comp_id_md`
  groups instead gets the sessions `:trading` and `:md` those groups describe.
  Sessions that are not fully configured are dropped, so an empty list means
  the config names no usable session.
  """
  @spec configured_sessions(keyword() | map()) :: [SessionConfig.t()]
  defdelegate configured_sessions(config), to: SessionConfig, as: :from_connection_config

  @spec disconnect(module(), binary()) :: :ok
  def disconnect(impl, connection_id) do
    Logger.debug("FixAlchemy: Stopping FIX sessions for connection: #{connection_id}")

    for name <- FixAlchemy.SessionDirectory.names(connection_id) do
      FixAlchemy.SessionSupervisor.stop(connection_id, name)
    end

    impl.stop_extras(connection_id)
    FixAlchemy.SessionStatus.clear(connection_id)
    :ok
  end

  def subscribe_market_data(impl, connection_id, symbols, _pubsub_module, _pubsub_topic) do
    trading = impl.trading_module()

    with_client(connection_id, :market_data, fn pid ->
      trading.subscribe_market_data(pid, symbols)
    end)
  end

  def unsubscribe_market_data(impl, connection_id, symbols) do
    trading = impl.trading_module()

    with_client(connection_id, :market_data, fn pid ->
      trading.unsubscribe_market_data(pid, symbols)
    end)
  end

  def send_order(impl, connection_id, order_params) do
    if order_params[:stop_loss] || order_params[:take_profit] do
      send_bracket_order(impl, connection_id, order_params)
    else
      send_single_order(impl, connection_id, order_params)
    end
  end

  defp send_single_order(impl, connection_id, order_params) do
    trading = impl.trading_module()

    with_client(connection_id, fn pid ->
      order_id = "#{order_params.symbol}_#{DateTime.utc_now() |> DateTime.to_unix()}"

      result =
        trading.order(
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
           %{order_id: order_id, status: :pending, filled_quantity: 0.0, average_fill_price: 0.0}}

        other ->
          other
      end
    end)
  end

  defp send_bracket_order(impl, connection_id, order_params) do
    trading = impl.trading_module()

    with_client(connection_id, fn pid ->
      result =
        trading.bracket_order(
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

  def attach_protection(impl, connection_id, position, opts) do
    trading = impl.trading_module()

    with_client(connection_id, fn pid ->
      case trading.attach_protection(pid, position, opts) do
        :ok -> {:ok, position}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  def get_capabilities(connection_id) do
    with_client(connection_id, fn pid -> {:ok, FixAlchemy.Client.get_capabilities(pid)} end)
  end

  def get_instrument_precision(impl, connection_id, symbol) do
    trading = impl.trading_module()

    with_client(connection_id, :market_data, fn pid ->
      case trading.get_instrument(pid, symbol) do
        %{point_size: point_size} when is_number(point_size) and point_size > 0 ->
          {:ok, round(-:math.log10(point_size))}

        _no_point_size ->
          {:error, :unknown_instrument}
      end
    end)
  end

  def get_orders(connection_id) do
    with_session(connection_id, :trading, fn name ->
      {:ok, FixAlchemy.Orders.summarize_all(FixAlchemy.Portfolio.get_orders(connection_id, name))}
    end)
  end

  @doc """
  The accounts the connection's trading session holds.

  Accounts come from the venue: whatever it named on the messages the session
  has received, in the order they were first seen. The `:account` a connection
  is configured with stands in while the venue has named none.
  """
  @spec list_accounts(binary()) :: {:ok, [binary()]} | {:error, term()}
  def list_accounts(connection_id) do
    with_portfolio(connection_id, fn name ->
      {:ok, FixAlchemy.Portfolio.list_accounts(connection_id, name)}
    end)
  end

  @doc "The account the connection's orders and account reads use."
  @spec get_active_account(binary()) :: {:ok, binary() | nil} | {:error, term()}
  def get_active_account(connection_id) do
    with_portfolio(connection_id, fn name ->
      {:ok, FixAlchemy.Portfolio.get_account(connection_id, name)}
    end)
  end

  @doc """
  Select the account the connection's orders and account reads use.

  `account` must be one of `list_accounts/1`; any other is rejected with
  `{:error, :unknown_account}`. An order naming its own `:account` still goes to
  that one.
  """
  @spec set_active_account(binary(), binary()) :: :ok | {:error, term()}
  def set_active_account(connection_id, account) do
    with_portfolio(connection_id, fn name ->
      FixAlchemy.Portfolio.set_active_account(connection_id, name, account)
    end)
  end

  defp with_portfolio(connection_id, fun) do
    with_session(connection_id, :trading, fn name ->
      case Registry.lookup(
             FixAlchemy.Registry,
             FixAlchemy.Portfolio.registry_key(connection_id, name)
           ) do
        [{pid, _}] when is_pid(pid) -> fun.(name)
        [] -> {:error, {:session_not_ready, name}}
      end
    end)
  end

  def cancel_order(impl, connection_id, order_id) do
    trading = impl.trading_module()

    with_client(connection_id, fn pid ->
      case trading.cancel_order(pid, order_id) do
        :ok -> {:ok, order_id}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  def modify_order(impl, connection_id, order_id, changes) do
    trading = impl.trading_module()

    with_client(connection_id, fn pid ->
      case trading.modify_order(pid, order_id, changes) do
        :ok -> {:ok, order_id}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  def close_position(impl, connection_id, position_id) do
    trading = impl.trading_module()
    with_client(connection_id, fn pid -> trading.close_position_by_id(pid, position_id, nil) end)
  end

  def close_all_for_instrument(impl, connection_id, symbol) do
    trading = impl.trading_module()
    with_client(connection_id, fn pid -> trading.close_all_for_symbol(pid, symbol) end)
  end

  def close_all_for_side(impl, connection_id, symbol, side) do
    trading = impl.trading_module()

    with_client(connection_id, fn pid -> trading.close_all_for_symbol(pid, symbol, side: side) end)
  end

  def get_account_info(impl, connection_id) do
    trading = impl.trading_module()
    with_client(connection_id, fn pid -> {:ok, trading.get_account_summary(pid)} end)
  end

  @doc false
  def position_snapshot(impl, connection_id) do
    %{
      positions: snapshot_positions(impl, connection_id),
      account: snapshot_account(impl, connection_id)
    }
  end

  defp snapshot_positions(impl, connection_id) do
    case get_positions(impl, connection_id) do
      {:ok, positions} when is_map(positions) -> positions
      {:ok, positions} when is_list(positions) -> Map.new(positions, &{position_key(&1), &1})
      _unavailable -> %{}
    end
  end

  defp snapshot_account(impl, connection_id) do
    case get_account_info(impl, connection_id) do
      {:ok, account} -> account
      _unavailable -> nil
    end
  end

  defp position_key(position) do
    Map.get(position, :position_id) || Map.get(position, :id) || Map.get(position, :symbol)
  end

  def get_positions(impl, connection_id) do
    trading = impl.trading_module()

    with_client(connection_id, fn pid ->
      transformed =
        pid
        |> trading.get_positions()
        |> Enum.map(fn {_id, pos} -> transform_position_to_platform(pos) end)

      {:ok, transformed}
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
      unrealized_pnl: parse_position_float(Map.get(pos, :unrealized_pl)),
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

  def request_collateral(impl, connection_id) do
    trading = impl.trading_module()
    with_client(connection_id, fn pid -> trading.request_collateral(pid) end)
  end

  def get_status(connection_id) do
    sessions =
      connection_id
      |> known_session_names()
      |> Enum.reduce(%{}, fn name, acc ->
        case session_status(connection_id, name) do
          nil -> acc
          status -> Map.put(acc, name, status)
        end
      end)

    if sessions == %{} do
      {:error, :not_found}
    else
      {:ok,
       %{
         sessions: sessions,
         alive: Enum.any?(sessions, fn {_name, status} -> status.alive end),
         logged_in: Enum.any?(sessions, fn {_name, status} -> status.state == :logged_in end)
       }}
    end
  end

  defp known_session_names(connection_id) do
    stored = connection_id |> FixAlchemy.SessionStatus.all() |> Map.keys()

    (FixAlchemy.SessionDirectory.names(connection_id) ++ stored)
    |> Enum.uniq()
    |> Enum.sort_by(&to_string/1)
  end

  defp session_status(connection_id, session_name) do
    registered =
      case Registry.lookup(FixAlchemy.Registry, {connection_id, session_name}) do
        [{pid, _}] when is_pid(pid) -> Process.alive?(pid)
        [] -> false
      end

    stored = FixAlchemy.SessionStatus.get(connection_id, session_name)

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

  def list_subscriptions(impl, connection_id) do
    trading = impl.trading_module()

    with_client(connection_id, :market_data, fn pid ->
      {:ok, %{market_data: trading.list_instruments(pid)}}
    end)
  end

  defp build_base_opts(impl, connection_id, config) do
    base_opts =
      if Keyword.has_key?(config, :two_step_login) do
        value = Keyword.get(config, :two_step_login)
        config |> Keyword.delete(:two_step_login) |> Keyword.put(:user_on_login, not value)
      else
        config
      end

    base_opts
    |> put_dictionaries()
    |> Keyword.put(:connection_id, connection_id)
    |> Keyword.put(:pubsub_module, pubsub_module())
    |> Keyword.put(:pubsub_topic, "position:#{connection_id}")
    |> Keyword.put(:defer_ready, impl.defer_ready?())
    |> Keyword.put(:handlers, impl.handlers())
    |> Keyword.drop([:sessions, :sender_comp_id_md, :host_md, :port_md])
  end

  defp normalize_config(config) when is_list(config), do: config

  defp normalize_config(config) when is_map(config) do
    Enum.map(config, fn
      {key, value} when is_atom(key) -> {key, value}
      {key, value} when is_binary(key) -> {String.to_existing_atom(key), value}
    end)
  rescue
    ArgumentError -> []
  end

  defp put_dictionaries(opts) do
    opts
    |> put_dictionary(:fix_spec_path, :spec_file)
    |> put_dictionary(:app_spec_path, :app_spec_file)
  end

  defp put_dictionary(opts, config_field, option) do
    if Keyword.has_key?(opts, config_field) do
      path = Keyword.get(opts, config_field)
      opts |> Keyword.delete(config_field) |> Keyword.put(option, path)
    else
      opts
    end
  end

  defp pubsub_module, do: FixAlchemy.PubSub.server()

  defp connect_sessions(impl, connection_id, config, sessions) do
    FixAlchemy.SessionStatus.clear(connection_id)
    enable_message_log(connection_id, config)

    results = start_sessions(impl, connection_id, config, sessions)
    mark_failed(connection_id, results)

    case for {session, {:ok, pid}} <- results, do: {session, pid} do
      [] -> {:error, {:all_sessions_failed, failures(results)}}
      started -> started_connection(impl, connection_id, config, started)
    end
  end

  defp enable_message_log(connection_id, config) do
    if Keyword.get(config, :message_log, false) do
      FixAlchemy.MessageLog.enable(connection_id)
    end

    :ok
  end

  defp start_sessions(impl, connection_id, config, sessions) do
    base_opts = build_base_opts(impl, connection_id, config)

    Enum.map(sessions, fn session ->
      FixAlchemy.SessionStatus.put(connection_id, session.name, :connecting)

      opts = SessionConfig.session_opts(session, base_opts)
      {session, start_session({connection_id, session.name}, opts)}
    end)
  end

  defp mark_failed(connection_id, results) do
    for {session, {:error, reason}} <- results do
      FixAlchemy.SessionStatus.mark_down(connection_id, session.name, reason)
    end

    :ok
  end

  defp failures(results),
    do: for({session, {:error, reason}} <- results, do: {session.name, reason})

  defp started_connection(impl, connection_id, config, [{_session, first_pid} | _rest] = started) do
    case Enum.find(started, fn {session, _pid} -> SessionConfig.serves?(session, :trading) end) do
      {session, _pid} ->
        impl.start_extras(connection_id, Keyword.put(config, :session_name, session.name))

      nil ->
        :ok
    end

    {:ok, first_pid}
  end

  defp start_session(registry_key, opts) do
    case Registry.lookup(FixAlchemy.Registry, registry_key) do
      [{pid, _}] when is_pid(pid) -> {:ok, pid}
      [] -> start_session_supervisor(registry_key, opts)
    end
  end

  defp start_session_supervisor(registry_key, opts) do
    child_spec = {FixAlchemy.SessionSupervisor, opts}

    with {:ok, _supervisor} <-
           DynamicSupervisor.start_child(FixAlchemy.ClientSupervisor, child_spec) do
      registered_client(registry_key)
    end
  end

  defp registered_client(registry_key) do
    case Registry.lookup(FixAlchemy.Registry, registry_key) do
      [{pid, _}] -> {:ok, pid}
      [] -> {:error, :client_not_started}
    end
  end

  @doc """
  Run `fun` with the client of the session serving `role`.

  The role is resolved through `FixAlchemy.SessionDirectory`, so a connection
  whose sessions are named anything at all is reached by what its sessions are
  for. `with_client/2` uses the `:trading` role.

  Returns `{:error, :not_found}` when the connection runs no session,
  `{:error, {:no_session_for_role, role}}` when none serves the role, and
  `{:error, {:session_not_ready, name}}` when the session that does has no live
  client.
  """
  @spec with_client(binary(), (pid() -> result)) :: result | {:error, term()} when result: term()
  def with_client(connection_id, fun), do: with_client(connection_id, :trading, fun)

  @spec with_client(binary(), SessionConfig.role(), (pid() -> result)) ::
          result | {:error, term()}
        when result: term()
  def with_client(connection_id, role, fun) do
    with_session(connection_id, role, fn name ->
      case Registry.lookup(FixAlchemy.Registry, {connection_id, name}) do
        [{pid, _}] when is_pid(pid) -> fun.(pid)
        [] -> {:error, {:session_not_ready, name}}
      end
    end)
  end

  @doc """
  Run `fun` with the name of the session serving `role`.

  Resolves as `with_client/3` does, for callers addressing a session's
  subscriber processes rather than its client.
  """
  @spec with_session(binary(), SessionConfig.role(), (SessionConfig.name() -> result)) ::
          result | {:error, term()}
        when result: term()
  def with_session(connection_id, role, fun) do
    case FixAlchemy.SessionDirectory.resolve(connection_id, role) do
      {:ok, name} ->
        fun.(name)

      :error ->
        case FixAlchemy.SessionDirectory.names(connection_id) do
          [] -> {:error, :not_found}
          _running -> {:error, {:no_session_for_role, role}}
        end
    end
  end

  @doc "The baseline `:fix` backend config schema."
  @spec default_config() :: map()
  def default_config do
    %{
      id: :fix,
      name: "FIX Protocol",
      fields: default_fields(),
      groups: default_groups(),
      sessions: default_session_group()
    }
  end

  @doc """
  The sections a connection form lays its shared fields out in, in order.

  Every field of `default_fields/0` carries the `:group` it belongs to.
  """
  @spec default_groups() :: [map()]
  def default_groups do
    [
      %{id: :transport, label: "Transport", description: "Where the venue is reached"},
      %{id: :identity, label: "Identity", description: "Who the connection says it is"},
      %{id: :dictionary, label: "Dictionary", description: "The dialect messages are built in"},
      %{id: :options, label: "Options", description: "Behaviour of every session"},
      %{
        id: :historical,
        label: "Historical Data",
        description: "Where chart history is fetched from"
      }
    ]
  end

  @doc """
  The repeatable session group of a connection form.

  Each row is one FIX session: the fields it always carries, plus whichever
  shared settings it overrides. The overridable settings are not listed here —
  a form derives them from the backend's own `:fields`, taking every one that
  does not declare `overridable: false`, so a backend adding a shared field
  makes it overridable by the same act.
  """
  @spec default_session_group() :: map()
  def default_session_group do
    %{
      name: :sessions,
      label: "Sessions",
      description:
        "One row per FIX session. A session carries its own SenderCompID, inherits every other shared setting, and overrides only the ones it names.",
      fields: [
        %{
          name: :name,
          type: :string,
          label: "Name",
          required: true,
          description: "Identifies the session within this connection, e.g. order, quote, ops"
        },
        %{
          name: :sender_comp_id,
          type: :string,
          label: "Sender Comp ID",
          required: true,
          description:
            "FIX SenderCompID (49) for this session. Every session needs its own — a venue rejects two sessions logging on under the same one."
        },
        %{
          name: :roles,
          type: :multi_select,
          label: "Roles",
          required: false,
          default: ["trading"],
          options: role_options(),
          description:
            "What the session is for. A connection with no market data session uses its trading session for market data."
        }
      ]
    }
  end

  @doc "The generic connection fields shared by every FIX backend."
  @spec default_fields() :: [map()]
  def default_fields do
    [
      %{
        name: :host,
        type: :string,
        group: :transport,
        label: "Host",
        required: false,
        description: "FIX server hostname, shared by every session that does not override it"
      },
      %{
        name: :port,
        type: :integer,
        group: :transport,
        label: "Port",
        required: false,
        description: "FIX server port, shared by every session that does not override it"
      },
      %{
        name: :tls,
        type: :boolean,
        group: :transport,
        label: "TLS",
        required: false,
        default: false,
        description: "Connect over TLS (verifies the server against the OS trust store)"
      },
      %{
        name: :target_comp_id,
        type: :string,
        group: :identity,
        label: "Target Comp ID",
        required: false,
        description: "FIX TargetCompID (56)"
      },
      %{
        name: :sender_sub_id,
        type: :string,
        group: :identity,
        label: "Sender Sub ID",
        required: false,
        description: "FIX SenderSubID (50), sent on every message when set"
      },
      %{
        name: :historical_source,
        type: :select,
        group: :historical,
        overridable: false,
        label: "Historical Candles",
        required: false,
        options: [],
        description: "Source for chart history; FIX itself carries no historical data"
      },
      %{
        name: :historical_module,
        type: :string,
        group: :historical,
        overridable: false,
        label: "Historical Module",
        required: false,
        description: "Module implementing the historical-source behaviour, when source is Custom"
      },
      %{
        name: :target_sub_id,
        type: :string,
        group: :identity,
        label: "Target Sub ID",
        required: false,
        description: "FIX TargetSubID (57)"
      },
      %{
        name: :username,
        type: :string,
        group: :identity,
        label: "Username",
        required: false,
        description: "FIX Username (553); leave empty when the venue does not use one"
      },
      %{name: :password, type: :password, group: :identity, label: "Password", required: false},
      %{
        name: :account,
        type: :string,
        group: :identity,
        label: "Default Account (tag 1)",
        required: false,
        description:
          "The account to trade while the venue reports none. A venue that reports its accounts supplies the list to choose from, and this is ignored. Orders wait until an account is known either way."
      },
      %{
        name: :fix_version,
        type: :select,
        group: :dictionary,
        label: "FIX Version",
        required: false,
        options: [
          %{label: "From the dictionary", value: ""},
          %{label: "FIX.4.0", value: "FIX.4.0"},
          %{label: "FIX.4.1", value: "FIX.4.1"},
          %{label: "FIX.4.2", value: "FIX.4.2"},
          %{label: "FIX.4.3", value: "FIX.4.3"},
          %{label: "FIX.4.4", value: "FIX.4.4"},
          %{label: "FIXT.1.1 (FIX 5.0 and later)", value: "FIXT.1.1"}
        ],
        description:
          "BeginString (8) sent on every message. Left unset, the dictionary's own version is sent; set this only to override a dictionary that disagrees with the venue."
      },
      %{
        name: :default_appl_ver_id,
        type: :select,
        group: :dictionary,
        label: "Default ApplVerID",
        required: false,
        options: [
          %{label: "None", value: ""},
          %{label: "FIX.5.0", value: "7"},
          %{label: "FIX.5.0SP1", value: "8"},
          %{label: "FIX.5.0SP2", value: "9"}
        ],
        description:
          "DefaultApplVerID (1137), sent on Logon only when the BeginString is FIXT.1.1. A versioned session leaves this unset."
      },
      %{
        name: :fix_spec_path,
        type: :string,
        group: :dictionary,
        label: "FIX Spec Path",
        required: false,
        description:
          "Path to the venue's FIX XML dictionary. Use the application dictionary for the session's version (FIX44.xml for a FIX.4.4 session), not the FIXT transport dictionary."
      },
      %{
        name: :app_spec_path,
        type: :string,
        group: :dictionary,
        label: "Application Spec Path",
        required: false,
        description:
          "Path to the application dictionary XML (FIX50SP2.xml and its siblings), required when the FIX version is FIXT.1.1, whose transport dictionary defines the session layer only."
      },
      %{
        name: :heartbeat_interval,
        type: :integer,
        group: :options,
        label: "Heartbeat Interval (sec)",
        required: false,
        default: 30
      },
      %{
        name: :sequence_recovery,
        type: :boolean,
        group: :options,
        label: "Sequence Recovery",
        required: false,
        default: false,
        description:
          "Track inbound MsgSeqNum, request resends on gaps, and replay sent messages on request. Leave off when the session resets sequence numbers on every logon."
      },
      %{
        name: :two_step_login,
        type: :boolean,
        group: :options,
        label: "Two-Step Login",
        required: false,
        default: false,
        description: "Send credentials in login message"
      },
      %{
        name: :message_log,
        type: :boolean,
        group: :options,
        label: "Record Messages",
        required: false,
        default: false,
        overridable: false,
        description:
          "Keep the last #{FixAlchemy.MessageLog.limit()} raw messages sent and received, for inspection while diagnosing a session"
      }
    ]
  end

  @doc """
  The shared settings of `fields` a session may override, in declaration order.

  Every field is overridable unless it declares `overridable: false`, which a
  backend uses for a setting that belongs to the connection as a whole rather
  than to any one session.
  """
  @spec overridable_fields([map()]) :: [map()]
  def overridable_fields(fields) do
    Enum.filter(fields, &Map.get(&1, :overridable, true))
  end

  defp role_options do
    [
      %{label: "Trading", value: "trading"},
      %{label: "Market data", value: "market_data"},
      %{label: "Drop copy", value: "drop_copy"},
      %{label: "Ops", value: "ops"},
      %{label: "Back office", value: "back_office"}
    ]
  end

  defmacro __using__(_opts) do
    quote do
      @behaviour FixAlchemy.Backend

      @doc false
      def __backend__, do: true

      def connect(connection_id, config),
        do: FixAlchemy.Backend.connect(__MODULE__, connection_id, config)

      def disconnect(connection_id),
        do: FixAlchemy.Backend.disconnect(__MODULE__, connection_id)

      defdelegate configured_sessions(config), to: FixAlchemy.Backend

      def subscribe_market_data(connection_id, symbols, pubsub_module, pubsub_topic),
        do:
          FixAlchemy.Backend.subscribe_market_data(
            __MODULE__,
            connection_id,
            symbols,
            pubsub_module,
            pubsub_topic
          )

      def unsubscribe_market_data(connection_id, symbols),
        do: FixAlchemy.Backend.unsubscribe_market_data(__MODULE__, connection_id, symbols)

      def list_accounts(connection_id), do: FixAlchemy.Backend.list_accounts(connection_id)

      def get_active_account(connection_id),
        do: FixAlchemy.Backend.get_active_account(connection_id)

      def set_active_account(connection_id, account),
        do: FixAlchemy.Backend.set_active_account(connection_id, account)

      def send_order(connection_id, order_params),
        do: FixAlchemy.Backend.send_order(__MODULE__, connection_id, order_params)

      def attach_protection(connection_id, position, opts),
        do: FixAlchemy.Backend.attach_protection(__MODULE__, connection_id, position, opts)

      def get_capabilities(connection_id),
        do: FixAlchemy.Backend.get_capabilities(connection_id)

      def get_orders(connection_id), do: FixAlchemy.Backend.get_orders(connection_id)

      def cancel_order(connection_id, order_id),
        do: FixAlchemy.Backend.cancel_order(__MODULE__, connection_id, order_id)

      def modify_order(connection_id, order_id, changes),
        do: FixAlchemy.Backend.modify_order(__MODULE__, connection_id, order_id, changes)

      def close_position(connection_id, position_id),
        do: FixAlchemy.Backend.close_position(__MODULE__, connection_id, position_id)

      def close_all_for_instrument(connection_id, symbol),
        do: FixAlchemy.Backend.close_all_for_instrument(__MODULE__, connection_id, symbol)

      def close_all_for_side(connection_id, symbol, side),
        do: FixAlchemy.Backend.close_all_for_side(__MODULE__, connection_id, symbol, side)

      def get_account_info(connection_id),
        do: FixAlchemy.Backend.get_account_info(__MODULE__, connection_id)

      def get_positions(connection_id),
        do: FixAlchemy.Backend.get_positions(__MODULE__, connection_id)

      @impl FixAlchemy.Backend
      def position_snapshot(connection_id),
        do: FixAlchemy.Backend.position_snapshot(__MODULE__, connection_id)

      def request_collateral(connection_id),
        do: FixAlchemy.Backend.request_collateral(__MODULE__, connection_id)

      def get_status(connection_id), do: FixAlchemy.Backend.get_status(connection_id)

      def list_subscriptions(connection_id),
        do: FixAlchemy.Backend.list_subscriptions(__MODULE__, connection_id)

      def get_trade_history(_connection_id, _opts \\ []), do: {:ok, []}

      @impl FixAlchemy.Backend
      def backend_config, do: FixAlchemy.Backend.default_config()

      @impl FixAlchemy.Backend
      def handlers,
        do: [FixAlchemy.Session.Plain, FixAlchemy.MarketData.Plain, FixAlchemy.Portfolio.Plain]

      @impl FixAlchemy.Backend
      def defer_ready?, do: false

      @impl FixAlchemy.Backend
      def trading_module, do: FixAlchemy.Trading

      @impl FixAlchemy.Backend
      def start_extras(_connection_id, _config), do: :ok

      @impl FixAlchemy.Backend
      def stop_extras(_connection_id), do: :ok

      @impl FixAlchemy.Backend
      def get_historical_candles(_connection_id, _symbol, _opts), do: {:error, :not_supported}

      @impl FixAlchemy.Backend
      def get_instrument_precision(connection_id, symbol),
        do: FixAlchemy.Backend.get_instrument_precision(__MODULE__, connection_id, symbol)

      def prepare(_connection_id, config), do: FixAlchemy.Backend.prepare(config)

      defoverridable FixAlchemy.Backend
    end
  end
end
