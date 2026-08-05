defmodule FixAlchemy.Server.Logon do
  @moduledoc """
  Matching an inbound Logon to one of an acceptor's configured sessions.

  An acceptor learns who is calling from the Logon itself, so the first message
  on a new connection decides which session the connection becomes, or that it
  becomes none and is refused. `establish/3` makes that decision and performs no
  IO, so it can be exercised on its own.

  Comp ids are read from the initiator's point of view: the Logon's
  SenderCompID (49) is the session's `:target_comp_id`, and its TargetCompID
  (56) is the session's `:sender_comp_id`.

  ## Session configuration

  Each entry of `sessions` is a keyword list or map carrying at least
  `:sender_comp_id` and `:target_comp_id`. Everything else it holds is returned
  untouched in `match.session`, so a caller can put `:connection_id`,
  `:handlers` or any other per-session setting there.

  Declaring `:username` and `:password` on a session requires the Logon to
  carry matching Username (553) and Password (554). Passing an `:authenticate`
  function in `opts` replaces that check for every session; it receives the
  session and the Logon's fields and returns `:ok` or `{:error, text}`.
  """

  @type session :: keyword() | map()
  @type match :: %{
          session: session(),
          heartbeat_interval: pos_integer(),
          msg_seq_num: pos_integer(),
          reset_sequence?: boolean()
        }

  @doc """
  Decide whether a Logon may open a session.

  `fields` is the Logon as `FixAlchemy.Parser.split_fields/1` returns it.

  ## Options

    * `:fix_version` - the BeginString the acceptor speaks; when set, a Logon
      carrying any other is refused
    * `:authenticate` - a two-argument function replacing credential checking

  Returns `{:ok, match}`, or `{:reject, text}` carrying the Text (58) to send
  in the refusing Logout.
  """
  @spec establish([{binary(), binary()}], [session()], keyword()) ::
          {:ok, match()} | {:reject, binary()}
  def establish(fields, sessions, opts) do
    with :ok <- check_msg_type(fields),
         :ok <- check_begin_string(fields, opts),
         {:ok, session} <- match_session(fields, sessions),
         {:ok, heartbeat_interval} <- heartbeat_interval(fields),
         :ok <- authenticate(session, fields, opts) do
      {:ok,
       %{
         session: session,
         heartbeat_interval: heartbeat_interval,
         msg_seq_num: msg_seq_num(fields),
         reset_sequence?: value(fields, "141") == "Y"
       }}
    end
  end

  defp check_msg_type(fields) do
    case value(fields, "35") do
      "A" -> :ok
      other -> {:reject, "First message must be a Logon, received #{inspect(other)}"}
    end
  end

  defp check_begin_string(fields, opts) do
    expected = Keyword.get(opts, :fix_version)
    received = value(fields, "8")

    if is_nil(expected) or expected == received do
      :ok
    else
      {:reject, "BeginString #{received} is not supported, this acceptor speaks #{expected}"}
    end
  end

  defp match_session(fields, sessions) do
    sender = value(fields, "49")
    target = value(fields, "56")

    case Enum.find(sessions, &claims?(&1, sender, target)) do
      nil -> {:reject, unmatched_text(sessions, sender, target)}
      session -> {:ok, session}
    end
  end

  defp claims?(session, sender, target) do
    get(session, :sender_comp_id) == target and get(session, :target_comp_id) == sender
  end

  defp unmatched_text(sessions, sender, target) do
    if Enum.any?(sessions, &(get(&1, :sender_comp_id) == target)) do
      "SenderCompID #{sender} is not the counterparty configured for #{target}"
    else
      "No session is configured for TargetCompID #{target}"
    end
  end

  defp heartbeat_interval(fields) do
    case value(fields, "108") do
      nil ->
        {:reject, "HeartBtInt (108) is required in a Logon"}

      raw ->
        case Integer.parse(raw) do
          {seconds, ""} when seconds > 0 -> {:ok, seconds}
          _invalid -> {:reject, "HeartBtInt #{raw} is not a positive number of seconds"}
        end
    end
  end

  defp authenticate(session, fields, opts) do
    case Keyword.get(opts, :authenticate) do
      nil -> check_declared_credentials(session, fields)
      authenticate -> normalize_authentication(authenticate.(session, fields))
    end
  end

  defp normalize_authentication(:ok), do: :ok
  defp normalize_authentication({:error, text}), do: {:reject, text}
  defp normalize_authentication({:reject, text}), do: {:reject, text}

  defp check_declared_credentials(session, fields) do
    case {get(session, :username), get(session, :password)} do
      {nil, nil} ->
        :ok

      {username, password} ->
        if value(fields, "553") == username and value(fields, "554") == password do
          :ok
        else
          {:reject, "Logon credentials do not match this session"}
        end
    end
  end

  defp msg_seq_num(fields) do
    case Integer.parse(value(fields, "34") || "") do
      {seq, ""} -> seq
      _absent_or_invalid -> 1
    end
  end

  defp get(session, key) when is_map(session), do: Map.get(session, key)
  defp get(session, key), do: Keyword.get(session, key)

  defp value(fields, tag) do
    case List.keyfind(fields, tag, 0) do
      {^tag, value} -> value
      nil -> nil
    end
  end
end
