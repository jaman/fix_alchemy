defmodule SequenceBench do
  @moduledoc false

  alias FixAlchemy.Sequence

  @iterations 1_000_000

  def run do
    IO.puts("=== Sequence increment (#{@iterations} iterations) ===\n")

    counter = :atomics.new(1, signed: false)
    atomics_fun = fn -> :atomics.add_get(counter, 1, 1) - 1 end

    {atomics_us, _} = :timer.tc(fn -> Enum.each(1..@iterations, fn _ -> atomics_fun.() end) end)

    {struct_us, _} =
      :timer.tc(fn ->
        Enum.reduce(1..@iterations, Sequence.new(), fn _, sequence ->
          {_seq, sequence} = Sequence.next_outbound(sequence)
          sequence
        end)
      end)

    report("atomics NIF (previous)", atomics_us)
    report("struct increment (current)", struct_us)
  end

  defp report(label, elapsed_us) do
    ns_per_call = elapsed_us * 1000 / @iterations
    IO.puts("#{String.pad_trailing(label, 28)} #{Float.round(ns_per_call, 1)} ns/call")
  end
end

SequenceBench.run()
