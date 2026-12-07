defmodule IndexedMessage do
  @moduledoc """
  Prototype: keep the message untouched, hold an ordered index of
  {tag_integer, value_offset, value_length} built in one pass. Field values are
  sub-binaries into the original — never copied — and materialized on access.
  """

  defstruct [:raw, :index]

  def new(raw), do: %__MODULE__{raw: raw, index: build(raw, 0, [])}

  def field(%__MODULE__{raw: raw, index: index}, tag) do
    case List.keyfind(index, tag, 0) do
      {^tag, off, len} -> binary_part(raw, off, len)
      nil -> nil
    end
  end

  defp build(bin, base, acc) do
    case :binary.match(bin, <<1>>) do
      {soh, 1} ->
        field = binary_part(bin, 0, soh)

        acc =
          case :binary.match(field, "=") do
            {eq, 1} ->
              tag = :erlang.binary_to_integer(binary_part(field, 0, eq))
              [{tag, base + eq + 1, soh - eq - 1} | acc]

            :nomatch ->
              acc
          end

        rest_len = byte_size(bin) - soh - 1
        build(binary_part(bin, soh + 1, rest_len), base + soh + 1, acc)

      :nomatch ->
        :lists.reverse(acc)
    end
  end
end

defmodule RepresentationBench do
  @moduledoc false

  @soh <<1>>
  @iterations 100_000

  defp message do
    fields = for t <- 100..129, do: {Integer.to_string(t), "value#{t}"}
    body = Enum.map_join([{"35", "8"} | fields], @soh, fn {t, v} -> "#{t}=#{v}" end) <> @soh
    "8=FIX.4.4#{@soh}9=#{byte_size(body)}#{@soh}#{body}10=000#{@soh}"
  end

  defp map_build(msg) do
    msg
    |> :binary.split(@soh, [:global, :trim])
    |> Enum.reduce(%{}, fn field, acc ->
      case :binary.split(field, "=") do
        [tag, val] -> Map.put(acc, safe_int(tag), val)
        _ -> acc
      end
    end)
  end

  defp map_access(msg, tags) do
    m = map_build(msg)
    Enum.each(tags, &Map.get(m, &1))
  end

  defp scan_access(msg, tags) do
    Enum.each(tags, fn tag ->
      pattern = <<@soh, Integer.to_string(tag)::binary, "=">>

      case :binary.match(msg, pattern) do
        {pos, len} ->
          start = pos + len
          rest = binary_part(msg, start, byte_size(msg) - start)
          {e, 1} = :binary.match(rest, @soh)
          binary_part(rest, 0, e)

        :nomatch ->
          nil
      end
    end)
  end

  defp index_access(msg, tags) do
    im = IndexedMessage.new(msg)
    Enum.each(tags, &IndexedMessage.field(im, &1))
  end

  defp ets_access(msg, tags) do
    t = :ets.new(:msg, [:set])

    msg
    |> :binary.split(@soh, [:global, :trim])
    |> Enum.each(fn field ->
      case :binary.split(field, "=") do
        [tag, val] -> :ets.insert(t, {safe_int(tag), val})
        _ -> :ok
      end
    end)

    Enum.each(tags, fn tag ->
      case :ets.lookup(t, tag) do
        [{_, v}] -> v
        [] -> nil
      end
    end)

    :ets.delete(t)
  end

  defp safe_int(bin) do
    :erlang.binary_to_integer(bin)
  rescue
    _ -> 0
  end

  def run do
    msg = message()

    patterns = [
      {"access 2 of 31", [35, 129]},
      {"access ~half (15)", Enum.take(100..129, 15)},
      {"access all (31)", [35 | Enum.to_list(100..129)]}
    ]

    reps = [
      {"map (build + Map.get)", &map_access/2},
      {"scan-on-demand (no build)", &scan_access/2},
      {"indexed (build + keyfind)", &index_access/2},
      {"ets (table/msg + lookup)", &ets_access/2}
    ]

    Enum.each(patterns, fn {plabel, tags} ->
      IO.puts("\n=== #{plabel} ===")

      Enum.each(reps, fn {rlabel, fun} ->
        ns = time(fn -> fun.(msg, tags) end)
        IO.puts("#{String.pad_trailing(rlabel, 30)} #{Float.round(ns, 0) |> trunc()} ns/msg")
      end)
    end)
  end

  defp time(fun) do
    {us, _} = :timer.tc(fn -> for _ <- 1..@iterations, do: fun.() end)
    us * 1000 / @iterations
  end
end

RepresentationBench.run()
