defmodule FixAlchemy.SessionStatus do
  @moduledoc """
  Tracks the live status of every named FIX session of a connection, including
  the last error that took a session down — e.g. the Text from a Logout
  rejecting a logon.

  Backed by a public ETS table so client processes can record transitions
  without going through this process. All operations are safe no-ops when the
  table is not running (e.g. standalone Livebook usage).
  """
  use GenServer

  @table :fix_alchemy_session_status

  @type session_name :: FixAlchemy.SessionConfig.name()
  @type session_state :: :connecting | :connected | :logged_in | :down
  @type status :: %{state: session_state(), error: term() | nil, at: DateTime.t()}

  @spec start_link(term()) :: GenServer.on_start()
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    {:ok, %{}}
  end

  @spec put(String.t() | nil, session_name(), session_state(), term() | nil) :: :ok
  def put(connection_id, session_name, state, error \\ nil)

  def put(nil, _session_name, _state, _error), do: :ok

  def put(connection_id, session_name, state, error) do
    status = %{state: state, error: error, at: DateTime.utc_now()}

    if table_running?() do
      :ets.insert(@table, {{connection_id, session_name}, status})
    end

    broadcast(connection_id, session_name, status)
    :ok
  end

  @spec mark_down(String.t() | nil, session_name(), term()) :: :ok
  def mark_down(connection_id, session_name, reason) do
    case get(connection_id, session_name) do
      %{state: :down} -> :ok
      _other -> put(connection_id, session_name, :down, reason)
    end
  end

  @spec get(String.t() | nil, session_name()) :: status() | nil
  def get(nil, _session_name), do: nil

  def get(connection_id, session_name) do
    if table_running?() do
      case :ets.lookup(@table, {connection_id, session_name}) do
        [{_key, status}] -> status
        [] -> nil
      end
    end
  end

  @doc "Every session of `connection_id` that has a recorded status, by name."
  @spec all(String.t()) :: %{session_name() => status()}
  def all(connection_id) do
    if table_running?() do
      @table
      |> :ets.match_object({{connection_id, :_}, :_})
      |> Map.new(fn {{_connection_id, name}, status} -> {name, status} end)
    else
      %{}
    end
  end

  @doc """
  Forget every session of `connection_id`.

  Broadcasts each forgotten session as `:down` with reason `:disconnected`.
  """
  @spec clear(String.t()) :: :ok
  def clear(connection_id) do
    if table_running?() do
      names = connection_id |> all() |> Map.keys()

      :ets.match_delete(@table, {{connection_id, :_}, :_})

      for name <- names do
        broadcast(connection_id, name, %{state: :down, error: :disconnected})
      end
    end

    :ok
  end

  defp table_running? do
    :ets.whereis(@table) != :undefined
  end

  defp broadcast(connection_id, session_name, status) do
    FixAlchemy.PubSub.broadcast(
      FixAlchemy.PubSub.server(),
      "connection:#{connection_id}",
      {:session_status, connection_id, session_name, status}
    )
  end
end
