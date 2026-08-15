defmodule FixAlchemy.Server.Session do
  @moduledoc """
  One connection an acceptor has taken, from its Logon to its disconnect.

  The process is started by `FixAlchemy.Server` with a socket that has already
  been accepted, and is anonymous until the counterparty identifies itself. Its
  first inbound message must be a Logon; `FixAlchemy.Server.Logon` matches it to
  a configured session, and only then does the process register itself in
  `FixAlchemy.Registry` under `{connection_id, session_name}` and start running
  the session protocol through a `FixAlchemy.Engine`.

  A Logon that matches nothing, fails authentication, or names a session that is
  already connected is answered with a Logout carrying the reason, and the
  connection is closed.

  Unlike an initiator, an accepted session never reconnects. When the socket
  closes the process ends, and the counterparty dialing back in produces a new
  one.

  ## Sequence numbers

  A Logon with ResetSeqNumFlag (141=Y) resets both directions to 1. Otherwise
  the session adopts the Logon's MsgSeqNum as the number it has received and
  expects the next inbound message to follow it. Outbound numbering starts at 1
  on every connection. Resuming numbering across connections requires a
  `FixAlchemy.MessageStore` and a sequence that outlive the process.
  """

  use GenServer

  require Logger

  alias FixAlchemy.Engine
  alias FixAlchemy.MessageLog
  alias FixAlchemy.Parser
  alias FixAlchemy.Server.Logon
  alias FixAlchemy.SessionStatus
  alias FixAlchemy.Transport

  @logon_timeout_ms 10_000

  @spec start_link({Transport.t(), Transport.socket(), keyword()}) :: GenServer.on_start()
  def start_link({transport, socket, opts}) do
    GenServer.start_link(__MODULE__, {transport, socket, opts})
  end

  @spec child_spec(term()) :: Supervisor.child_spec()
  def child_spec(arg) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [arg]}, restart: :temporary}
  end

  @doc "Take ownership of the socket handed over by the acceptor."
  @spec take_socket(pid()) :: :ok
  def take_socket(session), do: GenServer.cast(session, :take_socket)

  @doc "Subscribe `subscriber` to a message type; see `FixAlchemy.Dispatch.subscribe/5`."
  @spec subscribe(GenServer.server(), pid(), binary(), binary() | :all, keyword()) :: :ok
  def subscribe(session, subscriber, type, value \\ :all, opts \\ []) do
    GenServer.cast(session, {:subscribe, subscriber, type, value, opts})
  end

  @spec unsubscribe(GenServer.server(), pid()) :: :ok
  def unsubscribe(session, subscriber) do
    GenServer.cast(session, {:unsubscribe, subscriber})
  end

  @doc "Send a message on this session."
  @spec send_message(GenServer.server(), {binary(), list()}) :: :ok
  def send_message(session, {type, fields}) do
    GenServer.cast(session, {:send_message, type, fields})
  end

  @doc "The `{connection_id, session_name}` this session registered under, once established."
  @spec session_key(GenServer.server()) :: {binary() | nil, atom() | binary()} | nil
  def session_key(session), do: GenServer.call(session, :session_key)

  @impl true
  def init({transport, socket, opts}) do
    Process.flag(:trap_exit, true)

    state = %{
      transport: transport,
      socket: socket,
      opts: opts,
      engine: nil,
      buffer: <<>>,
      handlers: [],
      logon_timer: Process.send_after(self(), :logon_timeout, @logon_timeout_ms)
    }

    {:ok, state}
  end

  @impl true
  def handle_cast(:take_socket, state) do
    Transport.activate_once(state.transport, state.socket)
    {:noreply, state}
  end

  @impl true
  def handle_cast({:subscribe, _subscriber, type, _value, _opts}, %{engine: nil} = state) do
    Logger.warning("Subscription to #{type} arrived before logon, dropping")
    {:noreply, state}
  end

  @impl true
  def handle_cast({:subscribe, subscriber, type, value, opts}, state) do
    {:noreply, %{state | engine: Engine.subscribe(state.engine, subscriber, type, value, opts)}}
  end

  @impl true
  def handle_cast({:unsubscribe, _subscriber}, %{engine: nil} = state), do: {:noreply, state}

  @impl true
  def handle_cast({:unsubscribe, subscriber}, state) do
    {:noreply, %{state | engine: Engine.unsubscribe(state.engine, subscriber)}}
  end

  @impl true
  def handle_cast({:send_message, type, _fields}, %{engine: nil} = state) do
    Logger.warning("Cannot send #{type} before logon, dropping")
    {:noreply, state}
  end

  @impl true
  def handle_cast({:send_message, type, fields}, state) do
    engine = state.engine |> Engine.send_message(type, fields) |> Engine.schedule_liveness()
    {:noreply, %{state | engine: engine}}
  end

  @impl true
  def handle_call(:session_key, _from, %{engine: nil} = state), do: {:reply, nil, state}

  @impl true
  def handle_call(:session_key, _from, state) do
    {:reply, {state.engine.config.connection_id, state.engine.config.session_name}, state}
  end

  @impl true
  def handle_info({:tcp, _socket, data}, state), do: consume(data, state)

  @impl true
  def handle_info({:ssl, _socket, data}, state), do: consume(data, state)

  @impl true
  def handle_info({:tcp_closed, _socket}, state), do: {:stop, :normal, state}

  @impl true
  def handle_info({:ssl_closed, _socket}, state), do: {:stop, :normal, state}

  @impl true
  def handle_info({:tcp_error, _socket, reason}, state), do: {:stop, {:tcp_error, reason}, state}

  @impl true
  def handle_info({:ssl_error, _socket, reason}, state), do: {:stop, {:ssl_error, reason}, state}

  @impl true
  def handle_info(:logon_timeout, %{engine: nil} = state) do
    Logger.warning("No Logon within #{@logon_timeout_ms}ms, closing connection")
    {:stop, :normal, state}
  end

  @impl true
  def handle_info(:logon_timeout, state), do: {:noreply, state}

  @impl true
  def handle_info(:liveness_tick, %{engine: nil} = state), do: {:noreply, state}

  @impl true
  def handle_info(:liveness_tick, state) do
    {engine, actions} = Engine.check_liveness(state.engine)
    apply_actions(%{state | engine: Engine.schedule_liveness(engine)}, actions)
  end

  @impl true
  def handle_info({:DOWN, _ref, :process, _pid, _reason}, %{engine: nil} = state) do
    {:noreply, state}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    {:noreply, %{state | engine: Engine.subscriber_down(state.engine, ref, pid)}}
  end

  @impl true
  def handle_info({:EXIT, pid, reason}, state) do
    if pid in state.handlers and reason != :normal do
      {:stop, {:handler_exit, reason}, state}
    else
      {:noreply, state}
    end
  end

  @impl true
  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(reason, state) do
    if state.engine do
      SessionStatus.mark_down(
        state.engine.config.connection_id,
        state.engine.config.session_name,
        reason
      )

      state.engine |> Engine.release() |> Engine.close()
    else
      Transport.close(state.transport, state.socket)
    end

    :ok
  end

  defp consume(data, %{engine: nil} = state) do
    {buffer, messages} = Parser.parse(state.buffer <> data)

    case messages do
      [] ->
        Transport.activate_once(state.transport, state.socket)
        {:noreply, %{state | buffer: buffer}}

      [logon | queued] ->
        establish(logon, queued, %{state | buffer: buffer})
    end
  end

  defp consume(data, state) do
    {engine, actions} = Engine.receive_data(state.engine, data)
    engine = Engine.schedule_liveness(engine)

    case apply_actions(%{state | engine: engine}, actions) do
      {:noreply, state} ->
        Engine.activate_once(state.engine)
        {:noreply, state}

      stop ->
        stop
    end
  end

  defp establish(raw, queued, state) do
    fields = Parser.split_fields(raw)
    Process.cancel_timer(state.logon_timer)

    case Logon.establish(fields, sessions(state.opts), logon_opts(state.opts)) do
      {:ok, match} -> accept_logon(match, raw, fields, queued, state)
      {:reject, text} -> refuse(fields, text, state)
    end
  end

  defp accept_logon(match, raw, fields, queued, state) do
    opts = session_opts(state.opts, match)
    engine = build_engine(fields, opts, match.heartbeat_interval, state)

    case register(engine, opts) do
      :ok ->
        MessageLog.record(engine.config.connection_id, :in, raw, engine.config.session_name)
        SessionStatus.put(engine.config.connection_id, engine.config.session_name, :connected)

        engine
        |> negotiate_sequence(match)
        |> reply_logon(match)
        |> then(&%{state | engine: &1, opts: opts})
        |> start_handlers(opts)
        |> replay_queued(queued)

      {:error, :already_registered} ->
        refuse(fields, "A session is already connected for this comp id pair", state)
    end
  end

  defp negotiate_sequence(engine, %{reset_sequence?: true}) do
    engine |> Engine.resume() |> Engine.reset_sequence() |> Engine.expect_inbound(2)
  end

  defp negotiate_sequence(engine, match) do
    engine |> Engine.resume() |> Engine.expect_inbound(match.msg_seq_num + 1)
  end

  defp reply_logon(engine, match) do
    engine
    |> Engine.send_message(
      "A",
      [
        {98, 0},
        {108, match.heartbeat_interval},
        {141, if(match.reset_sequence?, do: "Y", else: "N")}
      ] ++ Engine.next_expected_field(engine)
    )
    |> Engine.mark_logged_in()
    |> Engine.reach_milestone(:ready)
    |> Engine.schedule_liveness()
    |> tap(fn engine ->
      SessionStatus.put(engine.config.connection_id, engine.config.session_name, :logged_in)

      Logger.info("Logon accepted from #{engine.config.target_comp_id}",
        source: engine.config.process_name
      )
    end)
  end

  defp refuse(fields, text, state) do
    Logger.warning("Refusing Logon: #{text}")

    engine =
      fields
      |> build_engine(state.opts, 30, state)
      |> Engine.send_message("5", [{58, text}])

    {:stop, :normal, %{state | engine: engine}}
  end

  defp replay_queued(state, []) do
    Engine.activate_once(state.engine)
    {:noreply, state}
  end

  defp replay_queued(state, queued) do
    consume(Enum.join(queued), state)
  end

  defp start_handlers(state, opts) do
    handlers =
      opts
      |> Keyword.get(:handlers, [])
      |> Enum.flat_map(&start_handler(&1, opts))

    %{state | handlers: handlers}
  end

  defp start_handler(module, opts) do
    case module.start_link(opts) do
      {:ok, pid} ->
        [pid]

      other ->
        Logger.error("Handler #{inspect(module)} failed to start: #{inspect(other)}")
        []
    end
  rescue
    error ->
      Logger.error("Handler #{inspect(module)} raised on start: #{inspect(error)}")
      []
  catch
    :exit, reason ->
      Logger.error("Handler #{inspect(module)} exited on start: #{inspect(reason)}")
      []
  end

  defp register(engine, opts) do
    roles = Keyword.get(opts, :session_roles, [:trading, :market_data])
    key = {engine.config.connection_id, engine.config.session_name}

    case Registry.register(FixAlchemy.Registry, key, roles) do
      {:ok, _pid} -> :ok
      {:error, {:already_registered, _pid}} -> {:error, :already_registered}
    end
  end

  defp build_engine(fields, opts, heartbeat_interval, state) do
    opts
    |> Keyword.merge(
      sender_comp_id: value(fields, "56"),
      target_comp_id: value(fields, "49"),
      fix_version: value(fields, "8"),
      heartbeat_interval: heartbeat_interval
    )
    |> Engine.new()
    |> Engine.attach(state.transport, state.socket)
  end

  defp session_opts(opts, match) do
    Keyword.merge(opts, to_keyword(match.session))
  end

  defp to_keyword(session) when is_map(session), do: Map.to_list(session)
  defp to_keyword(session), do: session

  defp sessions(opts), do: Keyword.get(opts, :sessions, [])

  defp logon_opts(opts) do
    Keyword.take(opts, [:fix_version, :authenticate])
  end

  defp value(fields, tag) do
    case List.keyfind(fields, tag, 0) do
      {^tag, value} -> value
      nil -> nil
    end
  end

  defp apply_actions(state, []), do: {:noreply, state}
  defp apply_actions(state, [action | _remaining]), do: apply_action(action, state)

  defp apply_action({:logon, _raw}, state) do
    Logger.warning("Second Logon on an established session, closing",
      source: state.engine.config.process_name
    )

    engine = Engine.send_message(state.engine, "5", [{58, "Logon received on an open session"}])
    {:stop, :normal, %{state | engine: engine}}
  end

  defp apply_action({:logout, raw}, state) do
    text = value(Parser.split_fields(raw), "58")

    Logger.info("Logout received#{if text, do: ": #{text}"}",
      source: state.engine.config.process_name
    )

    engine = Engine.send_message(state.engine, "5", [{58, "Logout acknowledged"}])
    {:stop, :normal, %{state | engine: engine}}
  end

  defp apply_action({:disconnect, reason}, state) do
    Logger.info("Ending session: #{inspect(reason)}", source: state.engine.config.process_name)
    {:stop, :normal, state}
  end
end
