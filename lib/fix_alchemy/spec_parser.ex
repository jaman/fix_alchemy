defmodule FixAlchemy.SpecParser do
  @moduledoc """
  Parses FIX protocol specification XML files with DETS-backed caching.

  Extracts field definitions, message type mappings, and group definitions from
  FIX spec XML files (e.g., FIXFXCM10.xml) and populates ETS tables for runtime
  lookups.

  Parsed specs are cached in DETS to avoid reparsing on subsequent runs.

  ## Supported XML Structure

  The parser expects XML files with this structure:

      <fix major="4" minor="4">
        <messages>
          <message name="Logon" msgtype="A" msgcat="admin">
            <field name="..." required="Y/N" />
            <group name="NoPartyIDs" required="N">
              <field name="PartyID" required="N" />
            </group>
          </message>
        </messages>
        <fields>
          <field number="1" name="Account" type="STRING" />
          <field number="35" name="MsgType" type="STRING" />
        </fields>
        <components>
          <component name="Instrument">
            <field name="Symbol" required="Y" />
          </component>
        </components>
      </fix>

  ## Examples

      iex> SpecParser.parse_and_populate("FIXFXCM10.xml")
      123456789  # spec_hash for ETS table lookups
  """

  require Logger

  @dets_table :fix_spec_cache
  @dets_file ~c"fix_spec_cache.dets"

  @type spec_data :: %{
          version: %{major: binary(), minor: binary()},
          fields: %{binary() => %{name: binary(), type: binary(), enums: list()}},
          message_types: %{binary() => %{name: binary(), category: binary(), structure: list()}},
          components: %{binary() => list()},
          groups: %{binary() => list()}
        }

  @doc """
  Parse a FIX spec XML file and return structured data.

  ## Parameters
    * `path` - Absolute or relative path to the FIX spec XML file

  ## Returns
    * `{:ok, spec_data}` - Successfully parsed spec
    * `{:error, reason}` - Parsing failed
  """
  @spec parse_spec_file(binary()) :: {:ok, spec_data()} | {:error, term()}
  def parse_spec_file(path) do
    {xml, []} = :xmerl_scan.file(String.to_charlist(path))

    version = extract_version(xml)
    fields = extract_fields(xml)
    components = extract_components(xml)
    message_types = extract_message_types(xml)

    {:ok,
     %{
       version: version,
       fields: fields,
       message_types: message_types,
       components: components,
       groups: %{}
     }}
  rescue
    e -> {:error, e}
  end

  @doc """
  Parse a FIX spec file and populate ETS tables with DETS caching.

  Checks DETS cache first. Only parses XML if file is not cached or has been
  modified since last parse.

  Creates namespaced ETS tables for the spec and returns a hash for table lookups.

  ## Parameters
    * `spec_file` - Path to FIX spec XML file

  ## Returns
    * `spec_hash` - Integer hash used to identify this spec's ETS tables

  ## Raises
    * Raises if parsing fails
  """
  @spec parse_and_populate(binary()) :: integer()
  def parse_and_populate(spec_file) do
    ensure_dets_open()

    abs_path = Path.expand(spec_file)
    file_stat = File.stat!(abs_path)
    mtime = file_stat.mtime

    cache_key = {abs_path, mtime}

    spec_data =
      case :dets.lookup(@dets_table, cache_key) do
        [{^cache_key, cached_spec}] ->
          #        Logger.debug("Using cached FIX spec for #{Path.basename(spec_file)}")
          cached_spec

        [] ->
          #        Logger.info("Parsing FIX spec #{Path.basename(spec_file)}")
          case parse_spec_file(abs_path) do
            {:ok, spec_data} ->
              :dets.insert(@dets_table, {cache_key, spec_data})
              spec_data

            {:error, reason} ->
              raise "Failed to parse FIX spec '#{spec_file}': #{inspect(reason)}"
          end
      end

    populate_ets_tables(spec_data, spec_file)
  end

  defp ensure_dets_open do
    case :dets.info(@dets_table) do
      :undefined ->
        {:ok, @dets_table} = :dets.open_file(@dets_table, file: @dets_file, type: :set)
        :ok

      _ ->
        :ok
    end
  end

  @doc """
  Close the DETS cache table.

  Called on application shutdown to ensure data is persisted.
  """
  def close_cache do
    case :dets.info(@dets_table) do
      :undefined -> :ok
      _ -> :dets.close(@dets_table)
    end
  end

  @doc """
  Populate ETS tables with parsed spec data.

  Creates two ETS tables with spec-specific names:
  - `:fix_message_types_<spec_hash>` - Message type code → atom name
  - `:fix_fields_<spec_hash>` - Field tag → atom name

  ## Parameters
    * `spec_data` - Parsed spec data from `parse_spec_file/1`
    * `spec_file` - Original spec file path (used for hash)

  ## Returns
    * `spec_hash` - Integer hash identifying this spec's tables
  """
  @spec populate_ets_tables(spec_data(), binary()) :: integer()
  def populate_ets_tables(spec_data, spec_file) do
    spec_hash = :erlang.phash2(spec_file)

    :ets.new(:"fix_message_types_#{spec_hash}", [:set, :public, :named_table])
    :ets.new(:"fix_fields_#{spec_hash}", [:set, :public, :named_table])
    :ets.new(:"fix_message_structures_#{spec_hash}", [:set, :public, :named_table])
    :ets.new(:"fix_components_#{spec_hash}", [:set, :public, :named_table])

    Enum.each(spec_data.message_types, fn {code, %{name: name, structure: structure}} ->
      atom_name = name |> Macro.underscore() |> String.to_atom()
      :ets.insert(:"fix_message_types_#{spec_hash}", {code, atom_name})
      :ets.insert(:"fix_message_structures_#{spec_hash}", {code, structure})
    end)

    Enum.each(spec_data.fields, fn {tag, %{name: name}} ->
      atom_name = name |> Macro.underscore() |> String.to_atom()
      :ets.insert(:"fix_fields_#{spec_hash}", {tag, atom_name})
    end)

    Enum.each(spec_data.components, fn {comp_name, structure} ->
      :ets.insert(:"fix_components_#{spec_hash}", {comp_name, structure})
    end)

    spec_hash
  end

  # Extract FIX version from root element
  defp extract_version(xml) do
    major = get_attribute(xml, "major")
    minor = get_attribute(xml, "minor")
    %{major: major, minor: minor}
  end

  # Extract all field definitions from <fields> section
  defp extract_fields(xml) do
    # Find <fields> element
    fields_elements = :xmerl_xpath.string(~c"/fix/fields/field", xml)

    Enum.reduce(fields_elements, %{}, fn field_elem, acc ->
      number = get_attribute(field_elem, "number")
      name = get_attribute(field_elem, "name")
      type = get_attribute(field_elem, "type") || "STRING"

      # Extract enum values if present
      enums = extract_field_enums(field_elem)

      Map.put(acc, number, %{name: name, type: type, enums: enums})
    end)
  end

  # Extract enum values from a field element
  defp extract_field_enums(field_elem) do
    value_elements = :xmerl_xpath.string(~c"./value", field_elem)

    Enum.map(value_elements, fn value_elem ->
      enum = get_attribute(value_elem, "enum")
      description = get_attribute(value_elem, "description")
      %{enum: enum, description: description}
    end)
  end

  defp extract_message_types(xml) do
    message_elements = :xmerl_xpath.string(~c"/fix/messages/message", xml)

    Enum.reduce(message_elements, %{}, fn msg_elem, acc ->
      name = get_attribute(msg_elem, "name")
      msgtype = get_attribute(msg_elem, "msgtype")
      msgcat = get_attribute(msg_elem, "msgcat") || "app"
      structure = extract_message_structure(msg_elem)

      Map.put(acc, msgtype, %{name: name, category: msgcat, structure: structure})
    end)
  end

  defp extract_components(xml) do
    component_elements = :xmerl_xpath.string(~c"/fix/components/component", xml)

    Enum.reduce(component_elements, %{}, fn comp_elem, acc ->
      name = get_attribute(comp_elem, "name")
      structure = extract_message_structure(comp_elem)
      Map.put(acc, name, structure)
    end)
  end

  defp extract_message_structure(element) do
    children = get_child_elements(element)

    Enum.flat_map(children, fn child ->
      case elem(child, 1) do
        :field ->
          field_name = get_attribute(child, "name")
          required = get_attribute(child, "required") == "Y"
          [{:field, field_name, required}]

        :group ->
          group_name = get_attribute(child, "name")
          required = get_attribute(child, "required") == "Y"
          group_structure = extract_message_structure(child)
          [{:group, group_name, required, group_structure}]

        :component ->
          comp_name = get_attribute(child, "name")
          required = get_attribute(child, "required") == "Y"
          [{:component, comp_name, required}]

        _ ->
          []
      end
    end)
  end

  defp get_child_elements({:xmlElement, _, _, _, _, _, _, _, content, _, _, _}) do
    Enum.filter(content, fn
      {:xmlElement, _, _, _, _, _, _, _, _, _, _, _} -> true
      _ -> false
    end)
  end

  defp get_child_elements(_), do: []

  # Get an attribute value from an XML element
  defp get_attribute({:xmlElement, _, _, _, _, _, _, attributes, _, _, _, _}, attr_name)
       when is_binary(attr_name) do
    # Convert string attribute name to atom for matching
    attr_atom = String.to_atom(attr_name)

    Enum.find_value(attributes, fn
      {:xmlAttribute, ^attr_atom, _, _, _, _, _, _, value, _} ->
        List.to_string(value)

      _ ->
        nil
    end)
  end

  defp get_attribute(_, _), do: nil
end
