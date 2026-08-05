defmodule FixAlchemy.SpecParser do
  @moduledoc """
  Parses FIX protocol specification XML files into structured data.

  Extracts field definitions, message type mappings, and component/group
  definitions from FIX spec XML files (e.g., FIX44.xml).
  `FixAlchemy.Generator` consumes this data to generate and cache compiled
  parser modules.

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

      iex> {:ok, spec_data} = SpecParser.parse_spec_file("FIX44.xml")
  """

  @type spec_data :: %{
          version: %{type: binary(), major: binary(), minor: binary()},
          fields: %{binary() => %{name: binary(), type: binary(), enums: list()}},
          message_types: %{binary() => %{name: binary(), category: binary(), structure: list()}},
          components: %{binary() => list()},
          groups: %{binary() => list()},
          header: list(),
          trailer: list()
        }

  @doc """
  The BeginString (tag 8) the dictionary declares, as `type.major.minor`.

  Reads the root `<fix>` element's attributes, so `FIX44.xml` gives `"FIX.4.4"`
  and `FIXT1.1.xml` gives `"FIXT.1.1"`. A merged spec reports the transport
  dictionary's, which is the one that goes on the wire.

  ## Examples

      iex> {:ok, spec} = SpecParser.parse_spec_file("FIX44.xml")
      iex> SpecParser.begin_string(spec)
      "FIX.4.4"
  """
  @spec begin_string(spec_data()) :: binary()
  def begin_string(%{version: %{type: type, major: major, minor: minor}}),
    do: "#{type}.#{major}.#{minor}"

  @doc """
  Merge a transport dictionary with an application dictionary into one spec.

  The transport dictionary (`FIXT1.1.xml`) defines the session layer and the
  application dictionary (`FIX50SP2.xml` and its siblings) the business layer,
  so every field, message type, component and group the transport dictionary
  declares is kept as declared, and the application dictionary supplies every
  key the transport dictionary leaves undefined.

  A field both dictionaries declare keeps the transport dictionary's name and
  type, and carries the values of both dictionaries, the transport's first,
  deduplicated by value. The merged version is the transport dictionary's,
  which is the version carried in BeginString.
  """
  @spec merge(spec_data(), spec_data()) :: spec_data()
  def merge(transport, application) do
    %{
      version: transport.version,
      fields: merge_fields(transport.fields, application.fields),
      message_types: Map.merge(application.message_types, transport.message_types),
      components: Map.merge(application.components, transport.components),
      groups: Map.merge(application.groups, transport.groups),
      header: pick_structure(transport.header, application.header),
      trailer: pick_structure(transport.trailer, application.trailer)
    }
  end

  defp pick_structure([], application_structure), do: application_structure
  defp pick_structure(transport_structure, _application_structure), do: transport_structure

  @doc """
  Parse a FIX spec XML file, given an absolute or relative `path`, into structured data.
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
       groups: %{},
       header: extract_envelope(xml, ~c"/fix/header"),
       trailer: extract_envelope(xml, ~c"/fix/trailer")
     }}
  rescue
    e -> {:error, e}
  end

  defp extract_envelope(xml, xpath) do
    case :xmerl_xpath.string(xpath, xml) do
      [element | _rest] -> extract_message_structure(element)
      [] -> []
    end
  end

  defp merge_fields(transport_fields, application_fields) do
    Map.merge(application_fields, transport_fields, fn _tag, application_field, transport_field ->
      %{transport_field | enums: merge_enums(transport_field.enums, application_field.enums)}
    end)
  end

  defp merge_enums(transport_enums, application_enums) do
    Enum.uniq_by(transport_enums ++ application_enums, & &1.enum)
  end

  defp extract_version(xml) do
    %{
      type: get_attribute(xml, "type") || "FIX",
      major: get_attribute(xml, "major"),
      minor: get_attribute(xml, "minor")
    }
  end

  defp extract_fields(xml) do
    fields_elements = :xmerl_xpath.string(~c"/fix/fields/field", xml)

    Enum.reduce(fields_elements, %{}, fn field_elem, acc ->
      number = get_attribute(field_elem, "number")
      name = get_attribute(field_elem, "name")
      type = get_attribute(field_elem, "type") || "STRING"

      enums = extract_field_enums(field_elem)

      Map.put(acc, number, %{name: name, type: type, enums: enums})
    end)
  end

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

  defp get_attribute({:xmlElement, _, _, _, _, _, _, attributes, _, _, _, _}, attr_name)
       when is_binary(attr_name) do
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
