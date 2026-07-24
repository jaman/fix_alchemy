defmodule FixAlchemy.SequenceTest do
  use ExUnit.Case, async: true

  alias FixAlchemy.Sequence

  describe "outbound" do
    test "hands out consecutive sequence numbers" do
      {1, sequence} = Sequence.next_outbound(Sequence.new())
      {2, sequence} = Sequence.next_outbound(sequence)

      assert Sequence.peek_outbound(sequence) == 3
    end

    test "skips forward for a gap fill but never backwards" do
      {1, sequence} = Sequence.next_outbound(Sequence.new())

      assert Sequence.skip_outbound_to(sequence, 10) |> Sequence.peek_outbound() == 10
      assert Sequence.skip_outbound_to(sequence, 1) |> Sequence.peek_outbound() == 2
    end

    test "reset returns both directions to 1" do
      {1, sequence} = Sequence.next_outbound(Sequence.new())
      {:process, sequence} = Sequence.receive_inbound(sequence, 1, :payload)

      sequence = Sequence.reset(sequence)

      assert Sequence.peek_outbound(sequence) == 1
      assert Sequence.expected_inbound(sequence) == 1
    end
  end

  describe "inbound in order" do
    test "accepts consecutive sequence numbers" do
      {:process, sequence} = Sequence.receive_inbound(Sequence.new(), 1, :payload)
      {:process, sequence} = Sequence.receive_inbound(sequence, 2, :payload)

      assert Sequence.expected_inbound(sequence) == 3
    end
  end

  describe "inbound gaps" do
    test "reports the missing range on the first out-of-order message" do
      {:process, sequence} = Sequence.receive_inbound(Sequence.new(), 1, :payload)

      assert {:gap, 2, 4, sequence} = Sequence.receive_inbound(sequence, 5, :payload)
      assert Sequence.expected_inbound(sequence) == 2
      assert Sequence.resend_pending?(sequence)
    end

    test "queues further messages while a resend is pending" do
      {:process, sequence} = Sequence.receive_inbound(Sequence.new(), 1, :payload)
      {:gap, _begin, _end, sequence} = Sequence.receive_inbound(sequence, 5, :payload)

      assert {:queued, sequence} = Sequence.receive_inbound(sequence, 6, :payload)
      assert Sequence.expected_inbound(sequence) == 2
    end

    test "releases queued messages in order once the gap is filled" do
      {:process, sequence} = Sequence.receive_inbound(Sequence.new(), 1, :payload)
      {:gap, _begin, _end, sequence} = Sequence.receive_inbound(sequence, 4, :payload_4)
      {:queued, sequence} = Sequence.receive_inbound(sequence, 5, :payload_5)

      {:process, sequence} = Sequence.receive_inbound(sequence, 2, :payload)
      assert {[], sequence} = Sequence.release(sequence)

      {:process, sequence} = Sequence.receive_inbound(sequence, 3, :payload)
      {released, sequence} = Sequence.release(sequence)

      assert released == [:payload_4, :payload_5]
      assert Sequence.expected_inbound(sequence) == 6
      refute Sequence.resend_pending?(sequence)
    end
  end

  describe "inbound duplicates and low sequence numbers" do
    test "ignores an already-seen message flagged PossDup" do
      {:process, sequence} = Sequence.receive_inbound(Sequence.new(), 1, :payload)
      {:process, sequence} = Sequence.receive_inbound(sequence, 2, :payload)

      assert {:ignore, sequence} = Sequence.receive_inbound(sequence, 1, :dup, true)
      assert Sequence.expected_inbound(sequence) == 3
    end

    test "reports a low sequence number without PossDup as fatal" do
      {:process, sequence} = Sequence.receive_inbound(Sequence.new(), 1, :payload)
      {:process, sequence} = Sequence.receive_inbound(sequence, 2, :payload)

      assert {:too_low, 3, _sequence} = Sequence.receive_inbound(sequence, 1, :payload)
    end
  end

  describe "inbound sequence reset" do
    test "jumps the expected sequence forward" do
      {:process, sequence} = Sequence.receive_inbound(Sequence.new(), 1, :payload)
      sequence = Sequence.reset_inbound_to(sequence, 10)

      assert Sequence.expected_inbound(sequence) == 10
      assert {:process, _sequence} = Sequence.receive_inbound(sequence, 10, :payload)
    end

    test "clears a pending resend when the reset closes the gap" do
      {:process, sequence} = Sequence.receive_inbound(Sequence.new(), 1, :payload)
      {:gap, _begin, _end, sequence} = Sequence.receive_inbound(sequence, 5, :payload_5)

      sequence = Sequence.reset_inbound_to(sequence, 5)
      {released, sequence} = Sequence.release(sequence)

      assert released == [:payload_5]
      refute Sequence.resend_pending?(sequence)
      assert Sequence.expected_inbound(sequence) == 6
    end
  end
end
