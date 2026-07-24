defmodule FixAlchemy.GroupParser do
  @moduledoc """
  Runtime engine for parsing FIX repeating groups from ordered keyword lists.

  Groups in FIX are delimited by the first field in the group definition.
  Each time the delimiter field reappears, a new group entry begins.
  Fields not belonging to the group signal the end of the group.

  Nested groups are extracted from each entry's ordered fields via recursive
  descent, so field ordering — which FIX group semantics depend on — is
  preserved all the way down.
  """

  @type group_spec :: %{
          delimiter: atom(),
          fields: MapSet.t(atom()),
          nested: [{atom(), group_spec()}]
        }

  @doc """
  Parse a repeating group from an ordered keyword list of fields.

  Returns a list of maps, one per group entry, with nested groups
  recursively parsed under their count field.
  """
  @spec parse(keyword(), group_spec()) :: [map()]
  def parse(fields, spec) do
    fields
    |> Enum.drop_while(fn {key, _} -> key != spec.delimiter end)
    |> split_entries(spec, [], [])
    |> Enum.map(&build_entry(&1, spec.nested))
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
  defp finalize(current, entries), do: entries ++ [Enum.reverse(current)]

  defp build_entry(entry_fields, nested_specs) do
    {remaining, nested_values} =
      Enum.reduce(nested_specs, {entry_fields, []}, fn {count_field, nested_spec},
                                                       {fields, extracted} ->
        case extract_nested(fields, count_field, nested_spec) do
          :absent -> {fields, extracted}
          {rest, parsed} -> {rest, [{count_field, parsed} | extracted]}
        end
      end)

    Map.new(remaining ++ nested_values)
  end

  defp extract_nested(fields, count_field, nested_spec) do
    if List.keymember?(fields, count_field, 0) do
      {leading, rest} = Enum.split_while(fields, fn {key, _} -> key != nested_spec.delimiter end)

      {nested_region, trailing} =
        Enum.split_while(rest, fn {key, _} ->
          key == nested_spec.delimiter or MapSet.member?(nested_spec.fields, key)
        end)

      remaining = List.keydelete(leading, count_field, 0) ++ trailing
      {remaining, parse(nested_region, nested_spec)}
    else
      :absent
    end
  end
end
