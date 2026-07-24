defmodule FixAlchemy.Generator do
  @moduledoc """
  Generates Elixir modules from FIX specification XML files.

  Parses FIX spec XML and generates compiled Elixir modules with field
  mappings, message parsers with repeating group support, and data-field
  metadata.

  Generated sources are build artifacts, written to a per-user cache
  directory (override with `config :fix_alchemy, :generated_dir`) and
  compiled at runtime — never into an application's `lib/`, so no mix
  project ever takes ownership of them. The cache key includes the spec
  file's mtime and a hash of the generator's own code, so both spec edits
  and generator changes regenerate automatically. Modules already loaded
  in the VM are reused only when their compiled md5 matches the cache,
  which recompiles over any stale copy a host application may have loaded.

  ## Usage

      {:ok, modules} = FixAlchemy.Generator.generate("FIX44.xml")

      alias FixAlchemy.Generated.Fix44.Messages
      position_data = Messages.parse_position_report(keyword_list)
  """

  require Logger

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

    cache_key = {abs_path, File.stat!(abs_path).mtime, generator_hash()}

    case check_cache(cache_key) do
      {:cached, modules} ->
        {:ok, modules}

      {:compile, entry} ->
        Enum.each(entry.files, &Code.compile_file/1)
        refreshed = %{entry | md5s: Enum.map(entry.modules, & &1.module_info(:md5))}
        update_cache(cache_key, refreshed)
        {:ok, entry.modules}

      :generate ->
        do_generate(abs_path, cache_key)
    end
  end

  @doc """
  Directory holding generated sources.

  Defaults to the per-user cache directory; override with
  `config :fix_alchemy, :generated_dir`.
  """
  @spec generated_dir() :: binary()
  def generated_dir do
    case Application.get_env(:fix_alchemy, :generated_dir) do
      nil ->
        :user_cache
        |> :filename.basedir("fix_alchemy")
        |> IO.chardata_to_string()
        |> Path.join("generated")

      configured ->
        configured
    end
  end

  defp generator_hash do
    :erlang.md5([
      __MODULE__.module_info(:md5),
      FixAlchemy.SpecParser.module_info(:md5)
    ])
  end

  defp cache_path, do: Path.join(generated_dir(), @cache_file)

  defp check_cache(cache_key) do
    with {:ok, content} <- File.read(cache_path()),
         %{^cache_key => entry} <- decode_cache(content),
         true <- Enum.all?(entry.files, &File.exists?/1) do
      if modules_current?(entry) do
        {:cached, entry.modules}
      else
        {:compile, entry}
      end
    else
      _stale_or_missing -> :generate
    end
  end

  defp decode_cache(content) do
    :erlang.binary_to_term(content)
  rescue
    ArgumentError -> %{}
  end

  defp modules_current?(entry) do
    entry.modules
    |> Enum.zip(entry.md5s)
    |> Enum.all?(fn {module, md5} ->
      :erlang.module_loaded(module) and module.module_info(:md5) == md5
    end)
  end

  defp do_generate(spec_file, cache_key) do
    {:ok, spec_data} = FixAlchemy.SpecParser.parse_spec_file(spec_file)

    spec_name =
      spec_file
      |> Path.basename(".xml")
      |> Macro.underscore()

    module_prefix = Module.concat([FixAlchemy.Generated, Macro.camelize(spec_name)])

    spec_dir = Path.join(generated_dir(), spec_name)

    File.mkdir_p!(spec_dir)

    fields_module = Module.concat(module_prefix, Fields)
    messages_module = Module.concat(module_prefix, Messages)
    groups_module = Module.concat(module_prefix, Groups)

    fields_source = generate_fields_module(fields_module, spec_data)
    groups_source = generate_groups_module(groups_module, spec_data)
    messages_source = generate_messages_module(messages_module, groups_module, spec_data)

    fields_file = Path.join(spec_dir, "fields.ex")
    groups_file = Path.join(spec_dir, "groups.ex")
    messages_file = Path.join(spec_dir, "messages.ex")

    File.write!(fields_file, fields_source)
    File.write!(groups_file, groups_source)
    File.write!(messages_file, messages_source)

    [{^fields_module, _}, {^groups_module, _}, {^messages_module, _}] =
      Code.compile_file(fields_file) ++
        Code.compile_file(groups_file) ++
        Code.compile_file(messages_file)

    modules = [fields_module, groups_module, messages_module]

    entry = %{
      modules: modules,
      files: [fields_file, groups_file, messages_file],
      md5s: Enum.map(modules, & &1.module_info(:md5))
    }

    update_cache(cache_key, entry)

    {:ok, modules}
  end

  defp update_cache(cache_key, entry) do
    cache_data =
      case File.read(cache_path()) do
        {:ok, content} -> decode_cache(content)
        {:error, _missing} -> %{}
      end

    updated_cache = Map.put(cache_data, cache_key, entry)

    File.mkdir_p!(Path.dirname(cache_path()))
    File.write!(cache_path(), :erlang.term_to_binary(updated_cache))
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

    data_tag_clauses =
      spec_data.fields
      |> Enum.filter(fn {_tag, field} -> data_type?(field) end)
      |> Enum.map(fn {tag, _field} -> "  def data_tag?(\"#{tag}\"), do: true" end)
      |> Enum.join("\n")

    """
    defmodule #{inspect(module_name)} do
      @moduledoc \"\"\"
      Generated field mappings from FIX specification.
      \"\"\"

    #{tag_to_name_clauses}
      def tag_to_name(tag), do: tag

    #{name_to_tag_clauses}
      def name_to_tag(_name), do: nil

    #{data_tag_clauses}
      def data_tag?(_tag), do: false

    #{field_values_clauses(spec_data)}
      def field_values(_tag), do: []
    end
    """
  end

  defp field_values_clauses(spec_data) do
    spec_data.fields
    |> Enum.filter(fn {_tag, %{enums: enums}} -> enums != [] end)
    |> Enum.map(fn {tag, %{enums: enums}} ->
      "  def field_values(\"#{tag}\"), do: #{inspect(enums, limit: :infinity)}"
    end)
    |> Enum.join("\n")
  end

  defp data_type?(%{type: type}), do: type in ["DATA", "XMLDATA"]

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

          {nested_delim, nested_fields, deep_nested} =
            analyze_group_structure(nested_expanded, spec_data)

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

    data_field_names =
      spec_data.fields
      |> Enum.filter(fn {_tag, field} -> data_type?(field) end)
      |> Enum.map(fn {_tag, %{name: name}} -> name end)
      |> MapSet.new()

    has_data_fields_clauses =
      message_data
      |> Enum.filter(fn {_code, _name, structure} ->
        structure_has_data_field?(structure, data_field_names, spec_data)
      end)
      |> Enum.map(fn {code, _name, _structure} ->
        "  def has_data_fields?(\"#{code}\"), do: true"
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

    #{defined_clauses(message_data)}
      def defined?(_msg_type), do: false

    #{has_data_fields_clauses}
      def has_data_fields?(_msg_type), do: false

    #{message_parsers}
    end
    """
  end

  defp defined_clauses(message_data) do
    message_data
    |> Enum.map(fn {code, _name, _structure} -> "  def defined?(\"#{code}\"), do: true" end)
    |> Enum.join("\n")
  end

  defp structure_has_data_field?(structure, data_field_names, spec_data) do
    structure
    |> expand_components(spec_data)
    |> Enum.any?(fn
      {:field, name, _required} ->
        MapSet.member?(data_field_names, name)

      {:group, _name, _required, nested_structure} ->
        structure_has_data_field?(nested_structure, data_field_names, spec_data)

      _other ->
        false
    end)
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

    group_lines =
      structure
      |> expand_components(spec_data)
      |> Enum.filter(&match?({:group, _, _, _}, &1))
      |> Enum.map(fn {:group, group_name, _required, group_structure} ->
        group_atom = group_name |> Macro.underscore() |> String.to_atom()
        spec_code = generate_inline_group_spec(group_structure, spec_data)

        extraction =
          "      #{group_atom}: " <>
            "if(Keyword.has_key?(fields, :#{group_atom}), " <>
            "do: FixAlchemy.GroupParser.parse(fields, #{spec_code}), else: [])"

        {group_atom, extraction}
      end)
      |> Enum.uniq_by(fn {group_atom, _} -> group_atom end)
      |> Enum.map(fn {_, extraction} -> extraction end)

    render_parser(func_name, group_lines)
  end

  defp render_parser(func_name, []) do
    "  def parse_#{func_name}(_fields), do: %{}\n"
  end

  defp render_parser(func_name, group_lines) do
    body = Enum.join(group_lines, ",\n")

    """
      def parse_#{func_name}(fields) do
        %{
    #{body}
        }
      end
    """
  end
end
