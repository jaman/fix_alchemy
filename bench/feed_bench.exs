defmodule FeedBench do
  @moduledoc false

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

  @stream {:stream, "SUPERFINE"}
  @raw %{bid: 100_000, ask: 100_020}
  @target_sends 2_000_000

  defp paths do
    for spread <- [1, 4],
        markup <- [0, 12, 25],
        commission <- [nil, 5] do
      base = [@stream, {:spread, spread}, {:markup, markup}]
      if commission, do: base ++ [{:commission, commission}], else: base
    end
  end

  defp drain do
    receive do
      _message -> drain()
    end
  end

  defp populate(symbol, count) do
    all = paths()

    for index <- 1..count do
      path = Enum.at(all, rem(index, length(all)))

      pid =
        spawn(fn ->
          :ok = Feed.subscribe(symbol, path, index)
          drain()
        end)

      pid
    end
  end

  defp settle(symbol, expected) do
    total =
      paths()
      |> Enum.map(&map_size(Feed.subscribers(symbol, &1)))
      |> Enum.sum()

    if total < expected do
      Process.sleep(20)
      settle(symbol, expected)
    end
  end

  defp unshared_stages do
    paths() |> Enum.map(&(length(&1) - 1)) |> Enum.sum()
  end

  defp time(iterations, fun) do
    fun.()
    {elapsed, _result} = :timer.tc(fn -> Enum.each(1..iterations, fn _i -> fun.() end) end)
    elapsed
  end

  defp report(label, iterations, elapsed, sends_per_tick) do
    per_tick = Float.round(elapsed / iterations, 3)
    rate = round(iterations / (elapsed / 1_000_000))

    IO.puts(
      "  " <>
        String.pad_trailing(label, 34) <>
        String.pad_leading("#{per_tick}", 9) <>
        " us/tick  " <>
        String.pad_leading("#{rate}", 9) <>
        " ticks/s  " <> String.pad_leading("#{sends_per_tick}", 6) <> " sends/tick"
    )
  end

  def run do
    IO.puts("\ntopology: #{length(paths())} distinct permission paths\n")

    empty = "EMPTY/#{System.unique_integer([:positive])}"
    for path <- paths(), do: Feed.subscribe(empty, path, :bench)
    stages = Feed.publish(empty, @stream, "warm", @raw, Venue)
    for path <- paths(), do: Feed.unsubscribe(empty, path)

    IO.puts("  stages applied per tick, shared:   #{stages}")
    IO.puts("  stages applied per tick, unshared: #{unshared_stages()}")

    IO.puts(
      "  saving:                            " <>
        "#{Float.round((1 - stages / unshared_stages()) * 100, 1)}%\n"
    )

    IO.puts("fan-out, same tree, growing subscriber count\n")

    measurements =
      for count <- [12, 120, 600, 1200] do
        symbol = "SYM#{count}/#{System.unique_integer([:positive])}"
        subscribers = populate(symbol, count)
        settle(symbol, count)

        iterations = max(500, div(@target_sends, count))
        elapsed = time(iterations, fn -> Feed.publish(symbol, @stream, "t", @raw, Venue) end)

        report("#{count} sessions", iterations, elapsed, count)

        Enum.each(subscribers, &Process.exit(&1, :kill))
        Process.sleep(50)

        {count, elapsed / iterations}
      end

    IO.puts("\ndelivery capacity\n")

    Enum.each(measurements, fn {count, per_tick} ->
      deliveries = round(count / (per_tick / 1_000_000))

      IO.puts(
        "  " <>
          String.pad_trailing("#{count} sessions", 20) <>
          String.pad_leading("#{deliveries}", 10) <> " deliveries/s"
      )
    end)

    IO.puts("")
  end
end

FeedBench.run()
