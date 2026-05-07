defmodule FixAlchemy.GroupParser do
  @moduledoc """
  Runtime engine for parsing FIX repeating groups from ordered keyword lists.

  Groups in FIX are delimited by the first field in the group definition.
  Each time the delimiter field reappears, a new group entry begins.
  Fields not belonging to the group signal the end of the group.

  Supports nested groups via recursive descent.
  """

  @type group_spec :: %{
          delimiter: atom(),
          fields: MapSet.t(atom()),
          nested: [{atom(), group_spec()}]
        }

  @doc """
  Parse a repeating group from an ordered keyword list of fields.

  Returns a list of maps, one per group entry, with nested groups
  recursively parsed.
  """
  @spec parse(keyword(), group_spec()) :: [map()]
  def parse(fields, spec) do
    fields
    |> Enum.drop_while(fn {key, _} -> key != spec.delimiter end)
    |> split_entries(spec, [], [])
    |> Enum.map(&parse_nested(&1, spec.nested))
  end

  defp split_entries([], _spec, current, entries) do
    finalize(current, entries)
  end

  defp split_entries([{key, value} | rest], spec, current, entries) do
    cond do
      key == spec.delimiter and current != [] ->
        split_entries(rest, spec, [{key, value}], finalize(current, entries))

      key == spec.delimiter ->
        split_entries(rest, spec, [{key, value}], entries)

      MapSet.member?(spec.fields, key) ->
        split_entries(rest, spec, [{key, value} | current], entries)

      true ->
        finalize(current, entries)
    end
  end

  defp finalize([], entries), do: entries
  defp finalize(current, entries), do: entries ++ [Map.new(current)]

  defp parse_nested(entry_map, []), do: entry_map

  defp parse_nested(entry_map, nested_specs) do
    Enum.reduce(nested_specs, entry_map, fn {count_field, nested_spec}, acc ->
      case Map.get(acc, count_field) do
        nil ->
          acc

        _count ->
          nested_fields =
            acc
            |> Map.to_list()
            |> parse(nested_spec)

          Map.put(acc, count_field, nested_fields)
      end
    end)
  end
end
