defmodule FixAlchemy.FeedTest do
  use ExUnit.Case, async: false

  alias FixAlchemy.Feed

  defmodule Prices do
    @moduledoc false
    @behaviour FixAlchemy.Feed.Pipeline

    @impl true
    def apply_stage({:spread, points}, price) do
      count(:spread)
      %{price | bid: price.bid - points, ask: price.ask + points}
    end

    def apply_stage({:markup, points}, price) do
      count(:markup)
      %{price | ask: price.ask + points}
    end

    def apply_stage({:commission, amount}, price) do
      count(:commission)
      %{price | ask: price.ask + amount}
    end

    defp count(stage) do
      :ets.update_counter(:feed_test_counts, stage, 1, {stage, 0})
    end
  end

  @stream {:stream, "SUPERFINE"}
  @price %{bid: 1.0000, ask: 1.0002}

  setup do
    :ets.new(:feed_test_counts, [:named_table, :public, :set])
    symbol = "AUD/USD_#{System.unique_integer([:positive])}"

    on_exit(fn ->
      if :ets.whereis(:feed_test_counts) != :undefined, do: :ets.delete(:feed_test_counts)
    end)

    {:ok, symbol: symbol}
  end

  defp applied(stage) do
    case :ets.lookup(:feed_test_counts, stage) do
      [{^stage, count}] -> count
      [] -> 0
    end
  end

  defp subscriber(symbol, path, ref, test_pid) do
    spawn_link(fn ->
      :ok = Feed.subscribe(symbol, path, ref)
      send(test_pid, {:ready, ref})
      relay(test_pid)
    end)
  end

  defp relay(test_pid) do
    receive do
      {:feed, delivery} ->
        send(test_pid, {:delivered, delivery})
        relay(test_pid)

      :stop ->
        :ok
    end
  end

  defp await_ready(ref), do: assert_receive({:ready, ^ref}, 1000)

  describe "delivering down the tree" do
    test "each node receives the value as it reached that node", %{symbol: symbol} do
      test_pid = self()

      subscriber(symbol, [@stream], :raw, test_pid)
      subscriber(symbol, [@stream, {:spread, 0.0001}], :spread, test_pid)

      subscriber(
        symbol,
        [@stream, {:spread, 0.0001}, {:markup, 0.0002}],
        :marked_up,
        test_pid
      )

      for ref <- [:raw, :spread, :marked_up], do: await_ready(ref)

      Feed.publish(symbol, @stream, "tick-1", @price, Prices)

      assert_receive {:delivered, %{ref: :raw, price: raw}}, 1000
      assert_receive {:delivered, %{ref: :spread, price: spread}}, 1000
      assert_receive {:delivered, %{ref: :marked_up, price: marked_up}}, 1000

      assert raw == @price
      assert_in_delta spread.ask, 1.0003, 0.000001
      assert_in_delta spread.bid, 0.9999, 0.000001
      assert_in_delta marked_up.ask, 1.0005, 0.000001
    end

    test "every delivery carries the same price id", %{symbol: symbol} do
      test_pid = self()

      subscriber(symbol, [@stream], :raw, test_pid)
      subscriber(symbol, [@stream, {:spread, 0.0001}], :spread, test_pid)
      for ref <- [:raw, :spread], do: await_ready(ref)

      Feed.publish(symbol, @stream, "tick-42", @price, Prices)

      assert_receive {:delivered, %{ref: :raw, price_id: "tick-42"}}, 1000
      assert_receive {:delivered, %{ref: :spread, price_id: "tick-42"}}, 1000
    end

    test "a node with no subscribers still feeds its children", %{symbol: symbol} do
      test_pid = self()

      subscriber(symbol, [@stream, {:spread, 0.0001}], :spread, test_pid)
      await_ready(:spread)

      Feed.publish(symbol, @stream, "tick-1", @price, Prices)

      assert_receive {:delivered, %{ref: :spread}}, 1000
    end

    test "the path is not delivered", %{symbol: symbol} do
      test_pid = self()
      subscriber(symbol, [@stream, {:markup, 0.0002}], :client, test_pid)
      await_ready(:client)

      Feed.publish(symbol, @stream, "tick-1", @price, Prices)

      assert_receive {:delivered, delivery}, 1000
      assert Map.keys(delivery) |> Enum.sort() == [:price, :price_id, :ref, :symbol]
    end
  end

  describe "work sharing" do
    test "a shared prefix is computed once however many sessions sit below it", %{symbol: symbol} do
      test_pid = self()
      shared = [@stream, {:spread, 0.0001}]

      for index <- 1..25 do
        subscriber(symbol, shared, {:shared, index}, test_pid)
        await_ready({:shared, index})
      end

      subscriber(symbol, shared ++ [{:markup, 0.0002}], :marked, test_pid)
      await_ready(:marked)

      applied_count = Feed.publish(symbol, @stream, "tick-1", @price, Prices)

      assert applied(:spread) == 1
      assert applied(:markup) == 1
      assert applied_count == 2

      for index <- 1..25 do
        ref = {:shared, index}
        assert_receive {:delivered, %{ref: ^ref}}, 1000
      end
    end

    test "sibling branches each apply only their own stage", %{symbol: symbol} do
      test_pid = self()
      shared = [@stream, {:spread, 0.0001}]

      subscriber(symbol, shared ++ [{:markup, 0.0002}], :cheap, test_pid)
      subscriber(symbol, shared ++ [{:markup, 0.0005}], :dear, test_pid)
      for ref <- [:cheap, :dear], do: await_ready(ref)

      Feed.publish(symbol, @stream, "tick-1", @price, Prices)

      assert applied(:spread) == 1
      assert applied(:markup) == 2

      assert_receive {:delivered, %{ref: :cheap, price: cheap}}, 1000
      assert_receive {:delivered, %{ref: :dear, price: dear}}, 1000
      assert_in_delta cheap.ask, 1.0005, 0.000001
      assert_in_delta dear.ask, 1.0008, 0.000001
    end

    test "an unsubscribed branch is not computed", %{symbol: symbol} do
      test_pid = self()

      subscriber(symbol, [@stream], :raw, test_pid)
      await_ready(:raw)

      Feed.publish(symbol, @stream, "tick-1", @price, Prices)

      assert applied(:spread) == 0
      assert applied(:markup) == 0
    end
  end

  describe "subscriptions" do
    test "subscribing the same path twice replaces the reference", %{symbol: symbol} do
      :ok = Feed.subscribe(symbol, [@stream], :first)
      :ok = Feed.subscribe(symbol, [@stream], :second)

      assert Feed.subscribers(symbol, [@stream]) == %{self() => :second}

      Feed.publish(symbol, @stream, "tick-1", @price, Prices)

      assert_receive {:feed, %{ref: :second}}, 1000
      refute_receive {:feed, %{ref: :first}}, 100
    end

    test "one session on two paths receives both, each with its own reference", %{symbol: symbol} do
      :ok = Feed.subscribe(symbol, [@stream], :plain)
      :ok = Feed.subscribe(symbol, [@stream, {:markup, 0.0002}], :marked)

      Feed.publish(symbol, @stream, "tick-9", @price, Prices)

      assert_receive {:feed, %{ref: :plain, price_id: "tick-9", price: plain}}, 1000
      assert_receive {:feed, %{ref: :marked, price_id: "tick-9", price: marked}}, 1000
      assert plain.ask != marked.ask
    end

    test "unsubscribing stops delivery and prunes the branch", %{symbol: symbol} do
      :ok = Feed.subscribe(symbol, [@stream, {:markup, 0.0002}], :client)
      assert Feed.children(symbol, [@stream]) == [{:markup, 0.0002}]

      :ok = Feed.unsubscribe(symbol, [@stream, {:markup, 0.0002}])

      assert Feed.children(symbol, [@stream]) == []
      Feed.publish(symbol, @stream, "tick-1", @price, Prices)

      refute_receive {:feed, _delivery}, 100
      assert applied(:markup) == 0
    end

    test "a subscriber that exits is dropped", %{symbol: symbol} do
      test_pid = self()
      pid = subscriber(symbol, [@stream, {:markup, 0.0002}], :doomed, test_pid)
      await_ready(:doomed)

      reference = Process.monitor(pid)
      send(pid, :stop)
      assert_receive {:DOWN, ^reference, :process, _pid, _reason}, 1000
      Process.sleep(50)

      assert Feed.subscribers(symbol, [@stream, {:markup, 0.0002}]) == %{}
      assert Feed.children(symbol, [@stream]) == []
    end
  end
end
