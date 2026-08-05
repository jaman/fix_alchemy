defmodule FixAlchemy.Server.LogonTest do
  use ExUnit.Case, async: true

  alias FixAlchemy.Server.Logon

  @sessions [
    [
      sender_comp_id: "ACCEPTOR",
      target_comp_id: "INITIATOR",
      connection_id: "acme"
    ],
    [
      sender_comp_id: "ACCEPTOR_MD",
      target_comp_id: "INITIATOR",
      connection_id: "acme_md",
      username: "trader",
      password: "secret"
    ]
  ]

  defp logon(overrides \\ []) do
    base = [
      {"8", "FIX.4.4"},
      {"35", "A"},
      {"34", "1"},
      {"49", "INITIATOR"},
      {"56", "ACCEPTOR"},
      {"52", "20260805-12:00:00.000"},
      {"98", "0"},
      {"108", "30"}
    ]

    Enum.reduce(overrides, base, fn {tag, value}, fields ->
      case value do
        nil -> List.keydelete(fields, tag, 0)
        value -> List.keystore(fields, tag, 0, {tag, to_string(value)})
      end
    end)
  end

  describe "matching a configured session" do
    test "matches on the comp id pair, reading them from the initiator's view" do
      assert {:ok, match} = Logon.establish(logon(), @sessions, [])
      assert match.session[:connection_id] == "acme"
      assert match.heartbeat_interval == 30
    end

    test "rejects comp ids no configured session claims" do
      assert {:reject, text} = Logon.establish(logon([{"56", "NOBODY"}]), @sessions, [])
      assert text =~ "NOBODY"
    end

    test "rejects a SenderCompID the matched session does not expect" do
      assert {:reject, text} = Logon.establish(logon([{"49", "STRANGER"}]), @sessions, [])
      assert text =~ "STRANGER"
    end
  end

  describe "message shape" do
    test "rejects a first message that is not a Logon" do
      assert {:reject, text} = Logon.establish(logon([{"35", "0"}]), @sessions, [])
      assert text =~ "Logon"
    end

    test "rejects a BeginString the session does not speak" do
      fields = logon([{"8", "FIX.4.2"}])

      assert {:reject, text} = Logon.establish(fields, @sessions, fix_version: "FIX.4.4")
      assert text =~ "FIX.4.2"
    end

    test "rejects a missing HeartBtInt" do
      assert {:reject, text} = Logon.establish(logon([{"108", nil}]), @sessions, [])
      assert text =~ "HeartBtInt"
    end

    test "rejects a HeartBtInt that is not a number" do
      assert {:reject, text} = Logon.establish(logon([{"108", "soon"}]), @sessions, [])
      assert text =~ "HeartBtInt"
    end
  end

  describe "sequence negotiation" do
    test "reports the sequence number the logon carried" do
      assert {:ok, match} = Logon.establish(logon([{"34", "7"}]), @sessions, [])
      assert match.msg_seq_num == 7
      refute match.reset_sequence?
    end

    test "reports a requested reset" do
      assert {:ok, match} = Logon.establish(logon([{"141", "Y"}]), @sessions, [])
      assert match.reset_sequence?
    end
  end

  describe "credentials" do
    defp md_logon(overrides) do
      logon([{"56", "ACCEPTOR_MD"}] ++ overrides)
    end

    test "accepts a session whose declared credentials match" do
      fields = md_logon([{"553", "trader"}, {"554", "secret"}])

      assert {:ok, match} = Logon.establish(fields, @sessions, [])
      assert match.session[:connection_id] == "acme_md"
    end

    test "rejects a wrong password" do
      fields = md_logon([{"553", "trader"}, {"554", "wrong"}])

      assert {:reject, text} = Logon.establish(fields, @sessions, [])
      assert text =~ "credentials"
    end

    test "rejects missing credentials the session requires" do
      assert {:reject, text} = Logon.establish(md_logon([]), @sessions, [])
      assert text =~ "credentials"
    end

    test "a session declaring none needs none" do
      assert {:ok, _match} = Logon.establish(logon(), @sessions, [])
    end

    test "an authenticate function overrides declared credentials" do
      authenticate = fn _session, fields ->
        if List.keyfind(fields, "553", 0) == {"553", "vip"} do
          :ok
        else
          {:error, "not on the list"}
        end
      end

      opts = [authenticate: authenticate]

      assert {:ok, _match} = Logon.establish(md_logon([{"553", "vip"}]), @sessions, opts)

      assert {:reject, "not on the list"} =
               Logon.establish(md_logon([{"553", "no"}]), @sessions, opts)
    end
  end
end
