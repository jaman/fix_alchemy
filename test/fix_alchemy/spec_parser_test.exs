defmodule FixAlchemy.SpecParserTest do
  use ExUnit.Case, async: false

  alias FixAlchemy.SpecParser

  @spec_file Path.join([__DIR__, "..", "..", "examples", "specs", "FIX44.xml"])

  describe "parse_spec_file/1" do
    test "parses FIX version from XML" do
      {:ok, spec} = SpecParser.parse_spec_file(@spec_file)
      assert spec.version.major == "4"
      assert spec.version.minor == "4"
      assert spec.version.type == "FIX"
    end

    test "the dictionary states the BeginString it speaks" do
      {:ok, spec} = SpecParser.parse_spec_file(@spec_file)
      assert SpecParser.begin_string(spec) == "FIX.4.4"
    end

    test "a transport dictionary states its own BeginString" do
      transport = Path.join([__DIR__, "..", "..", "examples", "specs", "FIXT1.1.xml"])
      {:ok, spec} = SpecParser.parse_spec_file(transport)

      assert spec.version.type == "FIXT"
      assert SpecParser.begin_string(spec) == "FIXT.1.1"
    end

    test "a merged spec keeps the transport dictionary's BeginString" do
      dir = Path.join([__DIR__, "..", "..", "examples", "specs"])
      {:ok, transport} = SpecParser.parse_spec_file(Path.join(dir, "FIXT1.1.xml"))
      {:ok, application} = SpecParser.parse_spec_file(Path.join(dir, "FIX50SP2.xml"))

      assert transport |> SpecParser.merge(application) |> SpecParser.begin_string() ==
               "FIXT.1.1"
    end

    test "extracts field definitions" do
      {:ok, spec} = SpecParser.parse_spec_file(@spec_file)

      assert spec.fields["1"] == %{name: "Account", type: "STRING", enums: []}
      assert spec.fields["8"] == %{name: "BeginString", type: "STRING", enums: []}

      assert %{name: "MsgType", type: "STRING", enums: enums} = spec.fields["35"]
      assert is_list(enums)
      assert length(enums) > 0

      assert map_size(spec.fields) > 900
    end

    test "extracts message type definitions" do
      {:ok, spec} = SpecParser.parse_spec_file(@spec_file)

      assert %{name: "Logon", category: "admin"} = spec.message_types["A"]
      assert %{name: "UserRequest", category: category} = spec.message_types["BE"]
      assert category in ["app", "admin"]

      assert map_size(spec.message_types) > 90
    end

    test "returns error for non-existent file" do
      assert {:error, _reason} = SpecParser.parse_spec_file("non_existent.xml")
    end
  end
end
