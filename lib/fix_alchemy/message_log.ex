defmodule FixAlchemy.MessageLog do
  @moduledoc """
  A bounded record of the raw messages a session sent and received.

  The log is off unless a session is started with `message_log: true`, and
  costs nothing while off. When on, a session keeps its most recent
  `limit/0` messages in each direction combined, oldest discarded first, so the
  memory a session can hold is fixed no matter how long it runs.

  Entries are the bytes as they went on and came off the wire, with SOH intact.
  Use `entries/1` to read them newest first.
  """

  @table :fix_alchemy_message_log
  @limit 500

  @type direction :: :in | :out
  @type entry :: %{
          direction: direction(),
          raw: binary(),
          at: DateTime.t(),
          session_name: FixAlchemy.SessionConfig.name()
        }

  @doc "How many messages a session retains."
  @spec limit() :: pos_integer()
  def limit, do: @limit

  @doc false
  @spec init() :: :ok
  def init do
    case :ets.whereis(@table) do
      :undefined ->
        :ets.new(@table, [:named_table, :public, :set, write_concurrency: true])
        :ok

      _existing ->
        :ok
    end
  end

  @doc """
  Record one message for `connection_id`.

  A no-op when the log holds nothing for the connection, which is the case
  unless the session enabled it.
  """
  @spec record(binary() | nil, direction(), binary(), FixAlchemy.SessionConfig.name()) :: :ok
  def record(nil, _direction, _raw, _session_name), do: :ok

  def record(connection_id, direction, raw, session_name) do
    entry = %{direction: direction, raw: raw, at: DateTime.utc_now(), session_name: session_name}

    case :ets.lookup(@table, connection_id) do
      [{^connection_id, entries}] ->
        :ets.insert(@table, {connection_id, Enum.take([entry | entries], @limit)})
        :ok

      [] ->
        :ok
    end
  rescue
    ArgumentError -> :ok
  end

  @doc "Begin recording for `connection_id`, discarding anything already held."
  @spec enable(binary()) :: :ok
  def enable(connection_id) do
    init()
    :ets.insert(@table, {connection_id, []})
    :ok
  end

  @doc "Stop recording for `connection_id` and discard what it held."
  @spec disable(binary()) :: :ok
  def disable(connection_id) do
    init()
    :ets.delete(@table, connection_id)
    :ok
  end

  @doc "Whether `connection_id` is recording."
  @spec enabled?(binary()) :: boolean()
  def enabled?(connection_id) do
    init()
    :ets.member(@table, connection_id)
  end

  @doc "The messages held for `connection_id`, newest first."
  @spec entries(binary()) :: [entry()]
  def entries(connection_id) do
    init()

    case :ets.lookup(@table, connection_id) do
      [{^connection_id, entries}] -> entries
      [] -> []
    end
  end

  @doc "Discard what `connection_id` holds, without stopping the recording."
  @spec clear(binary()) :: :ok
  def clear(connection_id) do
    init()
    if enabled?(connection_id), do: :ets.insert(@table, {connection_id, []})
    :ok
  end

  @doc """
  Render an entry's bytes with SOH shown as `|`, for display.
  """
  @spec printable(binary()) :: binary()
  def printable(raw), do: String.replace(raw, <<1>>, "|")
end
