defmodule FixAlchemy.Engine do
  @moduledoc """
  The FIX session protocol for one connection, independent of which side dialed.

  An engine owns everything a session does once bytes are flowing: framing the
  stream, sequence numbers in both directions, Heartbeats and TestRequests,
  ResendRequests and replay, inbound validation, and delivery to subscribed
  processes. It does not open, accept, or re-open sockets — a session process
  does that and hands the engine a connected socket with `attach/3`.

  `FixAlchemy.Client` (initiator) and `FixAlchemy.Server.Session` (acceptor)
  both drive an engine. The engine does not act on a Logon or a Logout; it
  reports each as an action for the session process to handle.

  ## Driving an engine

  A session process calls `receive_data/2` for every packet, `check_liveness/1`
  on every `:liveness_tick`, and `send_message/3` to send. Each returns the new
  engine; `receive_data/2` and `check_liveness/1` also return actions:

    * `{:logon, raw}` - a Logon arrived
    * `{:logout, raw}` - a Logout arrived
    * `{:disconnect, reason}` - the session must end; the engine has already
      sent whatever the protocol requires first

  The engine sets timers in and delivers messages from the calling process, so
  every function must be called from the process that owns the socket. It sends
  itself `:liveness_tick`, which the session process must route to
  `check_liveness/1`.

  ## Sequence recovery

  With `sequence_recovery: false` (the default) inbound sequence numbers are not
  checked and sent messages are not stored, which costs nothing per message.
  With it on, the engine holds messages arriving ahead of a gap, requests a
  resend, and answers inbound ResendRequests from its `FixAlchemy.MessageStore`.

  ## Validation

  With `validate_inbound: true` every inbound message is checked by
  `FixAlchemy.Engine.Validation` and a failing one is answered with a Reject
  rather than processed. An acceptor should turn this on; an initiator talking
  to a venue it trusts need not.
  """

  require Logger

  alias FixAlchemy.Dispatch
  alias FixAlchemy.Engine.Session
  alias FixAlchemy.Engine.Validation
  alias FixAlchemy.MessageLog
  alias FixAlchemy.Parser
  alias FixAlchemy.Sequence
  alias FixAlchemy.Transport

  @admin_msg_types ["0", "1", "2", "3", "4", "5", "A"]
  @rebuilt_header_tags ["8", "9", "35", "34", "49", "50", "52", "56", "57", "10", "43", "122"]

  defstruct [
    :config,
    :socket,
    :transport,
    :store,
    :session_store,
    :session_store_handle,
    :liveness_timer,
    :dispatch,
    :sequence,
    :milestones,
    :rejected_message_types,
    buffer: <<>>,
    last_sent: 0,
    last_received: 0,
    test_request_pending: nil,
    logged_in: false,
    pending_sends: [],
    logon_sends: %{},
    monitors: %{}
  ]

  @type t :: %__MODULE__{}

  @type action ::
          {:logon, binary()}
          | {:logout, binary()}
          | {:disconnect, term()}

  @doc """
  Build an engine with no socket attached.

  ## Options

    * `:sender_comp_id`, `:target_comp_id` - this session's identity (required)
    * `:sender_sub_id`, `:target_sub_id` - SubIDs (50, 57), sent when set
    * `:spec_modules` - the generated dictionary, as `FixAlchemy.Parser.init/1`
      returns it (required)
    * `:connection_id`, `:session_name` - naming for status, logs and delivery
    * `:fix_version` - BeginString; defaults to the one the dictionary declares
    * `:heartbeat_interval` - seconds, default 30
    * `:sequence_recovery` - hold gaps and answer resends, default `false`
    * `:validate_inbound` - check every inbound message, default `false`
    * `:validate_checksum` - drop messages whose checksum is wrong, default `false`
    * `:max_latency` - SendingTime tolerance in seconds, default 120
    * `:message_store`, `:message_store_opts` - resend storage
    * `:routing_keys` - per-message-type routing tag overrides for delivery
  """
  @spec new(keyword()) :: t()
  def new(opts) do
    config = Session.new(opts)

    store_opts =
      opts
      |> Keyword.get(:message_store_opts, [])
      |> Keyword.put(:session_key, session_key(config))

    %__MODULE__{
      config: config,
      store: config.message_store.new(store_opts),
      session_store: Keyword.get(opts, :session_store),
      dispatch: Dispatch.new(Keyword.get(opts, :routing_keys, %{})),
      sequence: Sequence.new(),
      milestones: MapSet.new(),
      rejected_message_types: MapSet.new()
    }
  end

  @doc """
  Give the engine a connected socket to run the session on.

  Clears the logged-in flag and every milestone. Sequence numbers,
  subscriptions and stored messages are kept.
  """
  @spec attach(t(), Transport.t(), Transport.socket()) :: t()
  def attach(engine, transport, socket) do
    now = now_ms()

    %{
      engine
      | transport: transport,
        socket: socket,
        buffer: <<>>,
        last_sent: now,
        last_received: now,
        test_request_pending: nil,
        logged_in: false,
        milestones: MapSet.new()
    }
  end

  @doc """
  The identity a session's storage is keyed by: BeginString, SenderCompID,
  TargetCompID.
  """
  @spec session_key(FixAlchemy.Engine.Session.t()) :: {binary(), binary(), binary()}
  def session_key(%Session{} = config) do
    {config.fix_version, config.sender_comp_id, config.target_comp_id}
  end

  @doc """
  The NextExpectedMsgSeqNum (789) field for a Logon, or `[]` when the session
  does not use it.

  Both roles include it in their Logon when `:next_expected_msg_seq_num` is set.
  """
  @spec next_expected_field(t()) :: [{789, pos_integer()}]
  def next_expected_field(%__MODULE__{config: %{next_expected_msg_seq_num: false}}), do: []

  def next_expected_field(engine), do: [{789, Sequence.expected_inbound(engine.sequence)}]

  @doc "Forget the socket, leaving sequence numbers and subscriptions intact."
  @spec detach(t()) :: t()
  def detach(engine) do
    %{
      cancel_liveness(engine)
      | socket: nil,
        transport: nil,
        buffer: <<>>,
        logged_in: false,
        milestones: MapSet.new(),
        test_request_pending: nil
    }
  end

  @doc "Close the socket if one is attached."
  @spec close(t()) :: t()
  def close(%__MODULE__{socket: nil} = engine), do: engine

  def close(engine) do
    Transport.close(engine.transport, engine.socket)
    engine
  end

  @doc "Ask the socket for its next packet."
  @spec activate_once(t()) :: t()
  def activate_once(%__MODULE__{socket: nil} = engine), do: engine

  def activate_once(engine) do
    Transport.activate_once(engine.transport, engine.socket)
    engine
  end

  @doc """
  Feed bytes off the socket through the session protocol.

  Returns the new engine and the actions its session process must decide on.
  """
  @spec receive_data(t(), binary()) :: {t(), [action()]}
  def receive_data(engine, data) do
    {buffer, messages} = Parser.parse(engine.buffer <> data)
    messages = drop_invalid_checksums(messages, engine)

    Enum.each(
      messages,
      &MessageLog.record(engine.config.connection_id, :in, &1, engine.config.session_name)
    )

    {engine, actions} =
      Enum.reduce(messages, {%{engine | buffer: buffer}, []}, &handle_inbound/2)

    engine = %{engine | last_received: now_ms(), test_request_pending: nil}

    {engine, Enum.reverse(actions)}
  end

  @doc """
  Send a message, assigning it the next outbound sequence number.

  `fields` are `{tag, value}` pairs; a tag may be the integer tag or the field's
  atom name, which is resolved through the dictionary. Fields with a nil or
  empty value are dropped. The standard header is built here.
  """
  @spec send_message(t(), binary(), [{pos_integer() | atom(), term()}]) :: t()
  def send_message(%__MODULE__{socket: nil} = engine, msg_type, _fields) do
    Logger.warning("Not connected, dropping outbound #{msg_type}",
      source: engine.config.process_name
    )

    engine
  end

  def send_message(engine, msg_type, fields) do
    if MapSet.member?(engine.rejected_message_types, msg_type) do
      Logger.debug("Skipping send of #{msg_type} - message type rejected by counterparty",
        source: engine.config.process_name
      )

      engine
    else
      fields = resolve_fields(engine, msg_type, fields)
      {seq, sequence} = Sequence.next_outbound(engine.sequence)
      record_outbound(engine, seq)
      emit(%{engine | sequence: sequence}, msg_type, fields, seq)
    end
  end

  @doc """
  Send a Heartbeat or TestRequest if the interval has elapsed, and report a
  connection that has stopped answering.
  """
  @spec check_liveness(t()) :: {t(), [action()]}
  def check_liveness(%__MODULE__{socket: nil} = engine), do: {engine, []}

  def check_liveness(engine) do
    now = now_ms()
    interval_ms = engine.config.heartbeat_interval * 1_000

    engine =
      if now - engine.last_sent >= interval_ms do
        send_message(engine, "0", [])
      else
        engine
      end

    cond do
      engine.test_request_pending && now - engine.test_request_pending >= interval_ms ->
        Logger.error("No response to TestRequest, connection considered dead",
          source: engine.config.process_name
        )

        {engine, [{:disconnect, :heartbeat_timeout}]}

      is_nil(engine.test_request_pending) && now - engine.last_received >= interval_ms ->
        engine = send_message(engine, "1", [{112, "ping_#{now}"}])
        {%{engine | test_request_pending: now}, []}

      true ->
        {engine, []}
    end
  end

  @doc "Arm the next `:liveness_tick`, replacing any timer already set."
  @spec schedule_liveness(t()) :: t()
  def schedule_liveness(%__MODULE__{socket: nil} = engine), do: engine

  def schedule_liveness(engine) do
    engine = cancel_liveness(engine)
    delay = max(next_liveness_deadline(engine) - now_ms(), 0)
    %{engine | liveness_timer: Process.send_after(self(), :liveness_tick, delay)}
  end

  @spec cancel_liveness(t()) :: t()
  def cancel_liveness(%__MODULE__{liveness_timer: nil} = engine), do: engine

  def cancel_liveness(engine) do
    Process.cancel_timer(engine.liveness_timer)
    %{engine | liveness_timer: nil}
  end

  @doc """
  Subscribe `pid` to a message type; see `FixAlchemy.Dispatch.subscribe/5`.

  The subscriber is monitored, so the session process receives a `:DOWN` for it.
  Pass that to `subscriber_down/3` to prune the subscription.
  """
  @spec subscribe(t(), pid(), binary(), binary() | :all, keyword()) :: t()
  def subscribe(engine, pid, type, value \\ :all, opts \\ []) do
    %{
      engine
      | dispatch: Dispatch.subscribe(engine.dispatch, pid, type, value, opts),
        monitors: monitor_once(engine.monitors, pid)
    }
  end

  @spec unsubscribe(t(), pid()) :: t()
  def unsubscribe(engine, pid) do
    %{
      engine
      | dispatch: Dispatch.remove(engine.dispatch, pid),
        monitors: demonitor(engine.monitors, pid)
    }
  end

  @doc "Drop every subscription held by a subscriber that has exited."
  @spec subscriber_down(t(), reference(), pid()) :: t()
  def subscriber_down(engine, ref, pid) do
    %{
      engine
      | dispatch: Dispatch.remove(engine.dispatch, pid),
        monitors: Map.delete(engine.monitors, ref)
    }
  end

  defp monitor_once(monitors, pid) do
    if Enum.any?(monitors, fn {_ref, monitored} -> monitored == pid end) do
      monitors
    else
      Map.put(monitors, Process.monitor(pid), pid)
    end
  end

  defp demonitor(monitors, pid) do
    Enum.reduce(monitors, monitors, fn {ref, monitored}, acc ->
      if monitored == pid do
        Process.demonitor(ref, [:flush])
        Map.delete(acc, ref)
      else
        acc
      end
    end)
  end

  @doc """
  Record that a point in the session's login flow has been reached, sending
  anything queued for it with `send_when/3`.

  Reaching `:ready` also sends every message held by `register_logon_send/3`,
  on each logon rather than only the first.
  """
  @spec reach_milestone(t(), term()) :: t()
  def reach_milestone(engine, :ready) do
    %{engine | milestones: MapSet.put(engine.milestones, :ready)}
    |> flush_logon_sends()
    |> flush_pending_sends(:ready)
  end

  def reach_milestone(engine, milestone) do
    if MapSet.member?(engine.milestones, milestone) do
      engine
    else
      %{engine | milestones: MapSet.put(engine.milestones, milestone)}
      |> flush_pending_sends(milestone)
    end
  end

  @spec milestone_reached?(t(), term()) :: boolean()
  def milestone_reached?(engine, milestone), do: MapSet.member?(engine.milestones, milestone)

  @doc "Hold a message until `milestone` is reached."
  @spec send_when(t(), term(), {binary(), list()}) :: t()
  def send_when(engine, milestone, {type, fields}) do
    if milestone_reached?(engine, milestone) do
      send_message(engine, type, fields)
    else
      %{engine | pending_sends: [{milestone, {type, fields}} | engine.pending_sends]}
    end
  end

  @doc """
  Register a message to re-send on every logon, replacing any under `key`.

  Sent at once when the session is already ready, and on reaching `:ready`
  after every later reconnect.
  """
  @spec register_logon_send(t(), term(), {binary(), list()}) :: t()
  def register_logon_send(engine, key, {type, fields}) do
    engine = %{engine | logon_sends: Map.put(engine.logon_sends, key, {type, fields})}

    if milestone_reached?(engine, :ready) do
      send_message(engine, type, fields)
    else
      engine
    end
  end

  @spec cancel_logon_send(t(), term()) :: t()
  def cancel_logon_send(engine, key) do
    %{engine | logon_sends: Map.delete(engine.logon_sends, key)}
  end

  @doc "Send every message registered with `register_logon_send/3`."
  @spec flush_logon_sends(t()) :: t()
  def flush_logon_sends(engine) do
    Enum.reduce(engine.logon_sends, engine, fn {_key, {type, fields}}, engine ->
      send_message(engine, type, fields)
    end)
  end

  @spec logged_in?(t()) :: boolean()
  def logged_in?(%__MODULE__{logged_in: logged_in}), do: logged_in

  @spec mark_logged_in(t()) :: t()
  def mark_logged_in(engine), do: %{engine | logged_in: true}

  @spec mark_logged_out(t()) :: t()
  def mark_logged_out(engine), do: %{engine | logged_in: false}

  @doc "Whether the counterparty rejected this message type as unsupported."
  @spec rejected_message_type?(t(), binary()) :: boolean()
  def rejected_message_type?(engine, msg_type) do
    MapSet.member?(engine.rejected_message_types, msg_type)
  end

  @doc """
  Open the session store and resume the numbering it holds.

  Called once the session's identity is known. Without a `:session_store` the
  engine keeps the numbers it already has.
  """
  @spec resume(t()) :: t()
  def resume(%__MODULE__{session_store: nil} = engine), do: engine

  def resume(engine) do
    key = session_key(engine.config)

    case engine.session_store.open(key, engine.config.session_store_opts) do
      {:ok, handle} ->
        %{next_outbound: next_outbound, expected_inbound: expected_inbound} =
          engine.session_store.load(handle)

        sequence = %{
          engine.sequence
          | next_outbound: next_outbound,
            expected_inbound: expected_inbound
        }

        %{engine | session_store_handle: handle, sequence: sequence}

      {:error, reason} ->
        Logger.error("Session store could not be opened: #{inspect(reason)}",
          source: engine.config.process_name
        )

        %{engine | session_store: nil}
    end
  end

  @doc "Flush and release the session store, if one is open."
  @spec release(t()) :: t()
  def release(%__MODULE__{session_store_handle: nil} = engine), do: engine

  def release(engine) do
    engine.session_store.close(engine.session_store_handle)
    %{engine | session_store_handle: nil}
  end

  @doc "Reset both sequence directions to 1 and discard stored messages."
  @spec reset_sequence(t()) :: t()
  def reset_sequence(engine) do
    reset_session_store(engine)

    %{engine | sequence: Sequence.new(), store: engine.config.message_store.reset(engine.store)}
  end

  defp reset_session_store(%__MODULE__{session_store_handle: nil}), do: :ok
  defp reset_session_store(engine), do: engine.session_store.reset(engine.session_store_handle)

  defp record_outbound(%__MODULE__{session_store_handle: nil}, _seq), do: :ok

  defp record_outbound(engine, seq),
    do: engine.session_store.record_outbound(engine.session_store_handle, seq)

  defp record_inbound(%__MODULE__{session_store_handle: nil}, _seq), do: :ok

  defp record_inbound(engine, seq),
    do: engine.session_store.record_inbound(engine.session_store_handle, seq)

  @doc "Set the sequence number the next inbound message must carry."
  @spec expect_inbound(t(), pos_integer()) :: t()
  def expect_inbound(engine, seq) do
    %{engine | sequence: Sequence.reset_inbound_to(engine.sequence, seq)}
  end

  @spec next_expected_inbound(t()) :: pos_integer()
  def next_expected_inbound(engine), do: Sequence.expected_inbound(engine.sequence)

  @spec peek_outbound(t()) :: pos_integer()
  def peek_outbound(engine), do: Sequence.peek_outbound(engine.sequence)

  defp handle_inbound(raw, {engine, actions}) do
    msg_type = Parser.extract_msg_type(raw)
    inspect_inbound(engine, msg_type, raw, actions)
  end

  defp inspect_inbound(
         %__MODULE__{config: %{validate_inbound: false, sequence_recovery: false}} = engine,
         msg_type,
         raw,
         actions
       ) do
    route(engine, msg_type, raw, actions)
  end

  defp inspect_inbound(engine, msg_type, raw, actions) do
    fields = Parser.split_fields(raw)

    case validate(engine, msg_type, fields) do
      :ok -> check_sequence(engine, msg_type, raw, fields, actions)
      {:reject, problem} -> reject_inbound(engine, msg_type, fields, problem, actions)
      {:logout, text} -> fatal_logout(engine, text, actions)
    end
  end

  defp validate(%__MODULE__{config: %{validate_inbound: false}}, _msg_type, _fields), do: :ok

  defp validate(engine, msg_type, fields),
    do: Validation.validate(engine.config, msg_type, fields)

  defp reject_inbound(engine, msg_type, fields, problem, actions) do
    Logger.warning("Rejecting inbound #{msg_type}: #{problem.text}",
      source: engine.config.process_name
    )

    engine =
      engine
      |> send_message("3", [
        {45, value(fields, "34")},
        {371, problem.ref_tag},
        {372, msg_type},
        {373, problem.reason},
        {58, problem.text}
      ])
      |> consume_inbound_sequence(fields)

    if problem.disconnect? do
      fatal_logout(engine, problem.text, actions)
    else
      {engine, actions}
    end
  end

  defp fatal_logout(engine, text, actions) do
    Logger.error("Ending session: #{text}", source: engine.config.process_name)
    engine = send_message(engine, "5", [{58, text}])
    {engine, [{:disconnect, {:protocol_error, text}} | actions]}
  end

  defp consume_inbound_sequence(
         %__MODULE__{config: %{sequence_recovery: false}} = engine,
         _fields
       ),
       do: engine

  defp consume_inbound_sequence(engine, fields) do
    expected = Sequence.expected_inbound(engine.sequence)

    case int_value(fields, "34") do
      ^expected -> expect_inbound(engine, expected + 1)
      _other_or_absent -> engine
    end
  end

  defp check_sequence(
         %__MODULE__{config: %{sequence_recovery: false}} = engine,
         msg_type,
         raw,
         _fields,
         actions
       ) do
    route(engine, msg_type, raw, actions)
  end

  defp check_sequence(engine, "4", raw, fields, actions) do
    case int_value(fields, "36") do
      nil ->
        route(engine, "4", raw, actions)

      new_seq ->
        Logger.info("SequenceReset received, expecting inbound #{new_seq}",
          source: engine.config.process_name
        )

        release_queued({expect_inbound(engine, new_seq), actions})
    end
  end

  defp check_sequence(engine, msg_type, raw, fields, actions) do
    seq = int_value(fields, "34")
    poss_dup? = value(fields, "43") == "Y"

    case Sequence.receive_inbound(engine.sequence, seq, raw, poss_dup?) do
      {:process, sequence} ->
        record_inbound(engine, seq)

        %{engine | sequence: sequence}
        |> route(msg_type, raw, actions)
        |> release_queued()

      {:queued, sequence} ->
        {%{engine | sequence: sequence}, actions}

      {:ignore, sequence} ->
        Logger.debug("Ignoring duplicate message with seq #{seq}",
          source: engine.config.process_name
        )

        {%{engine | sequence: sequence}, actions}

      {:gap, begin_seq, end_seq, sequence} ->
        Logger.warning(
          "Inbound sequence gap: expected #{begin_seq}, received #{seq}. Requesting resend.",
          source: engine.config.process_name
        )

        engine =
          %{engine | sequence: sequence}
          |> send_message("2", [{7, begin_seq}, {16, end_seq}])

        {engine, actions}

      {:too_low, expected, sequence} ->
        text = "MsgSeqNum too low, expecting #{expected} but received #{seq}"
        Logger.error(text, source: engine.config.process_name)

        engine =
          %{engine | sequence: sequence}
          |> send_message("5", [{58, text}])

        {engine, [{:disconnect, :sequence_too_low} | actions]}
    end
  end

  defp release_queued({engine, actions}) do
    {released, sequence} = Sequence.release(engine.sequence)

    Enum.reduce(released, {%{engine | sequence: sequence}, actions}, fn raw, {engine, actions} ->
      route(engine, Parser.extract_msg_type(raw), raw, actions)
    end)
  end

  defp route(engine, msg_type, raw, actions) do
    {engine, actions} = session_layer(engine, msg_type, raw, actions)
    {dispatch(engine, msg_type, raw), actions}
  end

  defp session_layer(engine, "A", raw, actions) do
    {engine, resend_actions} = apply_next_expected(mark_logged_in(engine), raw)
    {engine, resend_actions ++ [{:logon, raw} | actions]}
  end

  defp session_layer(engine, "5", raw, actions) do
    {engine, [{:logout, raw} | actions]}
  end

  defp session_layer(engine, "0", _raw, actions), do: {engine, actions}

  defp session_layer(engine, "1", raw, actions) do
    echo =
      case List.keyfind(Parser.split_fields(raw), "112", 0) do
        {"112", test_req_id} -> [{112, test_req_id}]
        nil -> []
      end

    {send_message(engine, "0", echo), actions}
  end

  defp session_layer(%__MODULE__{config: %{sequence_recovery: true}} = engine, "2", raw, actions) do
    fields = Parser.split_fields(raw)
    begin_seq = int_value(fields, "7") || 1
    last_sent = Sequence.peek_outbound(engine.sequence) - 1

    end_seq =
      case int_value(fields, "16") do
        nil -> last_sent
        0 -> last_sent
        requested -> min(requested, last_sent)
      end

    Logger.info("ResendRequest received for #{begin_seq}-#{end_seq}",
      source: engine.config.process_name
    )

    {replay_range(engine, begin_seq, end_seq), actions}
  end

  defp session_layer(engine, "3", raw, actions) do
    fields = Parser.split_fields(raw)
    ref_msg_type = value(fields, "372")
    reason = value(fields, "373")

    Logger.error(
      "Message rejected by counterparty: type=#{ref_msg_type}, seq=#{value(fields, "45")}, " <>
        "reason=#{value(fields, "58")} (code: #{reason})",
      source: engine.config.process_name
    )

    if reason == "11" and ref_msg_type do
      Logger.warning("Message type #{ref_msg_type} not supported, will not retry",
        source: engine.config.process_name
      )

      {%{
         engine
         | rejected_message_types: MapSet.put(engine.rejected_message_types, ref_msg_type)
       }, actions}
    else
      {engine, actions}
    end
  end

  defp session_layer(engine, _msg_type, _raw, actions), do: {engine, actions}

  defp apply_next_expected(
         %__MODULE__{config: %{next_expected_msg_seq_num: false}} = engine,
         _raw
       ),
       do: {engine, []}

  defp apply_next_expected(engine, raw) do
    case int_value(Parser.split_fields(raw), "789") do
      nil -> {engine, []}
      expected -> reconcile_next_expected(engine, expected)
    end
  end

  defp reconcile_next_expected(engine, expected) do
    next_outbound = Sequence.peek_outbound(engine.sequence)

    cond do
      expected == next_outbound ->
        {engine, []}

      expected < next_outbound ->
        Logger.info(
          "Counterparty expects #{expected}; resending #{expected}-#{next_outbound - 1}",
          source: engine.config.process_name
        )

        {replay_range(engine, expected, next_outbound - 1), []}

      true ->
        text =
          "NextExpectedMsgSeqNum #{expected} is beyond the #{next_outbound - 1} messages sent"

        Logger.error(text, source: engine.config.process_name)

        {send_message(engine, "5", [{58, text}]), [{:disconnect, {:protocol_error, text}}]}
    end
  end

  defp dispatch(engine, msg_type, raw) do
    if Dispatch.subscribed?(engine.dispatch, msg_type) do
      fields = Parser.split_fields(raw)
      values = tag_values(fields, Dispatch.tags_for(engine.dispatch, msg_type))
      recipients = Dispatch.recipients(engine.dispatch, msg_type, values)

      meta = %{
        connection_id: engine.config.connection_id,
        session_name: engine.config.session_name,
        client: self(),
        fields: fields
      }

      Enum.each(recipients, fn pid -> send(pid, {:fix, msg_type, raw, meta}) end)
    end

    engine
  end

  defp tag_values(fields, tags) do
    Enum.reduce(tags, %{}, fn tag, acc ->
      case List.keyfind(fields, Integer.to_string(tag), 0) do
        {_tag, value} -> Map.put(acc, tag, value)
        nil -> acc
      end
    end)
  end

  defp flush_pending_sends(engine, milestone) do
    {ready, remaining} =
      Enum.split_with(engine.pending_sends, fn {waiting_for, _msg} -> waiting_for == milestone end)

    ready
    |> Enum.reverse()
    |> Enum.reduce(%{engine | pending_sends: remaining}, fn {_milestone, {type, fields}},
                                                            engine ->
      send_message(engine, type, fields)
    end)
  end

  defp drop_invalid_checksums(messages, %__MODULE__{config: %{validate_checksum: false}}),
    do: messages

  defp drop_invalid_checksums(messages, engine) do
    Enum.filter(messages, fn message ->
      if Parser.checksum_valid?(message) do
        true
      else
        Logger.error("Dropping message with invalid checksum: #{inspect(message)}",
          source: engine.config.process_name
        )

        false
      end
    end)
  end

  defp resolve_fields(engine, msg_type, fields) do
    if Enum.any?(fields, fn {tag, _value} -> is_atom(tag) end) do
      [fields_module, _groups_module, messages_module | _rest] = engine.config.spec_modules
      resolved = Enum.flat_map(fields, &resolve_field(&1, fields_module, msg_type, engine))
      warn_missing_required(engine, messages_module, msg_type, resolved)
      resolved
    else
      fields
    end
  end

  defp resolve_field({name, value}, fields_module, msg_type, engine) when is_atom(name) do
    case fields_module.name_to_tag(name) do
      nil ->
        Logger.error("Unknown field #{inspect(name)} for #{msg_type}, dropping",
          source: engine.config.process_name
        )

        []

      tag ->
        [{tag, value}]
    end
  end

  defp resolve_field(field, _fields_module, _msg_type, _engine), do: [field]

  defp warn_missing_required(engine, messages_module, msg_type, fields) do
    present =
      for {tag, value} <- fields, present_value?(value), into: MapSet.new(), do: to_string(tag)

    case Enum.reject(messages_module.required_fields(msg_type), &MapSet.member?(present, &1)) do
      [] ->
        :ok

      missing ->
        Logger.error("Outbound #{msg_type} missing spec-required tags #{inspect(missing)}",
          source: engine.config.process_name
        )
    end
  end

  defp present_value?(value), do: not (is_nil(value) or value == "")

  defp emit(engine, msg_type, fields, seq) do
    msg =
      ([
         {35, msg_type},
         {34, seq},
         {49, engine.config.sender_comp_id},
         {50, engine.config.sender_sub_id},
         {52, timestamp()},
         {56, engine.config.target_comp_id},
         {57, engine.config.target_sub_id}
       ] ++ fields)
      |> Enum.reject(fn {_tag, value} -> is_nil(value) or value == "" end)
      |> Enum.map_join(<<1>>, fn {tag, value} -> "#{tag}=#{value}" end)

    msg = <<1>> <> msg
    length = byte_size(msg)
    msg = "8=#{engine.config.fix_version}" <> <<1>> <> "9=#{length}" <> msg <> <<1>>

    checksum = Parser.calculate_checksum(msg)
    full_msg = msg <> "10=#{checksum}" <> <<1>>

    Transport.send(engine.transport, engine.socket, full_msg)
    MessageLog.record(engine.config.connection_id, :out, full_msg, engine.config.session_name)

    engine
    |> store_sent(seq, full_msg)
    |> Map.put(:last_sent, now_ms())
  end

  defp store_sent(%__MODULE__{config: %{sequence_recovery: false}} = engine, _seq, _message),
    do: engine

  defp store_sent(engine, seq, message) do
    %{engine | store: engine.config.message_store.put(engine.store, seq, message)}
  end

  defp replay_range(engine, begin_seq, end_seq) when begin_seq > end_seq, do: engine

  defp replay_range(engine, begin_seq, end_seq) do
    replayable =
      engine.store
      |> engine.config.message_store.fetch_range(begin_seq, end_seq)
      |> Enum.reject(fn {_seq, message} ->
        Parser.extract_msg_type(message) in @admin_msg_types
      end)

    {engine, gap_start} =
      Enum.reduce(replayable, {engine, begin_seq}, fn {seq, message}, {engine, gap_start} ->
        engine =
          engine
          |> fill_gap(gap_start, seq)
          |> resend_stored(seq, message)

        {engine, seq + 1}
      end)

    fill_gap(engine, gap_start, end_seq + 1)
  end

  defp fill_gap(engine, gap_start, next_seq) when gap_start >= next_seq, do: engine

  defp fill_gap(engine, gap_start, next_seq) do
    emit(engine, "4", [{123, "Y"}, {36, next_seq}, {43, "Y"}], gap_start)
  end

  defp resend_stored(engine, seq, message) do
    fields = Parser.split_fields(message)
    msg_type = value(fields, "35")
    orig_sending_time = value(fields, "52")

    body = Enum.reject(fields, fn {tag, _value} -> tag in @rebuilt_header_tags end)

    emit(engine, msg_type, body ++ [{43, "Y"}, {122, orig_sending_time}], seq)
  end

  defp next_liveness_deadline(engine) do
    interval_ms = engine.config.heartbeat_interval * 1_000
    send_deadline = engine.last_sent + interval_ms

    receive_deadline =
      case engine.test_request_pending do
        nil -> engine.last_received + interval_ms
        pending_since -> pending_since + interval_ms
      end

    min(send_deadline, receive_deadline)
  end

  defp value(fields, tag) do
    case List.keyfind(fields, tag, 0) do
      {^tag, value} -> value
      nil -> nil
    end
  end

  defp int_value(fields, tag) do
    with value when is_binary(value) <- value(fields, tag),
         {number, ""} <- Integer.parse(value) do
      number
    else
      _absent_or_invalid -> nil
    end
  end

  defp now_ms, do: System.system_time(:millisecond)

  defp timestamp do
    <<stamp::binary-size(21), _::binary>> =
      DateTime.utc_now()
      |> Calendar.strftime("%Y%m%d-%H:%M:%S.%f")

    stamp
  end
end
