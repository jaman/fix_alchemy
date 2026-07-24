defmodule FixAlchemy.SessionStatus do
  @moduledoc """
  Tracks the live status of each FIX session (trading and market data) per
  connection, including the last error that took a session down — e.g. the
  Text from a Logout rejecting a logon.

  Backed by a public ETS table so client processes can record transitions
  without going through this process. All operations are safe no-ops when the
  table is not running (e.g. standalone Livebook usage).
  """
  use GenServer

  @compile {:no_warn_undefined, [Phoenix.PubSub]}

  @table :fix_alchemy_session_status

  @type session_type :: :trading | :md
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

  @spec put(String.t() | nil, session_type(), session_state(), term() | nil) :: :ok
  def put(connection_id, session_type, state, error \\ nil)

  def put(nil, _session_type, _state, _error), do: :ok

  def put(connection_id, session_type, state, error) do
    status = %{state: state, error: error, at: DateTime.utc_now()}

    if table_running?() do
      :ets.insert(@table, {{connection_id, session_type}, status})
    end

    broadcast(connection_id, session_type, status)
    :ok
  end

  @spec mark_down(String.t() | nil, session_type(), term()) :: :ok
  def mark_down(connection_id, session_type, reason) do
    case get(connection_id, session_type) do
      %{state: :down} -> :ok
      _other -> put(connection_id, session_type, :down, reason)
    end
  end

  @spec get(String.t() | nil, session_type()) :: status() | nil
  def get(nil, _session_type), do: nil

  def get(connection_id, session_type) do
    if table_running?() do
      case :ets.lookup(@table, {connection_id, session_type}) do
        [{_key, status}] -> status
        [] -> nil
      end
    end
  end

  @spec clear(String.t()) :: :ok
  def clear(connection_id) do
    if table_running?() do
      :ets.match_delete(@table, {{connection_id, :_}, :_})
    end

    :ok
  end

  defp table_running? do
    :ets.whereis(@table) != :undefined
  end

  defp broadcast(connection_id, session_type, status) do
    if Code.ensure_loaded?(Phoenix.PubSub) and Process.whereis(TradeAlchemy.PubSub) do
      Phoenix.PubSub.broadcast(
        TradeAlchemy.PubSub,
        "connection:#{connection_id}",
        {:session_status, connection_id, session_type, status}
      )
    end

    :ok
  end
end
