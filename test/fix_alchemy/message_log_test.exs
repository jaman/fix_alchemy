defmodule FixAlchemy.MessageLogTest do
  use ExUnit.Case, async: false

  alias FixAlchemy.MessageLog

  setup do
    connection_id = "log-#{System.unique_integer([:positive])}"
    on_exit(fn -> MessageLog.disable(connection_id) end)
    {:ok, connection_id: connection_id}
  end

  test "records nothing until a connection turns it on", %{connection_id: connection_id} do
    refute MessageLog.enabled?(connection_id)

    :ok = MessageLog.record(connection_id, :out, "8=FIX.4.4", :trading)

    assert MessageLog.entries(connection_id) == []
  end

  test "keeps both directions newest first once on", %{connection_id: connection_id} do
    :ok = MessageLog.enable(connection_id)

    :ok = MessageLog.record(connection_id, :out, "logon", :trading)
    :ok = MessageLog.record(connection_id, :in, "logon ack", :trading)

    assert [%{direction: :in, raw: "logon ack"}, %{direction: :out, raw: "logon"}] =
             MessageLog.entries(connection_id)
  end

  test "discards the oldest beyond the limit", %{connection_id: connection_id} do
    :ok = MessageLog.enable(connection_id)

    for n <- 1..(MessageLog.limit() + 25) do
      MessageLog.record(connection_id, :out, "msg-#{n}", :trading)
    end

    entries = MessageLog.entries(connection_id)

    assert length(entries) == MessageLog.limit()
    assert List.first(entries).raw == "msg-#{MessageLog.limit() + 25}"
    assert List.last(entries).raw == "msg-26"
  end

  test "clearing keeps recording", %{connection_id: connection_id} do
    :ok = MessageLog.enable(connection_id)
    :ok = MessageLog.record(connection_id, :out, "before", :trading)
    :ok = MessageLog.clear(connection_id)

    assert MessageLog.entries(connection_id) == []
    assert MessageLog.enabled?(connection_id)

    :ok = MessageLog.record(connection_id, :out, "after", :trading)
    assert [%{raw: "after"}] = MessageLog.entries(connection_id)
  end

  test "turning it off discards what it held", %{connection_id: connection_id} do
    :ok = MessageLog.enable(connection_id)
    :ok = MessageLog.record(connection_id, :out, "held", :trading)
    :ok = MessageLog.disable(connection_id)

    refute MessageLog.enabled?(connection_id)
    assert MessageLog.entries(connection_id) == []
  end

  test "a session without a connection id records nothing" do
    assert MessageLog.record(nil, :out, "anything", :trading) == :ok
  end

  test "shows SOH as a separator for display" do
    assert MessageLog.printable("8=FIX.4.4" <> <<1>> <> "35=A" <> <<1>>) == "8=FIX.4.4|35=A|"
  end
end
