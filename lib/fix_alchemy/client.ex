defmodule FixAlchemy.Client do
  @moduledoc """
  GenServer-based FIX protocol session client — the initiator side.

  Dials a venue, sends the Logon, and reconnects with backoff when the
  connection drops. Everything the session protocol does once bytes are flowing
  — framing, sequence numbers, heartbeats, resends, delivery to subscribers —
  belongs to `FixAlchemy.Engine`, which this client owns and drives.
  `FixAlchemy.Server.Session` drives the same engine from the acceptor side.

  The engine handles the universal session protocol itself — heartbeats,
  TestRequest, reject, resend/sequence-reset — and reports the Logon, the
  Logout, and any fatal condition back here. Every other inbound message is routed to
  subscribers through a keyed pub/sub bus (`FixAlchemy.Dispatch`): a process
  subscribes to a message type — for all messages of that type, for those where
  a tag equals a value, or those where a tag satisfies a predicate — and
  receives `{:fix, type, raw, meta}` for each match. Field decoding happens in
  the subscriber, at the point of use, off the socket loop; `meta.fields`
  carries the one framing-level field split the bus already performed for
  routing.

  Start sessions through `FixAlchemy.SessionSupervisor`, which supervises this
  client alongside the subscriber processes an adapter supplies.

  ## Examples

      {:ok, _sup} = FixAlchemy.SessionSupervisor.start_link(
        connection_id: "demo",
        host: "fix.example.com",
        port: 9043,
        username: "demo_user",
        sender_comp_id: "CLIENT1",
        target_comp_id: "SERVER"
      )

      [{client, _}] = Registry.lookup(FixAlchemy.Registry, {"demo", :trading})
      FixAlchemy.Client.subscribe(client, self(), "W", "EUR/USD")
  """

  use GenServer
  require Logger

  alias FixAlchemy.Engine
  alias FixAlchemy.Parser
  alias FixAlchemy.SessionStatus
  alias FixAlchemy.Transport

  @max_reconnect_attempts 5
  @max_reconnect_delay_ms 30_000

  @derive {Inspect, except: [:password]}
  @enforce_keys [:host, :port]
  defstruct [
    :connection_id,
    :session_name,
    :host,
    :port,
    :username,
    :password,
    :engine,
    connect_timeout: 10_000,
    reset_seq_number: "Y",
    user_on_login: false,
    tls: false,
    tls_opts: [],
    default_appl_ver_id: nil,
    defer_ready: false,
    reconnect_attempts: 0
  ]

  @type t :: %__MODULE__{}

  @doc """
  Start a FIX client session.

  ## Options

    * `:connection_id` - Unique connection identifier (required)
    * `:host` - Server hostname (required)
    * `:port` - Server port (required)
    * `:username` - FIX Username (553), optional; sent only when set
    * `:sender_comp_id` - Sender component ID (required)
    * `:target_comp_id` - Target component ID (required)
    * `:password` - FIX password (optional)
    * `:sender_sub_id` - SenderSubID (50), sent when set
    * `:target_sub_id` - TargetSubID (57), sent when set
    * `:fix_version` - BeginString; defaults to the one the dictionary declares
    * `:heartbeat_interval` - Heartbeat interval in seconds (default: 30)
    * `:reset_seq_number` - Reset sequence on login (default: "Y")
    * `:user_on_login` - Send username/password in logon message (default: false)
    * `:validate_checksum` - Drop inbound messages with bad checksums (default: false)
    * `:validate_inbound` - Check every inbound message against the dictionary
      and Reject a bad one (default: false)
    * `:sequence_recovery` - Track inbound MsgSeqNum, request resends on gaps,
      answer inbound ResendRequests, and honour SequenceReset (default: false)
    * `:message_store` - `FixAlchemy.MessageStore` implementation used to replay
      sent messages (default: `FixAlchemy.MessageStore.Memory`)
    * `:message_store_opts` - Options passed to the store's `new/1`
    * `:routing_keys` - Map of message type to routing tag, merged over the
      dispatch defaults (default: `%{}`)
    * `:tls` - Connect over TLS (default: false)
    * `:tls_opts` - Extra `:ssl.tls_client_option()` entries merged over the
      defaults (verify_peer against the OS trust store, SNI from `:host`)
    * `:process_name` - Name used as Logger source metadata (default: "")
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    connection_id = Keyword.fetch!(opts, :connection_id)
    session_name = Keyword.get(opts, :session_name, :trading)
    name = {:via, Registry, {FixAlchemy.Registry, {connection_id, session_name}}}
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Stop a FIX session, including its subscriber processes.

  Sends a Logout (35=5) before closing when the session is logged in.

  Given a connection id, the session serving `:trading` is the one stopped.
  """
  @spec stop(GenServer.server() | binary()) :: :ok
  def stop(connection_id) when is_binary(connection_id) do
    case FixAlchemy.SessionDirectory.resolve(connection_id, :trading) do
      {:ok, session_name} -> FixAlchemy.SessionSupervisor.stop(connection_id, session_name)
      :error -> :ok
    end
  end

  def stop(pid) when is_pid(pid) do
    {connection_id, session_name} = session_key(pid)
    FixAlchemy.SessionSupervisor.stop(connection_id, session_name)
  end

  @doc """
  Subscribe `subscriber` to a message type on this session.

    * `subscribe(conn, pid, type)` — every message of that type
    * `subscribe(conn, pid, type, value)` — where the routing tag equals `value`
    * `subscribe(conn, pid, type, :all, tag: t, where: fun)` — where `fun.(value)`

  The subscriber receives `{:fix, type, raw, meta}` for each match, where `meta`
  is `%{connection_id, session_name, client, fields}`. Subscriptions are pruned
  automatically when the subscriber exits.
  """
  @spec subscribe(GenServer.server(), pid(), binary(), binary() | :all, keyword()) :: :ok
  def subscribe(conn, subscriber, type, value \\ :all, opts \\ []) do
    GenServer.cast(conn, {:subscribe, subscriber, type, value, opts})
  end

  @doc "Remove every subscription held by `subscriber` on this session."
  @spec unsubscribe(GenServer.server(), pid()) :: :ok
  def unsubscribe(conn, subscriber) do
    GenServer.cast(conn, {:unsubscribe, subscriber})
  end

  @doc """
  Send a FIX message built from `{msg_type, fields}`.

  ## Examples

      FixAlchemy.Client.send_custom_message(conn, {"D", [{55, "EUR/USD"}, {54, "1"}]})
  """
  @spec send_custom_message(GenServer.server(), {binary(), list()}) :: :ok
  def send_custom_message(conn, {type, fields}) do
    GenServer.cast(conn, {:send_message, type, fields})
  end

  @doc """
  Register a message, keyed by `key`, that the engine sends each time the session becomes ready.

  Never sent before the session is ready (see `ready/1`), and re-sent after a
  reconnect. Re-registering the same `key` replaces the message; remove it with
  `cancel_logon_send/2`.
  """
  @spec register_logon_send(GenServer.server(), term(), {binary(), list()}) :: :ok
  def register_logon_send(conn, key, {type, fields}) do
    GenServer.cast(conn, {:register_logon_send, key, {type, fields}})
  end

  @doc "Stop re-sending the logon message registered under `key`."
  @spec cancel_logon_send(GenServer.server(), term()) :: :ok
  def cancel_logon_send(conn, key) do
    GenServer.cast(conn, {:cancel_logon_send, key})
  end

  @doc """
  Mark that the session has reached `milestone`, flushing anything waiting on it.

  Milestones name points in a broker's login flow — `:ready` on FIX logon by
  default, plus adapter-defined ones such as `:account`. Reaching `:ready`
  flushes `register_logon_send/3` messages; reaching any milestone flushes the
  `send_when/3` messages queued for it.
  """
  @spec reach(GenServer.server(), atom()) :: :ok
  def reach(conn, milestone) do
    GenServer.cast(conn, {:reach, milestone})
  end

  @doc "Whether the session has reached `milestone`."
  @spec milestone_reached?(GenServer.server(), atom()) :: boolean()
  def milestone_reached?(conn, milestone) do
    GenServer.call(conn, {:milestone_reached?, milestone})
  end

  @doc "Send `message` once the session reaches `milestone` (immediately if already reached)."
  @spec send_when(GenServer.server(), atom(), {binary(), list()}) :: :ok
  def send_when(conn, milestone, {type, fields}) do
    GenServer.cast(conn, {:send_when, milestone, {type, fields}})
  end

  @doc "Mark the session ready for business messages; equivalent to `reach(conn, :ready)`."
  @spec ready(GenServer.server()) :: :ok
  def ready(conn) do
    reach(conn, :ready)
  end

  @spec get_capabilities(GenServer.server()) :: FixAlchemy.Capabilities.t()
  def get_capabilities(conn) do
    GenServer.call(conn, :get_capabilities)
  end

  @spec session_key(GenServer.server()) :: {binary(), FixAlchemy.SessionConfig.name()}
  def session_key(conn), do: GenServer.call(conn, :session_key)

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)

    {spec_name, spec_modules} = Parser.init(opts)
    engine_opts = Keyword.merge(opts, spec_name: spec_name, spec_modules: spec_modules)

    state = %__MODULE__{
      connection_id: Keyword.get(opts, :connection_id),
      session_name: Keyword.get(opts, :session_name, :trading),
      host: opts |> Keyword.fetch!(:host) |> to_charlist(),
      port: Keyword.fetch!(opts, :port),
      username: Keyword.get(opts, :username),
      password: Keyword.get(opts, :password),
      connect_timeout: Keyword.get(opts, :connect_timeout, 10_000),
      reset_seq_number: Keyword.get(opts, :reset_seq_number, "Y"),
      user_on_login: Keyword.get(opts, :user_on_login, false),
      tls: Keyword.get(opts, :tls, false),
      tls_opts: Keyword.get(opts, :tls_opts, []),
      default_appl_ver_id: Keyword.get(opts, :default_appl_ver_id),
      defer_ready: Keyword.get(opts, :defer_ready, false),
      engine: Engine.new(engine_opts)
    }

    {:ok, state, {:continue, :connect}}
  end

  @impl true
  def handle_continue(:connect, state) do
    attempt_connect(state)
  end

  @impl true
  def terminate(reason, state) do
    if state.engine.socket do
      if Engine.logged_in?(state.engine) do
        Engine.send_message(state.engine, "5", [])
      end

      Engine.close(state.engine)
    end

    SessionStatus.mark_down(state.connection_id, state.session_name, reason)
    :ok
  end

  @impl true
  def handle_info(:connect, state) do
    attempt_connect(state)
  end

  @impl true
  def handle_info({:connect_result, result}, state) do
    if state.engine.socket do
      {:noreply, state}
    else
      apply_connect_result(result, state)
    end
  end

  @impl true
  def handle_info(:login, %{user_on_login: false} = state) do
    Logger.info("Logging in", source: process_name(state))
    {:noreply, send_message(state, "A", logon_fields(state))}
  end

  @impl true
  def handle_info(:login, %{user_on_login: true} = state) do
    Logger.info("Logging in with credentials", source: process_name(state))

    fields = logon_fields(state) ++ [{553, state.username}, {554, state.password}]

    {:noreply, send_message(state, "A", fields)}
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
    {engine, actions} = Engine.check_liveness(state.engine)

    case apply_actions(%{state | engine: engine}, actions) do
      {:ok, state} -> {:noreply, update_engine(state, &Engine.schedule_liveness/1)}
      {:disconnect, state, reason} -> begin_reconnect(state, reason)
    end
  end

  @impl true
  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    {:noreply, update_engine(state, &Engine.subscriber_down(&1, ref, pid))}
  end

  @impl true
  def handle_info(_info, state) do
    {:noreply, state}
  end

  @impl true
  def handle_cast({:subscribe, subscriber, type, value, opts}, state) do
    {:noreply, update_engine(state, &Engine.subscribe(&1, subscriber, type, value, opts))}
  end

  @impl true
  def handle_cast({:unsubscribe, subscriber}, state) do
    {:noreply, update_engine(state, &Engine.unsubscribe(&1, subscriber))}
  end

  @impl true
  def handle_cast({:send_message, type, fields}, state) do
    {:noreply, send_message(state, type, fields)}
  end

  @impl true
  def handle_cast({:register_logon_send, key, {type, fields}}, state) do
    {:noreply, update_engine(state, &Engine.register_logon_send(&1, key, {type, fields}))}
  end

  @impl true
  def handle_cast({:cancel_logon_send, key}, state) do
    {:noreply, update_engine(state, &Engine.cancel_logon_send(&1, key))}
  end

  @impl true
  def handle_cast({:reach, milestone}, state) do
    {:noreply, reach_milestone(state, milestone)}
  end

  @impl true
  def handle_cast({:send_when, milestone, {type, fields}}, state) do
    {:noreply, update_engine(state, &Engine.send_when(&1, milestone, {type, fields}))}
  end

  @impl true
  def handle_call({:milestone_reached?, milestone}, _from, state) do
    {:reply, Engine.milestone_reached?(state.engine, milestone), state}
  end

  @impl true
  def handle_call(:get_capabilities, _from, state) do
    [fields_module, _groups_module, messages_module | _rest] = state.engine.config.spec_modules
    {:reply, FixAlchemy.Capabilities.from_spec(fields_module, messages_module), state}
  end

  @impl true
  def handle_call(:session_key, _from, state) do
    {:reply, {state.connection_id, state.session_name}, state}
  end

  defp handle_socket_data(data, state) do
    {engine, actions} = Engine.receive_data(state.engine, data)

    case apply_actions(%{state | engine: engine}, actions) do
      {:ok, state} ->
        Engine.activate_once(state.engine)
        {:noreply, state}

      {:disconnect, state, reason} ->
        begin_reconnect(state, reason)
    end
  end

  defp apply_actions(state, actions) do
    Enum.reduce_while(actions, {:ok, state}, fn action, {:ok, state} ->
      case apply_action(action, state) do
        {:ok, state} -> {:cont, {:ok, state}}
        stop -> {:halt, stop}
      end
    end)
  end

  defp apply_action({:logon, _raw}, state) do
    Logger.info("Logon accepted", source: process_name(state))

    state = %{state | reconnect_attempts: 0}

    if state.defer_ready do
      {:ok, state}
    else
      {:ok, reach_milestone(state, :ready)}
    end
  end

  defp apply_action({:logout, raw}, state) do
    text = raw |> decode(state) |> Map.get(:text)

    reason =
      if Engine.logged_in?(state.engine) do
        "Server logged out#{if text, do: ": #{text}"}"
      else
        "Logon rejected#{if text, do: ": #{text}"}"
      end

    Logger.error("Logout received: #{reason}", source: process_name(state))
    SessionStatus.mark_down(state.connection_id, state.session_name, reason)

    {:ok, update_engine(state, &Engine.mark_logged_out/1)}
  end

  defp apply_action({:disconnect, reason}, state) do
    Logger.error("Disconnecting after session failure: #{inspect(reason)}",
      source: process_name(state)
    )

    {:disconnect, state, reason}
  end

  defp reach_milestone(state, :ready) do
    SessionStatus.put(state.connection_id, state.session_name, :logged_in)
    update_engine(state, &Engine.reach_milestone(&1, :ready))
  end

  defp reach_milestone(state, milestone) do
    update_engine(state, &Engine.reach_milestone(&1, milestone))
  end

  defp send_message(state, msg_type, fields) do
    %{state | engine: Engine.send_message(state.engine, msg_type, fields)}
  end

  defp update_engine(state, fun), do: %{state | engine: fun.(state.engine)}

  defp process_name(state), do: state.engine.config.process_name

  defp decode(raw_msg, state), do: Parser.process_message(raw_msg, state.engine.config.spec_name)

  defp logon_fields(state) do
    [
      {98, 0},
      {108, state.engine.config.heartbeat_interval},
      {141, state.reset_seq_number}
    ] ++ default_appl_ver_id_field(state) ++ Engine.next_expected_field(state.engine)
  end

  defp default_appl_ver_id_field(state) do
    case {state.engine.config.fix_version, state.default_appl_ver_id} do
      {"FIXT" <> _rest, nil} -> [{1137, "9"}]
      {"FIXT" <> _rest, appl_ver_id} -> [{1137, appl_ver_id}]
      _versioned_session -> []
    end
  end

  defp handle_socket_closed(state) do
    Logger.error("Connection closed", source: process_name(state))
    begin_reconnect(clear_socket(state), :tcp_closed)
  end

  defp handle_socket_error(reason, state) do
    Logger.error("Transport error: #{inspect(reason)}", source: process_name(state))
    begin_reconnect(clear_socket(state), {:tcp_error, reason})
  end

  defp clear_socket(state), do: update_engine(state, &%{&1 | socket: nil})

  defp attempt_connect(state) do
    client = self()

    spawn(fn ->
      result =
        with {:ok, socket} <- transport_connect(state),
             :ok <- Transport.controlling_process(transport(state), socket, client) do
          {:ok, socket}
        end

      send(client, {:connect_result, result})
    end)

    {:noreply, state}
  end

  defp apply_connect_result({:ok, socket}, state) do
    Logger.info("TCP connected to #{state.host}:#{state.port} [#{state.session_name}]",
      source: process_name(state)
    )

    SessionStatus.put(state.connection_id, state.session_name, :connected)
    send(self(), :login)

    engine =
      state.engine
      |> Engine.attach(transport(state), socket)
      |> reset_sequence_on_connect(state)
      |> Engine.schedule_liveness()

    {:noreply, %{state | engine: engine}}
  end

  defp apply_connect_result({:error, reason}, state) do
    Logger.error("Failed to connect: #{inspect(reason)}", source: process_name(state))
    begin_reconnect(state, connect_failure_reason(state, reason))
  end

  defp reset_sequence_on_connect(engine, %{reset_seq_number: "Y"}),
    do: Engine.reset_sequence(engine)

  defp reset_sequence_on_connect(engine, _state), do: engine

  defp connect_failure_reason(state, reason) do
    "TCP connect to #{state.host}:#{state.port} failed: #{inspect(reason)}"
  end

  defp begin_reconnect(state, reason) do
    if state.engine.socket, do: Engine.close(state.engine)
    SessionStatus.mark_down(state.connection_id, state.session_name, reason)

    state = update_engine(state, &Engine.detach/1)
    attempts = state.reconnect_attempts + 1

    if attempts > @max_reconnect_attempts do
      Logger.error(
        "Reconnect attempts exhausted (#{@max_reconnect_attempts}); leaving session down for manual retry: #{reason}",
        source: process_name(state)
      )

      {:noreply, %{state | reconnect_attempts: 0}}
    else
      delay = reconnect_delay(attempts)

      Logger.info("Reconnecting in #{delay}ms (attempt #{attempts}/#{@max_reconnect_attempts})",
        source: process_name(state)
      )

      SessionStatus.put(state.connection_id, state.session_name, :connecting)
      Process.send_after(self(), :connect, delay)
      {:noreply, %{state | reconnect_attempts: attempts}}
    end
  end

  defp reconnect_delay(attempts) do
    min(1_000 * Integer.pow(2, attempts - 1), @max_reconnect_delay_ms)
  end

  defp transport(%{tls: false}), do: :gen_tcp
  defp transport(_state), do: :ssl

  defp transport_connect(%{tls: false} = state) do
    :gen_tcp.connect(state.host, state.port, [:binary, active: :once], state.connect_timeout)
  end

  defp transport_connect(state) do
    :ssl.connect(
      state.host,
      state.port,
      [:binary, active: :once] ++ tls_options(state),
      state.connect_timeout
    )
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
end
