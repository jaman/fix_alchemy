defmodule FixAlchemy.Engine.Validation do
  @moduledoc """
  Session-level checks an acceptor applies to every inbound message.

  `validate/3` reports the first problem it finds, in the order the session
  protocol prescribes: BeginString, MsgType, tag validity, required tags, comp
  ids, then SendingTime.

  Checks run only when a session sets `validate_inbound: true`.

  ## Outcomes

    * `:ok` - the message may be processed
    * `{:reject, problem}` - answer with a Reject (35=3) built from `problem`,
      and end the session afterwards when `problem.disconnect?` is true
    * `{:logout, text}` - answer with a Logout carrying `text` and end the
      session; the counterparty is speaking a different protocol version, so a
      Reject would not be understood

  `problem.reason` is the SessionRejectReason (tag 373) to send, and
  `problem.ref_tag` the RefTagID (tag 371) when one tag is at fault.
  """

  @type problem :: %{
          reason: non_neg_integer(),
          text: binary(),
          ref_tag: pos_integer() | nil,
          disconnect?: boolean()
        }

  @type outcome :: :ok | {:reject, problem()} | {:logout, binary()}

  @type session :: %{
          required(:fix_version) => binary(),
          required(:sender_comp_id) => binary(),
          required(:target_comp_id) => binary(),
          required(:spec_modules) => [module()],
          optional(:max_latency) => pos_integer()
        }

  @required_header_tags ["8", "9", "35", "34", "49", "56", "52"]
  @header_tag_names %{
    "8" => "BeginString",
    "9" => "BodyLength",
    "35" => "MsgType",
    "34" => "MsgSeqNum",
    "49" => "SenderCompID",
    "56" => "TargetCompID",
    "52" => "SendingTime"
  }
  @default_max_latency 120

  @doc """
  Check one inbound message.

  `fields` is the message as `FixAlchemy.Parser.split_fields/1` returns it —
  string tag/value pairs in wire order, including the header and trailer.
  """
  @spec validate(session(), binary() | nil, [{binary(), binary()}]) :: outcome()
  def validate(session, msg_type, fields) do
    with :ok <- check_begin_string(session, fields),
         :ok <- check_msg_type(session, msg_type),
         :ok <- check_tags_defined(session, msg_type, fields),
         :ok <- check_required_present(session, msg_type, fields),
         :ok <- check_comp_ids(session, fields) do
      check_sending_time(session, fields)
    end
  end

  defp check_begin_string(session, fields) do
    case value(fields, "8") do
      nil -> {:logout, "BeginString (8) missing"}
      version when version == session.fix_version -> :ok
      other -> {:logout, "BeginString #{other} does not match #{session.fix_version}"}
    end
  end

  defp check_msg_type(_session, nil) do
    reject(11, "MsgType (35) missing", 35)
  end

  defp check_msg_type(session, msg_type) do
    if messages_module(session).defined?(msg_type) do
      :ok
    else
      reject(11, "Invalid MsgType #{msg_type}", 35)
    end
  end

  defp check_tags_defined(session, msg_type, fields) do
    fields_module = fields_module(session)
    valid = messages_module(session).valid_fields(msg_type)

    Enum.find_value(fields, :ok, fn {tag, value} ->
      cond do
        not is_atom(fields_module.tag_to_name(tag)) ->
          reject(0, "Invalid tag number #{tag}", integer_tag(tag))

        value == "" ->
          reject(4, "Tag #{tag} specified without a value", integer_tag(tag))

        not permitted?(valid, tag) ->
          reject(2, "Tag #{tag} is not defined for message type #{msg_type}", integer_tag(tag))

        true ->
          nil
      end
    end)
  end

  defp permitted?(nil, _tag), do: true
  defp permitted?(valid, tag), do: MapSet.member?(valid, tag)

  defp check_required_present(session, msg_type, fields) do
    present = MapSet.new(fields, fn {tag, _value} -> tag end)
    required = @required_header_tags ++ messages_module(session).required_fields(msg_type)

    case Enum.find(required, &(not MapSet.member?(present, &1))) do
      nil ->
        :ok

      missing ->
        reject(1, "Required tag missing: #{tag_label(session, missing)}", integer_tag(missing))
    end
  end

  defp check_comp_ids(session, fields) do
    cond do
      value(fields, "49") != session.target_comp_id ->
        reject(
          9,
          "SenderCompID #{value(fields, "49")} is not this session's counterparty",
          49,
          true
        )

      value(fields, "56") != session.sender_comp_id ->
        reject(9, "TargetCompID #{value(fields, "56")} is not this session", 56, true)

      true ->
        :ok
    end
  end

  defp check_sending_time(session, fields) do
    case parse_sending_time(value(fields, "52")) do
      {:ok, sent_at} -> check_latency(session, sent_at)
      :error -> reject(6, "SendingTime (52) is not a valid UTC timestamp", 52)
    end
  end

  defp check_latency(session, sent_at) do
    max_latency = Map.get(session, :max_latency) || @default_max_latency
    drift = abs(DateTime.diff(DateTime.utc_now(), sent_at, :second))

    if drift > max_latency do
      reject(
        10,
        "SendingTime is #{drift}s from this clock, over the #{max_latency}s tolerance",
        52,
        true
      )
    else
      :ok
    end
  end

  defp parse_sending_time(
         <<year::binary-4, month::binary-2, day::binary-2, "-", hour::binary-2, ":",
           minute::binary-2, ":", second::binary-2, _fraction::binary>>
       ) do
    with {:ok, date} <- build_date(year, month, day),
         {:ok, time} <- build_time(hour, minute, second) do
      {:ok, DateTime.new!(date, time, "Etc/UTC")}
    end
  end

  defp parse_sending_time(_absent_or_malformed), do: :error

  defp build_date(year, month, day) do
    with {year, ""} <- Integer.parse(year),
         {month, ""} <- Integer.parse(month),
         {day, ""} <- Integer.parse(day),
         {:ok, date} <- Date.new(year, month, day) do
      {:ok, date}
    else
      _invalid -> :error
    end
  end

  defp build_time(hour, minute, second) do
    with {hour, ""} <- Integer.parse(hour),
         {minute, ""} <- Integer.parse(minute),
         {second, ""} <- Integer.parse(second),
         {:ok, time} <- Time.new(hour, minute, second) do
      {:ok, time}
    else
      _invalid -> :error
    end
  end

  defp tag_label(session, tag) do
    case Map.get(@header_tag_names, tag) do
      nil -> describe_tag(session, tag)
      name -> "#{name} (#{tag})"
    end
  end

  defp describe_tag(session, tag) do
    case fields_module(session).tag_to_name(tag) do
      name when is_atom(name) -> "#{name} (#{tag})"
      _unknown -> tag
    end
  end

  defp reject(reason, text, ref_tag, disconnect? \\ false) do
    {:reject, %{reason: reason, text: text, ref_tag: ref_tag, disconnect?: disconnect?}}
  end

  defp integer_tag(tag) do
    case Integer.parse(tag) do
      {number, ""} -> number
      _not_numeric -> nil
    end
  end

  defp value(fields, tag) do
    case List.keyfind(fields, tag, 0) do
      {^tag, value} -> value
      nil -> nil
    end
  end

  defp fields_module(%{spec_modules: [fields_module, _groups, _messages | _rest]}),
    do: fields_module

  defp messages_module(%{spec_modules: [_fields, _groups, messages_module | _rest]}),
    do: messages_module
end
