defmodule FixAlchemy.SessionStatusTest do
  use ExUnit.Case, async: false

  alias FixAlchemy.SessionStatus

  test "put and get round-trip per session" do
    SessionStatus.put("conn-1", :trading, :logged_in)
    SessionStatus.put("conn-1", :md, :down, "Logon rejected")

    assert %{state: :logged_in, error: nil} = SessionStatus.get("conn-1", :trading)
    assert %{state: :down, error: "Logon rejected"} = SessionStatus.get("conn-1", :md)
  end

  test "get returns nil for unknown sessions" do
    assert SessionStatus.get("missing", :trading) == nil
  end

  test "put ignores nil connection ids" do
    assert SessionStatus.put(nil, :trading, :connected) == :ok
  end

  test "mark_down does not overwrite an existing down status" do
    SessionStatus.put("conn-2", :trading, :down, "Logon rejected: wrong password")
    SessionStatus.mark_down("conn-2", :trading, :tcp_closed)

    assert %{state: :down, error: "Logon rejected: wrong password"} =
             SessionStatus.get("conn-2", :trading)
  end

  test "mark_down records the reason when the session was up" do
    SessionStatus.put("conn-3", :trading, :logged_in)
    SessionStatus.mark_down("conn-3", :trading, :tcp_closed)

    assert %{state: :down, error: :tcp_closed} = SessionStatus.get("conn-3", :trading)
  end

  test "clear removes all sessions for a connection" do
    SessionStatus.put("conn-4", :trading, :connected)
    SessionStatus.put("conn-4", :md, :connected)
    SessionStatus.clear("conn-4")

    assert SessionStatus.get("conn-4", :trading) == nil
    assert SessionStatus.get("conn-4", :md) == nil
  end
end
