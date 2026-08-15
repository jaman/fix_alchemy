defmodule FixAlchemy.MessageStore.Dets do
  @moduledoc """
  `FixAlchemy.MessageStore` backed by a DETS file.

  Sent messages survive the session process, the connection, and the node, so a
  session that resumes its sequence numbering through `FixAlchemy.SessionStore`
  can answer a ResendRequest with the original messages rather than gap-filling
  them.

  One file per session, named for the session's identity — BeginString,
  SenderCompID, TargetCompID — so two sessions never share storage.

  ## Options

    * `:dir` - directory the files live in (required). It is created if absent.
    * `:session_key` - supplied by the engine; a caller does not set it.

  ```elixir
  FixAlchemy.Server.start_link(
    sequence_recovery: true,
    message_store: FixAlchemy.MessageStore.Dets,
    message_store_opts: [dir: "/var/lib/my_app/fix"],
    # ...
  )
  ```

  Nothing is trimmed: a file holds every message sent since the last sequence
  reset. A session that never resets grows without bound, so a venue running
  continuously should reset on logon or prune the directory between trading
  days.
  """

  @behaviour FixAlchemy.MessageStore

  defstruct [:table]

  @type t :: %__MODULE__{table: term()}

  @impl true
  def new(opts) do
    dir = Keyword.get(opts, :dir) || raise ArgumentError, missing_dir()
    key = Keyword.get(opts, :session_key, :unkeyed)

    File.mkdir_p!(dir)
    path = Path.join(dir, filename(key))

    case :dets.open_file({__MODULE__, key}, file: String.to_charlist(path), type: :set) do
      {:ok, table} ->
        %__MODULE__{table: table}

      {:error, reason} ->
        raise "FixAlchemy.MessageStore.Dets could not open #{path}: #{inspect(reason)}"
    end
  end

  @impl true
  def put(%__MODULE__{table: table} = store, seq, message) do
    :dets.insert(table, {seq, message})
    store
  end

  @impl true
  def fetch_range(%__MODULE__{table: table}, begin_seq, end_seq) do
    table
    |> :dets.select([
      {{:"$1", :"$2"}, [{:>=, :"$1", begin_seq}, {:"=<", :"$1", end_seq}], [{{:"$1", :"$2"}}]}
    ])
    |> Enum.sort_by(&elem(&1, 0))
  end

  @impl true
  def reset(%__MODULE__{table: table} = store) do
    :dets.delete_all_objects(table)
    store
  end

  @doc "Close the file. The engine's process closes it by exiting."
  @spec close(t()) :: :ok
  def close(%__MODULE__{table: table}), do: :dets.close(table)

  defp filename({begin_string, sender, target}) do
    "#{sanitise(begin_string)}-#{sanitise(sender)}-#{sanitise(target)}.dets"
  end

  defp filename(other), do: "#{sanitise(to_string(other))}.dets"

  defp sanitise(value) do
    value
    |> to_string()
    |> String.replace(~r/[^A-Za-z0-9_.-]/, "_")
  end

  defp missing_dir do
    """
    FixAlchemy.MessageStore.Dets requires a directory to write to:

        message_store_opts: [dir: "/var/lib/my_app/fix"]
    """
  end
end
