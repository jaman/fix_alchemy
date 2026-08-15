defmodule FixAlchemy.PositionSnapshotTest do
  @moduledoc """
  A reader asks for positions and gets them priced as of the asking.

  Positions are published when they open, close or change size. Prices move
  continuously in between, so a reader that only listens sees a figure frozen
  at the last position event. Asking is what refreshes it, and every backend
  answers the same shape whether or not it prices anything itself.
  """

  use ExUnit.Case, async: true

  alias FixAlchemy.FakeFixServer
  alias FixAlchemy.SessionSupervisor

  @spec_file Path.join([__DIR__, "..", "..", "examples", "specs", "FIX44.xml"])

  defmodule PlainBackend do
    use FixAlchemy.Backend

    @impl FixAlchemy.Backend
    def backend_config do
      %{FixAlchemy.Backend.default_config() | id: :snapshot_plain, name: "Snapshot Plain"}
    end
  end

  defmodule PricingBackend do
    use FixAlchemy.Backend

    @impl FixAlchemy.Backend
    def backend_config do
      %{FixAlchemy.Backend.default_config() | id: :snapshot_priced, name: "Snapshot Priced"}
    end

    @impl FixAlchemy.Backend
    def position_snapshot(_connection_id) do
      %{positions: %{"EUR/USD" => %{symbol: "EUR/USD", unrealized_pnl: 5.0}}, account: nil}
    end
  end

  setup do
    {:ok, server} = FakeFixServer.start_link(self())
    connection_id = "snapshot_#{System.unique_integer([:positive])}"

    opts = [
      connection_id: connection_id,
      host: "127.0.0.1",
      port: FakeFixServer.port(server),
      username: "user",
      sender_comp_id: "TESTCLIENT",
      target_comp_id: "FAKE",
      account: "ACC1",
      user_on_login: true,
      heartbeat_interval: 30,
      spec_file: @spec_file,
      handlers: [
        FixAlchemy.Session.Plain,
        FixAlchemy.MarketData.Plain,
        FixAlchemy.Portfolio.Plain
      ]
    ]

    start_supervised!({SessionSupervisor, opts}, restart: :temporary)
    assert_receive :fix_server_connected, 2000

    {:ok, connection_id: connection_id}
  end

  test "a backend that prices nothing still answers the shape", %{connection_id: connection_id} do
    snapshot = PlainBackend.position_snapshot(connection_id)

    assert %{positions: positions, account: _account} = snapshot
    assert is_map(positions)
  end

  test "a backend that prices its own positions answers with them", %{
    connection_id: connection_id
  } do
    snapshot = PricingBackend.position_snapshot(connection_id)

    assert %{"EUR/USD" => %{unrealized_pnl: 5.0}} = snapshot.positions
  end

  test "a connection with nothing running answers empty rather than raising" do
    snapshot = PlainBackend.position_snapshot("no_such_connection")

    assert snapshot == %{positions: %{}, account: nil}
  end
end
