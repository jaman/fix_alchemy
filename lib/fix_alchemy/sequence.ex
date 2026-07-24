defmodule FixAlchemy.Sequence do
  @moduledoc """
  Session sequence-number state for one FIX connection, both directions.

  Owns the outbound MsgSeqNum counter and, for sessions that enable
  `:sequence_recovery`, the inbound state machine: whether an arriving
  message is in order, opens a gap, is a duplicate, or is fatally low. Messages
  that arrive ahead of a gap are held here until the gap is filled, so the
  application never sees them out of order.

  Pure state — every function returns a new struct, and nothing here performs
  IO. `FixAlchemy.Client` owns an instance per session and resets it on logon
  when the session negotiates ResetSeqNumFlag.
  """

  defstruct next_outbound: 1, expected_inbound: 1, queue: %{}, resend_pending: false

  @type t :: %__MODULE__{
          next_outbound: pos_integer(),
          expected_inbound: pos_integer(),
          queue: %{pos_integer() => term()},
          resend_pending: boolean()
        }

  @type inbound_outcome ::
          {:process, t()}
          | {:queued, t()}
          | {:ignore, t()}
          | {:gap, pos_integer(), pos_integer(), t()}
          | {:too_low, pos_integer(), t()}

  @doc """
  Build sequence state starting at 1 in both directions.
  """
  @spec new() :: t()
  def new, do: %__MODULE__{}

  @doc """
  Reset both directions to 1, as a logon with ResetSeqNumFlag requires.
  """
  @spec reset(t()) :: t()
  def reset(%__MODULE__{}), do: %__MODULE__{}

  @doc """
  Take the next outbound MsgSeqNum.
  """
  @spec next_outbound(t()) :: {pos_integer(), t()}
  def next_outbound(%__MODULE__{next_outbound: seq} = sequence) do
    {seq, %{sequence | next_outbound: seq + 1}}
  end

  @doc """
  The MsgSeqNum the next outbound message will carry.
  """
  @spec peek_outbound(t()) :: pos_integer()
  def peek_outbound(%__MODULE__{next_outbound: seq}), do: seq

  @doc """
  Move the outbound counter forward, as a SequenceReset-GapFill requires.
  """
  @spec skip_outbound_to(t(), pos_integer()) :: t()
  def skip_outbound_to(%__MODULE__{next_outbound: current} = sequence, seq)
      when seq > current do
    %{sequence | next_outbound: seq}
  end

  def skip_outbound_to(sequence, _seq), do: sequence

  @doc """
  The next inbound sequence number this session expects.
  """
  @spec expected_inbound(t()) :: pos_integer()
  def expected_inbound(%__MODULE__{expected_inbound: expected}), do: expected

  @doc """
  Whether a ResendRequest is outstanding.
  """
  @spec resend_pending?(t()) :: boolean()
  def resend_pending?(%__MODULE__{resend_pending: pending}), do: pending

  @doc """
  Classify an inbound message by sequence number.

  `payload` is held verbatim when the message must wait behind a gap, so
  callers can pass the raw message and receive it back from `release/1` once
  the sequence is contiguous again.

  Returns one of:

    * `{:process, sequence}` - in order, hand it to the application
    * `{:gap, begin_seq, end_seq, sequence}` - send a ResendRequest for the range
    * `{:queued, sequence}` - held until the outstanding gap is filled
    * `{:ignore, sequence}` - already-seen message flagged PossDup
    * `{:too_low, expected, sequence}` - unrecoverable per the FIX session spec
  """
  @spec receive_inbound(t(), pos_integer(), term(), boolean()) :: inbound_outcome()
  def receive_inbound(sequence, seq, payload, poss_dup? \\ false)

  def receive_inbound(
        %__MODULE__{expected_inbound: expected} = sequence,
        seq,
        _payload,
        _poss_dup?
      )
      when seq == expected do
    {:process, %{sequence | expected_inbound: expected + 1}}
  end

  def receive_inbound(
        %__MODULE__{expected_inbound: expected, resend_pending: true} = sequence,
        seq,
        payload,
        _poss_dup?
      )
      when seq > expected do
    {:queued, %{sequence | queue: Map.put(sequence.queue, seq, payload)}}
  end

  def receive_inbound(
        %__MODULE__{expected_inbound: expected} = sequence,
        seq,
        payload,
        _poss_dup?
      )
      when seq > expected do
    sequence = %{sequence | queue: Map.put(sequence.queue, seq, payload), resend_pending: true}
    {:gap, expected, seq - 1, sequence}
  end

  def receive_inbound(sequence, _seq, _payload, true), do: {:ignore, sequence}

  def receive_inbound(%__MODULE__{expected_inbound: expected} = sequence, _seq, _payload, false) do
    {:too_low, expected, sequence}
  end

  @doc """
  Take queued messages that have become contiguous, in sequence order.

  Clears the pending-resend flag once nothing is left waiting.
  """
  @spec release(t()) :: {[term()], t()}
  def release(sequence), do: release(sequence, [])

  @doc """
  Jump the expected inbound sequence, per an inbound SequenceReset.
  """
  @spec reset_inbound_to(t(), pos_integer()) :: t()
  def reset_inbound_to(%__MODULE__{} = sequence, new_seq) do
    stale = for {seq, _payload} <- sequence.queue, seq < new_seq, do: seq
    %{sequence | expected_inbound: new_seq, queue: Map.drop(sequence.queue, stale)}
  end

  defp release(%__MODULE__{expected_inbound: expected, queue: queue} = sequence, acc) do
    case Map.pop(queue, expected) do
      {nil, _queue} ->
        sequence = %{sequence | resend_pending: sequence.resend_pending and map_size(queue) > 0}
        {Enum.reverse(acc), sequence}

      {payload, remaining} ->
        sequence = %{sequence | expected_inbound: expected + 1, queue: remaining}
        release(sequence, [payload | acc])
    end
  end
end
