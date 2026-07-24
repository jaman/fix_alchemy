defmodule FixAlchemy.MessageStore.Memory do
  @moduledoc """
  In-memory `FixAlchemy.MessageStore`, held in the client's own state.

  Keeps the most recent `:max_messages` sent messages (default 10_000) so a
  ResendRequest can be answered without unbounded growth on a long-lived
  session. Sequence numbers older than the window are gap-filled instead of
  replayed.
  """

  @behaviour FixAlchemy.MessageStore

  @default_max_messages 10_000

  defstruct messages: %{}, max_messages: @default_max_messages

  @type t :: %__MODULE__{
          messages: %{pos_integer() => binary()},
          max_messages: pos_integer()
        }

  @impl true
  def new(opts \\ []) do
    %__MODULE__{max_messages: Keyword.get(opts, :max_messages, @default_max_messages)}
  end

  @impl true
  def put(%__MODULE__{} = store, seq, message) do
    %{store | messages: Map.put(store.messages, seq, message)}
    |> trim()
  end

  @impl true
  def fetch_range(%__MODULE__{messages: messages}, begin_seq, end_seq) do
    messages
    |> Enum.filter(fn {seq, _message} -> seq >= begin_seq and seq <= end_seq end)
    |> Enum.sort_by(&elem(&1, 0))
  end

  @impl true
  def reset(%__MODULE__{} = store), do: %{store | messages: %{}}

  defp trim(%__MODULE__{messages: messages, max_messages: max} = store)
       when map_size(messages) > max do
    drop_count = map_size(messages) - max

    stale =
      messages
      |> Map.keys()
      |> Enum.sort()
      |> Enum.take(drop_count)

    %{store | messages: Map.drop(messages, stale)}
  end

  defp trim(store), do: store
end
