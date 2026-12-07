defmodule ChecksumBench do
  @moduledoc false

  @iterations 500_000

  def comprehension(msg) do
    for <<byte <- msg>>, reduce: 0, do: (acc -> acc + byte)
  end

  def recursive(msg), do: recur(msg, 0)
  defp recur(<<b, rest::binary>>, acc), do: recur(rest, acc + b)
  defp recur(<<>>, acc), do: acc

  def bin_to_list(msg), do: :lists.sum(:binary.bin_to_list(msg))

  def unrolled(msg), do: unroll(msg, 0)

  defp unroll(<<a, b, c, d, e, f, g, h, rest::binary>>, acc),
    do: unroll(rest, acc + a + b + c + d + e + f + g + h)

  defp unroll(<<b, rest::binary>>, acc), do: unroll(rest, acc + b)
  defp unroll(<<>>, acc), do: acc

  def run do
    msg =
      "8=FIX.4.4\x019=123\x0135=X\x0134=123\x0149=FXCM\x0156=CLIENT\x01268=2\x01279=1\x01269=0\x0155=EUR/USD\x01270=1.08280\x01279=1\x01269=1\x0155=EUR/USD\x01270=1.08283\x01"

    IO.puts("byte-sum over #{byte_size(msg)} bytes (#{@iterations} iterations)\n")

    a = time(fn -> comprehension(msg) end)
    b = time(fn -> recursive(msg) end)
    c = time(fn -> bin_to_list(msg) end)
    d = time(fn -> unrolled(msg) end)

    expected = comprehension(msg)
    ^expected = recursive(msg)
    ^expected = bin_to_list(msg)
    ^expected = unrolled(msg)

    report("for-comprehension (current)", a)
    report("recursive <<b, rest>>", b)
    report(":binary.bin_to_list + :lists.sum", c)
    report("unrolled x8 recursive", d)
  end

  defp time(fun) do
    {us, _} = :timer.tc(fn -> for _ <- 1..@iterations, do: fun.() end)
    us * 1000 / @iterations
  end

  defp report(label, ns), do: IO.puts("#{String.pad_trailing(label, 34)} #{Float.round(ns, 1)} ns/call")
end

ChecksumBench.run()
