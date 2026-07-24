defmodule FixAlchemy.MessageStore do
  @moduledoc """
  Storage for sent messages so a session can answer a ResendRequest.

  Only sessions with `:sequence_recovery` enabled store anything. Implement
  this behaviour and pass the module as `:message_store` to back a session
  with durable storage — recovery across a process restart, rather than only
  across a reconnect, requires a store that outlives the client process.

  `FixAlchemy.MessageStore.Memory` is the default: fast, per-session, and
  discarded when the session ends.
  """

  @type t :: term()

  @doc "Create an empty store for a session."
  @callback new(opts :: keyword()) :: t()

  @doc "Record an outbound message under its MsgSeqNum."
  @callback put(store :: t(), seq :: pos_integer(), message :: binary()) :: t()

  @doc """
  Fetch stored messages in the inclusive range, ascending by sequence number.

  Missing sequence numbers are simply absent from the result; the caller
  gap-fills them.
  """
  @callback fetch_range(store :: t(), begin_seq :: pos_integer(), end_seq :: pos_integer()) ::
              [{pos_integer(), binary()}]

  @doc "Drop everything, as a sequence reset requires."
  @callback reset(store :: t()) :: t()
end
