defmodule FixAlchemy.SessionConfigTest do
  use ExUnit.Case, async: true

  alias FixAlchemy.SessionConfig

  describe "configs listing their sessions" do
    test "a session carries its name, comp id and roles, and inherits the rest" do
      config = [
        host: "fix.example.com",
        port: 5001,
        target_comp_id: "VENUE",
        sessions: [%{name: "order", roles: ["trading"], sender_comp_id: "ACME_ORD"}]
      ]

      assert [session] = SessionConfig.from_connection_config(config)
      assert session.name == "order"
      assert session.sender_comp_id == "ACME_ORD"
      assert session.overrides == []
    end

    test "an override replaces the shared setting for that session only" do
      config = [
        host: "fix.example.com",
        port: 5001,
        sessions: [
          %{name: "order", roles: ["trading"], sender_comp_id: "ACME_ORD"},
          %{
            name: "quote",
            roles: ["market_data"],
            sender_comp_id: "ACME_MD",
            overrides: %{"port" => "5002"}
          }
        ]
      ]

      assert [order, quote_session] = SessionConfig.from_connection_config(config)
      assert order.overrides == []
      assert quote_session.overrides == [port: 5002]

      assert SessionConfig.session_opts(quote_session, host: "fix.example.com", port: 5001)[:port] ==
               5002
    end

    test "an override holding the shared value is kept" do
      config = [
        host: "fix.example.com",
        port: 5001,
        sessions: [
          %{
            name: "order",
            sender_comp_id: "ACME",
            overrides: %{"host" => "fix.example.com"}
          }
        ]
      ]

      assert [session] = SessionConfig.from_connection_config(config)
      assert session.overrides == [host: "fix.example.com"]
    end

    test "overrides written flat alongside the session's own fields are read too" do
      config = [
        host: "fix.example.com",
        port: 5001,
        sessions: [
          %{"name" => "quote", "sender_comp_id" => "ACME_MD", "host" => "md.example.com"}
        ]
      ]

      assert [session] = SessionConfig.from_connection_config(config)
      assert session.overrides == [host: "md.example.com"]
    end

    test "a setting nothing recognises is dropped" do
      config = [
        host: "fix.example.com",
        port: 5001,
        sessions: [%{"name" => "order", "sender_comp_id" => "ACME", "nonsense_setting" => "x"}]
      ]

      assert [session] = SessionConfig.from_connection_config(config)
      assert session.overrides == []
    end

    test "a session without its own comp id is dropped" do
      config = [host: "fix.example.com", port: 5001, sessions: [%{name: "order"}]]

      assert SessionConfig.from_connection_config(config) == []
    end

    test "a session whose host and port resolve to nothing is dropped" do
      config = [sessions: [%{name: "order", sender_comp_id: "ACME"}]]

      assert SessionConfig.from_connection_config(config) == []
    end

    test "a blank name becomes the session's position, and repeats are suffixed" do
      config = [
        host: "fix.example.com",
        port: 5001,
        sessions: [
          %{name: "", sender_comp_id: "A"},
          %{name: "ops", sender_comp_id: "B"},
          %{name: "ops", sender_comp_id: "C"}
        ]
      ]

      assert ["session1", "ops", "ops-2"] =
               config |> SessionConfig.from_connection_config() |> Enum.map(& &1.name)
    end

    test "a config may declare more than two sessions" do
      config = [
        host: "fix.example.com",
        port: 5001,
        sessions: [
          %{name: "order", roles: ["trading"], sender_comp_id: "A"},
          %{name: "quote", roles: ["market_data"], sender_comp_id: "B"},
          %{name: "dropcopy", roles: ["drop_copy"], sender_comp_id: "C"},
          %{name: "ops", roles: ["ops"], sender_comp_id: "D"}
        ]
      ]

      sessions = SessionConfig.from_connection_config(config)

      assert length(sessions) == 4
      assert {:ok, %{name: "dropcopy"}} = SessionConfig.resolve(sessions, :drop_copy)
    end
  end

  describe "roles" do
    test "a session declaring no role serves trading" do
      config = [host: "h", port: 1, sessions: [%{name: "one", sender_comp_id: "A"}]]

      assert [%{roles: [:trading, :market_data]}] = SessionConfig.from_connection_config(config)
    end

    test "market data rides the trading session when nothing declares it" do
      config = [
        host: "h",
        port: 1,
        sessions: [
          %{name: "order", roles: ["trading"], sender_comp_id: "A"},
          %{name: "ops", roles: ["ops"], sender_comp_id: "B"}
        ]
      ]

      assert [order, ops] = SessionConfig.from_connection_config(config)
      assert order.roles == [:trading, :market_data]
      assert ops.roles == [:ops]
    end

    test "a session declaring market data keeps it to itself" do
      config = [
        host: "h",
        port: 1,
        sessions: [
          %{name: "order", roles: ["trading"], sender_comp_id: "A"},
          %{name: "quote", roles: ["market_data"], sender_comp_id: "B"}
        ]
      ]

      assert [%{roles: [:trading]}, %{roles: [:market_data]}] =
               SessionConfig.from_connection_config(config)
    end

    test "an unknown role is dropped" do
      config = [
        host: "h",
        port: 1,
        sessions: [%{name: "one", roles: ["trading", "nonsense"], sender_comp_id: "A"}]
      ]

      assert [%{roles: [:trading, :market_data]}] = SessionConfig.from_connection_config(config)
    end

    test "resolve falls back to a trading session for a role nothing declares" do
      config = [host: "h", port: 1, sessions: [%{name: "one", sender_comp_id: "A"}]]
      sessions = SessionConfig.from_connection_config(config)

      assert {:ok, %{name: "one"}} = SessionConfig.resolve(sessions, :drop_copy)
    end

    test "resolve fails when no session serves the role or trading" do
      config = [
        host: "h",
        port: 1,
        sessions: [%{name: "quote", roles: ["market_data"], sender_comp_id: "A"}]
      ]

      assert :error =
               config |> SessionConfig.from_connection_config() |> SessionConfig.resolve(:trading)
    end
  end

  describe "configs stored before sessions were listed" do
    test "the flat trading group becomes the trading session" do
      config = [host: "fix.example.com", port: 4017, sender_comp_id: "client1"]

      assert [session] = SessionConfig.from_connection_config(config)
      assert session.name == :trading
      assert session.sender_comp_id == "client1"
      assert session.roles == [:trading, :market_data]
      assert session.overrides == []
    end

    test "the market data group becomes a session overriding host and port" do
      config = [
        host: "fix.example.com",
        port: 4017,
        sender_comp_id: "client1",
        host_md: "md.example.com",
        port_md: "4018",
        sender_comp_id_md: "md_client1"
      ]

      assert [_trading, market_data] = SessionConfig.from_connection_config(config)
      assert market_data.name == :md
      assert market_data.overrides == [host: "md.example.com", port: 4018]
    end

    test "a market-data-only config keeps working" do
      config = %{
        "host_md" => "md.example.com",
        "port_md" => "4018",
        "sender_comp_id_md" => "md_client1"
      }

      assert [%{name: :md, roles: [:market_data]}] = SessionConfig.from_connection_config(config)
    end

    test "a config naming no complete group declares no session" do
      assert SessionConfig.from_connection_config(host: "fix.example.com") == []
    end
  end

  describe "session_opts/2" do
    test "carries the session's name and roles alongside its settings" do
      config = [
        host: "h",
        port: 1,
        sessions: [%{name: "quote", roles: ["market_data"], sender_comp_id: "B"}]
      ]

      [session] = SessionConfig.from_connection_config(config)
      opts = SessionConfig.session_opts(session, host: "h", port: 1, sender_comp_id: "shared")

      assert opts[:session_name] == "quote"
      assert opts[:session_roles] == [:market_data]
      assert opts[:sender_comp_id] == "B"
    end
  end

  describe "to_params/1" do
    test "renders the session as form parameters" do
      config = [
        host: "h",
        port: 1,
        sessions: [
          %{name: "quote", roles: ["market_data"], sender_comp_id: "B", overrides: %{port: 2}}
        ]
      ]

      [session] = SessionConfig.from_connection_config(config)

      assert SessionConfig.to_params(session) == %{
               "name" => "quote",
               "roles" => ["market_data"],
               "sender_comp_id" => "B",
               "overrides" => %{"port" => "2"}
             }
    end
  end
end
