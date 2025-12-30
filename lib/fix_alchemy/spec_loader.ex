defmodule FixAlchemy.SpecLoader do
  @moduledoc """
  Compile-time FIX specification loader.

  Parses FIX XML spec files at compile time and generates field name to tag number mappings.
  This allows using symbolic field names in code while maintaining fast numeric tag lookups at runtime.
  """

  @doc """
  Load a FIX spec file at compile time and return field mappings.

  Returns a map of field_name (atom) => tag_number (integer)
  """
  def load_spec(spec_path) do
    case File.read(spec_path) do
      {:ok, content} ->
        parse_fields(content)

      {:error, reason} ->
        raise "Failed to load FIX spec from #{spec_path}: #{inspect(reason)}"
    end
  end

  defp parse_fields(xml_content) do
    xml_content
    |> String.split("\n")
    |> Enum.filter(&String.contains?(&1, "<field number="))
    |> Enum.map(&parse_field_line/1)
    |> Enum.reject(&is_nil/1)
    |> Map.new()
  end

  defp parse_field_line(line) do
    with {:ok, number} <- extract_attribute(line, "number"),
         {:ok, name} <- extract_attribute(line, "name") do
      {String.to_atom(name), String.to_integer(number)}
    else
      _ -> nil
    end
  end

  defp extract_attribute(line, attr_name) do
    case Regex.run(~r/#{attr_name}="([^"]+)"/, line) do
      [_, value] -> {:ok, value}
      _ -> :error
    end
  end
end
