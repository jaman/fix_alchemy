defmodule FixAlchemy.SessionStore.Ets do
  @moduledoc """
  `FixAlchemy.SessionStore` held in an ETS table.

  Sequence numbers survive the session process, its supervisor, and the
  connection. They do not survive the node.

  Every `record_outbound/2` and `record_inbound/2` writes to the table before
  returning.

  ## Options

    * `:table` - the table name, default `:fix_alchemy_session_store`. Created
      on first use if it does not exist.
  """

  @behaviour FixAlchemy.SessionStore

  alias FixAlchemy.SessionStore

  @default_table :fix_alchemy_session_store

  @impl true
  def open(key, opts) do
    table = Keyword.get(opts, :table, @default_table)
    ensure_table(table)
    {:ok, {table, key}}
  end

  @impl true
  def load({table, key}) do
    case :ets.lookup(table, key) do
      [{^key, sequences}] -> sequences
      [] -> SessionStore.initial()
    end
  end

  @impl true
  def record_outbound({table, key} = handle, seq) do
    write(table, key, %{load(handle) | next_outbound: seq + 1})
  end

  @impl true
  def record_inbound({table, key} = handle, seq) do
    write(table, key, %{load(handle) | expected_inbound: seq + 1})
  end

  @impl true
  def reset({table, key}) do
    write(table, key, SessionStore.initial())
  end

  @impl true
  def close(_handle), do: :ok

  @doc "Forget every session held in `table`."
  @spec clear(atom()) :: :ok
  def clear(table \\ @default_table) do
    ensure_table(table)
    :ets.delete_all_objects(table)
    :ok
  end

  defp write(table, key, sequences) do
    :ets.insert(table, {key, sequences})
    :ok
  end

  defp ensure_table(table) do
    case :ets.whereis(table) do
      :undefined ->
        :ets.new(table, [:named_table, :public, :set, write_concurrency: true])
        :ok

      _existing ->
        :ok
    end
  rescue
    ArgumentError -> :ok
  end
end
