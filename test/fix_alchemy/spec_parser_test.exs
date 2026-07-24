defmodule FixAlchemy.SpecParserTest do
  use ExUnit.Case, async: false

  alias FixAlchemy.SpecParser

  @spec_file Path.join([__DIR__, "..", "..", "priv", "specs", "FIX44.xml"])

  describe "parse_spec_file/1" do
    test "parses FIX version from XML" do
      {:ok, spec} = SpecParser.parse_spec_file(@spec_file)
      assert spec.version.major == "4"
      assert spec.version.minor == "4"
    end

    test "extracts field definitions" do
      {:ok, spec} = SpecParser.parse_spec_file(@spec_file)

      # Check some known fields
      assert spec.fields["1"] == %{name: "Account", type: "STRING", enums: []}
      assert spec.fields["8"] == %{name: "BeginString", type: "STRING", enums: []}

      # Field 35 (MsgType) has enums, so just check structure
      assert %{name: "MsgType", type: "STRING", enums: enums} = spec.fields["35"]
      assert is_list(enums)
      assert length(enums) > 0

      # Should have many fields
      assert map_size(spec.fields) > 900
    end

    test "extracts message type definitions" do
      {:ok, spec} = SpecParser.parse_spec_file(@spec_file)

      # Check some known message types
      assert %{name: "Logon", category: "admin"} = spec.message_types["A"]
      assert %{name: "UserRequest", category: category} = spec.message_types["BE"]
      assert category in ["app", "admin"]

      # Should have many message types
      assert map_size(spec.message_types) > 90
    end

    test "returns error for non-existent file" do
      assert {:error, _reason} = SpecParser.parse_spec_file("non_existent.xml")
    end
  end
end
