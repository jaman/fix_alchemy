defmodule FixAlchemy.FeedSimulationTest do
  use ExUnit.Case, async: false

  alias FixAlchemy.Feed

  defmodule Venue do
    @moduledoc false
    @behaviour FixAlchemy.Feed.Pipeline

    @impl true
    def apply_stage({:spread, points}, price) do
      %{price | bid: price.bid - points, ask: price.ask + points}
    end

    def apply_stage({:markup, points}, price) do
      %{price | bid: price.bid - points, ask: price.ask + points}
    end

    def apply_stage({:commission, amount}, price) do
      %{price | ask: price.ask + amount}
    end
  end

  @superfine {:stream, "SUPERFINE"}
  @retail {:stream, "RETAIL"}

  @raw %{bid: 100_000, ask: 100_020}

  setup do
    {:ok, symbol: "AUD/USD_#{System.unique_integer([:positive])}"}
  end

  defp client(symbol, path, ref, test_pid) do
    spawn_link(fn ->
      :ok = Feed.subscribe(symbol, path, ref)
      send(test_pid, {:ready, ref})
      relay(test_pid)
    end)

    assert_receive {:ready, ^ref}, 1000
  end

  defp relay(test_pid) do
    receive do
      {:feed, delivery} ->
        send(test_pid, {:delivered, delivery})
        relay(test_pid)
    end
  end

  defp topology(symbol, test_pid) do
    tier_a = {:spread, 1}
    tier_b = {:spread, 4}

    paths = [
      {:internal_raw, [@superfine]},
      {:prime_a, [@superfine, tier_a]},
      {:prime_a_zero, [@superfine, tier_a, {:markup, 0}]},
      {:prime_a_mid, [@superfine, tier_a, {:markup, 12}]},
      {:prime_a_mid_comm, [@superfine, tier_a, {:markup, 12}, {:commission, 5}]},
      {:prime_a_wide, [@superfine, tier_a, {:markup, 25}]},
      {:prime_b_mid, [@superfine, tier_b, {:markup, 12}]},
      {:retail_raw, [@retail]},
      {:retail_wide, [@retail, tier_b, {:markup, 25}]}
    ]

    for {ref, path} <- paths, do: client(symbol, path, ref, test_pid)

    paths
  end

  defp collect(count) do
    for _index <- 1..count do
      assert_receive {:delivered, delivery}, 2000
      {delivery.ref, delivery}
    end
    |> Map.new()
  end

  describe "a venue serving several streams and tiers" do
    test "every client receives the price its own path produces", %{symbol: symbol} do
      topology(symbol, self())

      applied = Feed.publish(symbol, @superfine, "tick-1", @raw, Venue)

      delivered = collect(7)

      assert delivered[:internal_raw].price == %{bid: 100_000, ask: 100_020}
      assert delivered[:prime_a].price == %{bid: 99_999, ask: 100_021}
      assert delivered[:prime_a_zero].price == %{bid: 99_999, ask: 100_021}
      assert delivered[:prime_a_mid].price == %{bid: 99_987, ask: 100_033}
      assert delivered[:prime_a_mid_comm].price == %{bid: 99_987, ask: 100_038}
      assert delivered[:prime_a_wide].price == %{bid: 99_974, ask: 100_046}
      assert delivered[:prime_b_mid].price == %{bid: 99_984, ask: 100_036}

      assert applied == 7
    end

    test "a client on another stream receives nothing", %{symbol: symbol} do
      topology(symbol, self())

      Feed.publish(symbol, @superfine, "tick-1", @raw, Venue)
      _superfine = collect(7)

      refute_receive {:delivered, %{ref: :retail_raw}}, 100
      refute_receive {:delivered, %{ref: :retail_wide}}, 100
    end

    test "publishing the other stream reaches only its own clients", %{symbol: symbol} do
      topology(symbol, self())

      applied = Feed.publish(symbol, @retail, "tick-2", @raw, Venue)

      delivered = collect(2)

      assert Map.keys(delivered) |> Enum.sort() == [:retail_raw, :retail_wide]
      assert delivered[:retail_raw].price == %{bid: 100_000, ask: 100_020}
      assert delivered[:retail_wide].price == %{bid: 99_971, ask: 100_049}
      assert applied == 2
    end

    test "every client on one tick reports the same price id", %{symbol: symbol} do
      topology(symbol, self())

      Feed.publish(symbol, @superfine, "tick-abc", @raw, Venue)

      ids = collect(7) |> Map.values() |> Enum.map(& &1.price_id) |> Enum.uniq()

      assert ids == ["tick-abc"]
    end

    test "a stage shared by several clients is applied once", %{symbol: symbol} do
      topology(symbol, self())

      applied = Feed.publish(symbol, @superfine, "tick-1", @raw, Venue)
      _delivered = collect(7)

      assert applied == 7
    end

    test "the source price is recoverable by re-applying a client's path", %{symbol: symbol} do
      paths = topology(symbol, self())

      Feed.publish(symbol, @superfine, "tick-1", @raw, Venue)
      delivered = collect(7)

      {_ref, path} = Enum.find(paths, fn {ref, _path} -> ref == :prime_a_mid_comm end)

      replayed =
        path
        |> Enum.drop(1)
        |> Enum.reduce(@raw, &Venue.apply_stage/2)

      assert replayed == delivered[:prime_a_mid_comm].price
    end
  end

  describe "work sharing as clients accumulate" do
    test "adding clients to an existing path adds no stage applications", %{symbol: symbol} do
      test_pid = self()
      path = [@superfine, {:spread, 1}, {:markup, 12}]

      client(symbol, path, :first, test_pid)
      one_client = Feed.publish(symbol, @superfine, "tick-1", @raw, Venue)
      _delivered = collect(1)

      for index <- 1..50, do: client(symbol, path, {:extra, index}, test_pid)

      many_clients = Feed.publish(symbol, @superfine, "tick-2", @raw, Venue)
      _delivered = collect(51)

      assert one_client == many_clients
      assert one_client == 2
    end
  end
end
