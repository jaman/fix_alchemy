defmodule FixAlchemy.DispatchTest do
  use ExUnit.Case, async: true

  alias FixAlchemy.Dispatch

  defp p(name), do: :erlang.list_to_pid(~c"<0.#{name}.0>")

  describe "no subscribers" do
    test "an unsubscribed type yields no recipients and no tags to scan" do
      d = Dispatch.new()

      refute Dispatch.subscribed?(d, "W")
      assert Dispatch.tags_for(d, "W") == []
      assert Dispatch.recipients(d, "W", %{}) == MapSet.new()
    end
  end

  describe "all-of-type" do
    test "delivers every message of the type regardless of fields" do
      pid = p(1)
      d = Dispatch.new() |> Dispatch.subscribe(pid, "8")

      assert Dispatch.subscribed?(d, "8")
      assert Dispatch.tags_for(d, "8") == []
      assert Dispatch.recipients(d, "8", %{}) == MapSet.new([pid])
    end
  end

  describe "exact key match" do
    test "keys on the default routing tag (Symbol/55)" do
      a = p(1)
      d = Dispatch.new() |> Dispatch.subscribe(a, "W", "EUR/USD")

      assert Dispatch.tags_for(d, "W") == [55]
      assert Dispatch.recipients(d, "W", %{55 => "EUR/USD"}) == MapSet.new([a])
      assert Dispatch.recipients(d, "W", %{55 => "GBP/USD"}) == MapSet.new()
    end

    test "connection routing_keys override the default tag per type" do
      a = p(1)
      d = Dispatch.new(%{"AP" => 1}) |> Dispatch.subscribe(a, "AP", "ACC123")

      assert Dispatch.tags_for(d, "AP") == [1]
      assert Dispatch.recipients(d, "AP", %{1 => "ACC123"}) == MapSet.new([a])
    end

    test "per-subscription :tag overrides everything" do
      a = p(1)
      d = Dispatch.new() |> Dispatch.subscribe(a, "8", "ORDER_1", tag: 37)

      assert Dispatch.tags_for(d, "8") == [37]
      assert Dispatch.recipients(d, "8", %{37 => "ORDER_1"}) == MapSet.new([a])
    end
  end

  describe "predicate match" do
    test "delivers only when the tag value satisfies the function" do
      big = p(1)

      d =
        Dispatch.new()
        |> Dispatch.subscribe(big, "8", :all, tag: 271, where: &(String.to_integer(&1) > 10_000))

      assert Dispatch.tags_for(d, "8") == [271]
      assert Dispatch.recipients(d, "8", %{271 => "50000"}) == MapSet.new([big])
      assert Dispatch.recipients(d, "8", %{271 => "500"}) == MapSet.new()
      assert Dispatch.recipients(d, "8", %{}) == MapSet.new()
    end
  end

  describe "fan-out and union of subscribed tags" do
    test "many subscribers, mixed forms, one message" do
      all = p(1)
      eur = p(2)
      big = p(3)

      d =
        Dispatch.new()
        |> Dispatch.subscribe(all, "8")
        |> Dispatch.subscribe(eur, "8", "EUR/USD")
        |> Dispatch.subscribe(big, "8", :all, tag: 271, where: &(String.to_integer(&1) > 10_000))

      assert Enum.sort(Dispatch.tags_for(d, "8")) == [55, 271]

      recipients = Dispatch.recipients(d, "8", %{55 => "EUR/USD", 271 => "50000"})
      assert recipients == MapSet.new([all, eur, big])

      small_gbp = Dispatch.recipients(d, "8", %{55 => "GBP/USD", 271 => "100"})
      assert small_gbp == MapSet.new([all])
    end
  end

  describe "removal" do
    test "remove/2 prunes a pid from all forms and empties the type" do
      a = p(1)

      d =
        Dispatch.new()
        |> Dispatch.subscribe(a, "8")
        |> Dispatch.subscribe(a, "8", "EUR/USD")
        |> Dispatch.subscribe(a, "8", :all, tag: 271, where: fn _ -> true end)
        |> Dispatch.remove(a)

      refute Dispatch.subscribed?(d, "8")
      assert Dispatch.recipients(d, "8", %{55 => "EUR/USD", 271 => "9"}) == MapSet.new()
    end
  end
end
