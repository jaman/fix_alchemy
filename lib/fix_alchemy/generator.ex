defmodule FixAlchemy.Generator do
  @moduledoc """
  Generates Elixir modules from FIX specification XML files.

  Parses FIX spec XML and generates compiled Elixir modules with:
  - Field accessor functions
  - Message parser functions with repeating group support
  - Message builder functions
  - Type validation based on spec

  Generated modules are compiled to .beam files and cached.
  Regeneration only occurs when XML spec file changes (mtime check).

  ## Usage

      # Generate modules from spec file
      {:ok, modules} = FixAlchemy.Generator.generate("FIXFXCM10.xml")

      # Use generated modules
      alias FixAlchemy.Generated.FIXFXCM10.Messages
      position_data = Messages.parse_position_report(keyword_list)

  ## Generated Structure

      lib/fix_alchemy/generated/
        fixfxcm10/
          fields.ex       # Field number <-> name mappings
          messages.ex     # Message parsers and builders
          groups.ex       # Repeating group handlers
  """

  require Logger

  @generated_dir "lib/fix_alchemy/generated"
  @cache_file ".fix_generator_cache"

  @doc """
  Generate Elixir modules from a FIX spec XML file.

  Checks cache first. Only regenerates if XML has been modified.

  ## Parameters
    * `spec_file` - Path to FIX spec XML file

  ## Returns
    * `{:ok, [module_names]}` - List of generated module atoms
    * `{:error, reason}` - Generation failed
  """
  def generate(spec_file) do
    abs_path = Path.expand(spec_file)

    unless File.exists?(abs_path) do
      raise "FIX spec file not found: #{abs_path}"
    end

    file_stat = File.stat!(abs_path)
    mtime = file_stat.mtime

    cache_key = {abs_path, mtime}

    case check_cache(cache_key) do
      {:cached, modules} ->
        {:ok, modules}

      :generate ->
        do_generate(abs_path, cache_key)
    end
  end

  defp check_cache(cache_key) do
    cache_path = Path.join(@generated_dir, @cache_file)

    case File.read(cache_path) do
      {:ok, content} ->
        case :erlang.binary_to_term(content) do
          %{^cache_key => modules} ->
            if all_modules_compiled?(modules) do
              {:cached, modules}
            else
              :generate
            end

          _ ->
            :generate
        end

      {:error, _} ->
        :generate
    end
  end

  defp all_modules_compiled?(modules) do
    Enum.all?(modules, fn mod -> Code.ensure_loaded?(mod) end)
  end

  defp do_generate(spec_file, cache_key) do
    {:ok, spec_data} = FixAlchemy.SpecParser.parse_spec_file(spec_file)

    spec_name =
      spec_file
      |> Path.basename(".xml")
      |> Macro.underscore()

    module_prefix = Module.concat([FixAlchemy.Generated, Macro.camelize(spec_name)])

    generated_dir = Path.join([@generated_dir, spec_name])
    File.mkdir_p!(generated_dir)

    fields_module = Module.concat(module_prefix, Fields)
    messages_module = Module.concat(module_prefix, Messages)
    groups_module = Module.concat(module_prefix, Groups)

    fields_source = generate_fields_module(fields_module, spec_data)
    groups_source = generate_groups_module(groups_module, spec_data)
    messages_source = generate_messages_module(messages_module, groups_module, spec_data)

    fields_file = Path.join(generated_dir, "fields.ex")
    groups_file = Path.join(generated_dir, "groups.ex")
    messages_file = Path.join(generated_dir, "messages.ex")

    File.write!(fields_file, fields_source)
    File.write!(groups_file, groups_source)
    File.write!(messages_file, messages_source)

    [{^fields_module, _}, {^groups_module, _}, {^messages_module, _}] =
      Code.compile_file(fields_file) ++
        Code.compile_file(groups_file) ++
        Code.compile_file(messages_file)

    modules = [fields_module, groups_module, messages_module]

    update_cache(cache_key, modules)

    {:ok, modules}
  end

  defp update_cache(cache_key, modules) do
    cache_path = Path.join(@generated_dir, @cache_file)

    cache_data =
      case File.read(cache_path) do
        {:ok, content} -> :erlang.binary_to_term(content)
        {:error, _} -> %{}
      end

    updated_cache = Map.put(cache_data, cache_key, modules)

    File.mkdir_p!(Path.dirname(cache_path))
    File.write!(cache_path, :erlang.term_to_binary(updated_cache))
  end

  defp generate_fields_module(module_name, spec_data) do
    tag_to_name_clauses =
      spec_data.fields
      |> Enum.map(fn {tag, %{name: name}} ->
        atom_name = name |> Macro.underscore()
        "  def tag_to_name(\"#{tag}\"), do: :#{atom_name}"
      end)
      |> Enum.join("\n")

    name_to_tag_clauses =
      spec_data.fields
      |> Enum.map(fn {tag, %{name: name}} ->
        atom_name = name |> Macro.underscore()
        "  def name_to_tag(:#{atom_name}), do: \"#{tag}\""
      end)
      |> Enum.join("\n")

    """
    defmodule #{inspect(module_name)} do
      @moduledoc \"\"\"
      Generated field mappings from FIX specification.
      \"\"\"

    #{tag_to_name_clauses}
      def tag_to_name(tag), do: String.to_atom("field_" <> tag)

    #{name_to_tag_clauses}
      def name_to_tag(_name), do: nil
    end
    """
  end

  defp generate_groups_module(module_name, spec_data) do
    all_group_specs = collect_all_group_specs(spec_data)

    group_parsers =
      all_group_specs
      |> Enum.sort_by(fn {name, _} -> name end)
      |> Enum.map(fn {group_name, group_structure} ->
        generate_group_parser(group_name, group_structure, spec_data)
      end)
      |> Enum.join("\n\n")

    """
    defmodule #{inspect(module_name)} do
      @moduledoc \"\"\"
      Generated repeating group parsers from FIX specification.
      \"\"\"

      alias FixAlchemy.GroupParser

    #{group_parsers}
    end
    """
  end

  defp collect_all_group_specs(spec_data) do
    component_groups =
      spec_data.components
      |> Enum.flat_map(fn {_name, structure} ->
        extract_group_specs(structure, spec_data)
      end)

    message_groups =
      spec_data.message_types
      |> Enum.flat_map(fn {_code, %{structure: structure}} ->
        extract_group_specs(structure, spec_data)
      end)

    (component_groups ++ message_groups)
    |> Enum.uniq_by(fn {name, _} -> name end)
  end

  defp extract_group_specs(structure, spec_data) do
    structure
    |> Enum.flat_map(fn
      {:group, group_name, _required, nested_structure} ->
        expanded = expand_components(nested_structure, spec_data)
        [{group_name, expanded} | extract_group_specs(nested_structure, spec_data)]

      _ ->
        []
    end)
  end

  defp generate_group_parser(group_name, group_structure, spec_data) do
    func_name = Macro.underscore(group_name)
    expanded = expand_components(group_structure, spec_data)

    {delimiter, field_atoms, nested_specs} = analyze_group_structure(expanded, spec_data)

    fields_set = inspect_atom_set(field_atoms)
    nested_code = inspect_nested_specs(nested_specs)

    """
      def parse_#{func_name}(fields) do
        spec = %{
          delimiter: :#{delimiter},
          fields: MapSet.new(#{fields_set}),
          nested: #{nested_code}
        }

        GroupParser.parse(fields, spec)
      end
    """
  end

  defp analyze_group_structure(expanded_structure, spec_data) do
    flat_fields =
      expanded_structure
      |> Enum.flat_map(fn
        {:field, name, _} -> [field_atom(name)]
        {:group, name, _, _} -> [field_atom(name)]
        _ -> []
      end)

    delimiter =
      case expanded_structure do
        [{:field, name, _} | _] -> field_atom(name)
        [{:group, name, _, _} | _] -> field_atom(name)
        _ -> :unknown
      end

    nested_specs =
      expanded_structure
      |> Enum.flat_map(fn
        {:group, name, _, nested_structure} ->
          nested_expanded = expand_components(nested_structure, spec_data)
          {nested_delim, nested_fields, deep_nested} = analyze_group_structure(nested_expanded, spec_data)
          [{field_atom(name), nested_delim, nested_fields, deep_nested}]
        _ ->
          []
      end)

    all_nested_field_atoms =
      nested_specs
      |> Enum.flat_map(fn {_count, _delim, fields, _deep} -> fields end)

    all_fields = (flat_fields ++ all_nested_field_atoms) |> Enum.uniq()

    {delimiter, all_fields, nested_specs}
  end

  defp generate_inline_group_spec(group_structure, spec_data) do
    {delimiter, field_atoms, nested_specs} = analyze_group_structure(group_structure, spec_data)
    fields_set = inspect_atom_set(field_atoms)
    nested_code = inspect_nested_specs(nested_specs)

    "%{delimiter: #{inspect(delimiter)}, fields: MapSet.new(#{fields_set}), nested: #{nested_code}}"
  end

  defp field_atom(name), do: name |> Macro.underscore() |> String.to_atom()

  defp inspect_atom_set(atoms) do
    inner = atoms |> Enum.map(&inspect/1) |> Enum.join(", ")
    "[#{inner}]"
  end

  defp inspect_nested_specs([]), do: "[]"

  defp inspect_nested_specs(specs) do
    inner =
      specs
      |> Enum.map(fn {count_field, delimiter, field_atoms, deep_nested} ->
        fields_set = inspect_atom_set(field_atoms)
        nested_code = inspect_nested_specs(deep_nested)

        "{#{inspect(count_field)}, %{delimiter: #{inspect(delimiter)}, fields: MapSet.new(#{fields_set}), nested: #{nested_code}}}"
      end)
      |> Enum.join(", ")

    "[#{inner}]"
  end

  defp generate_messages_module(module_name, groups_module, spec_data) do
    message_data =
      spec_data.message_types
      |> Enum.map(fn {code, %{name: name, structure: structure}} ->
        {code, name, structure}
      end)
      |> Enum.sort_by(fn {code, _, _} -> code end)

    parse_dispatchers =
      message_data
      |> Enum.map(fn {code, name, _structure} ->
        func_name = name |> Macro.underscore()
        "  def parse(\"#{code}\", fields), do: parse_#{func_name}(fields)"
      end)
      |> Enum.join("\n")

    message_parsers =
      message_data
      |> Enum.map(fn {_code, name, structure} ->
        generate_message_parser_impl(name, structure, groups_module, spec_data)
      end)
      |> Enum.join("\n\n")

    """
    defmodule #{inspect(module_name)} do
      @moduledoc \"\"\"
      Generated message parsers from FIX specification.
      \"\"\"

    #{parse_dispatchers}
      def parse(_msg_type, _fields), do: {:error, :unknown_message_type}

    #{message_parsers}
    end
    """
  end

  defp expand_components(structure, spec_data) do
    structure
    |> Enum.flat_map(fn
      {:component, comp_name, _required} ->
        case Map.get(spec_data.components, comp_name) do
          nil -> []
          comp_structure -> expand_components(comp_structure, spec_data)
        end

      {:group, group_name, required, group_structure} ->
        [{:group, group_name, required, expand_components(group_structure, spec_data)}]

      other ->
        [other]
    end)
  end

  defp generate_message_parser_impl(name, structure, _groups_module, spec_data) do
    func_name = name |> Macro.underscore()

    expanded_structure = expand_components(structure, spec_data)

    field_extractions =
      expanded_structure
      |> Enum.filter(fn
        {:field, _, _} -> true
        _ -> false
      end)
      |> Enum.map(fn {:field, field_name, _required} ->
        field_atom = field_name |> Macro.underscore() |> String.to_atom()
        {field_atom, "      #{field_atom}: Keyword.get(fields, :#{field_atom})"}
      end)
      |> Enum.uniq_by(fn {field_atom, _} -> field_atom end)
      |> Enum.map(fn {_, extraction} -> extraction end)
      |> Enum.join(",\n")

    has_groups =
      Enum.any?(expanded_structure, fn
        {:group, _, _, _} -> true
        _ -> false
      end)

    group_extractions =
      if has_groups do
        expanded_structure
        |> Enum.filter(fn
          {:group, _, _, _} -> true
          _ -> false
        end)
        |> Enum.map(fn {:group, group_name, _required, group_structure} ->
          group_atom = group_name |> Macro.underscore() |> String.to_atom()
          spec_code = generate_inline_group_spec(group_structure, spec_data)

          {group_atom,
           "      #{group_atom}: FixAlchemy.GroupParser.parse(fields, #{spec_code})"}
        end)
        |> Enum.uniq_by(fn {group_atom, _} -> group_atom end)
        |> Enum.map(fn {_, extraction} -> extraction end)
        |> Enum.join(",\n")
      else
        ""
      end

    all_extractions =
      [field_extractions, group_extractions]
      |> Enum.reject(&(&1 == ""))
      |> Enum.join(",\n")

    """
      def parse_#{func_name}(fields) do
        %{
    #{all_extractions}
        }
      end
    """
  end
end
