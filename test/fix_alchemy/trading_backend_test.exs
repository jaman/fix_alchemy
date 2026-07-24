defmodule FixAlchemy.TradingBackendTest do
  use ExUnit.Case, async: true

  alias FixAlchemy.TradingBackend

  describe "configured_sessions/1" do
    test "trading fields alone configure a single trading session" do
      config = [host: "fix.example.com", port: 4017, sender_comp_id: "client1"]

      assert TradingBackend.configured_sessions(config) == [:trading]
    end

    test "market data fields alone configure a single md session" do
      config = [host_md: "md.example.com", port_md: 4018, sender_comp_id_md: "md_client1"]

      assert TradingBackend.configured_sessions(config) == [:md]
    end

    test "both field groups configure both sessions" do
      config = [
        host: "fix.example.com",
        port: 4017,
        sender_comp_id: "client1",
        host_md: "md.example.com",
        port_md: 4018,
        sender_comp_id_md: "md_client1"
      ]

      assert TradingBackend.configured_sessions(config) == [:trading, :md]
    end

    test "blank strings do not count as configured" do
      config = [
        host: "fix.example.com",
        port: 4017,
        sender_comp_id: "client1",
        host_md: "",
        port_md: "",
        sender_comp_id_md: ""
      ]

      assert TradingBackend.configured_sessions(config) == [:trading]
    end

    test "an incomplete field group does not configure a session" do
      config = [host: "fix.example.com", sender_comp_id: "client1"]

      assert TradingBackend.configured_sessions(config) == []
    end
  end
end
