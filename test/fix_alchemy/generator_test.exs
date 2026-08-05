defmodule FixAlchemy.GeneratorTest do
  use ExUnit.Case

  alias FixAlchemy.Generator

  @spec_file Path.join([__DIR__, "..", "..", "examples", "specs", "FIX44.xml"])

  test "default generated directory resolves to a usable path when unconfigured" do
    configured = Application.get_env(:fix_alchemy, :generated_dir)
    Application.delete_env(:fix_alchemy, :generated_dir)
    on_exit(fn -> Application.put_env(:fix_alchemy, :generated_dir, configured) end)

    default_dir = Generator.generated_dir()

    assert is_binary(default_dir)
    assert String.ends_with?(default_dir, "generated")
    assert Path.type(default_dir) == :absolute
  end

  test "writes generated sources to the configured directory, never into lib" do
    {:ok, _modules} = Generator.generate(@spec_file)
    configured_dir = Application.get_env(:fix_alchemy, :generated_dir)

    assert File.exists?(Path.join([configured_dir, "fix44", "fields.ex"]))
    refute File.exists?("lib/fix_alchemy/generated")
  end

  test "the generated spec reports the BeginString its dictionary declares" do
    {:ok, modules} = Generator.generate(@spec_file)

    assert part(modules, "Meta").begin_string() == "FIX.4.4"
  end

  test "a dictionary pair reports the transport's BeginString" do
    dir = Path.join([__DIR__, "..", "..", "examples", "specs"])
    pair = {Path.join(dir, "FIXT1.1.xml"), Path.join(dir, "FIX50SP2.xml")}

    {:ok, modules} = Generator.generate(pair)

    assert part(modules, "Meta").begin_string() == "FIXT.1.1"
  end

  defp part(modules, suffix) do
    Enum.find(modules, &String.ends_with?(inspect(&1), "." <> suffix))
  end

  test "cached second call returns the same modules without regenerating" do
    {:ok, modules} = Generator.generate(@spec_file)

    {elapsed_us, {:ok, cached_modules}} = :timer.tc(fn -> Generator.generate(@spec_file) end)

    assert cached_modules == modules
    assert elapsed_us < 100_000
  end

  test "generated modules expose the current generator API" do
    {:ok, modules} = Generator.generate(@spec_file)
    fields_module = part(modules, "Fields")
    messages_module = part(modules, "Messages")

    assert function_exported?(fields_module, :data_tag?, 1)
    assert function_exported?(messages_module, :has_data_fields?, 1)
  end

  test "generated fields expose the spec's enumerated values" do
    {:ok, modules} = Generator.generate(@spec_file)
    fields_module = part(modules, "Fields")

    ord_types = fields_module.field_values("40")
    assert %{enum: "1", description: "MARKET"} in ord_types
    assert %{enum: "2", description: "LIMIT"} in ord_types
    assert %{enum: "3", description: "STOP"} in ord_types
    assert %{enum: "4", description: "STOP_LIMIT"} in ord_types

    tifs = fields_module.field_values("59")
    assert %{enum: "1", description: "GOOD_TILL_CANCEL"} in tifs
    assert %{enum: "4", description: "FILL_OR_KILL"} in tifs

    assert fields_module.field_values("55") == []
    assert fields_module.field_values("99999") == []
  end

  test "generated messages report which message types the spec defines" do
    {:ok, modules} = Generator.generate(@spec_file)
    messages_module = part(modules, "Messages")

    assert messages_module.defined?("D")
    assert messages_module.defined?("A")
    refute messages_module.defined?("zz")
  end
end
