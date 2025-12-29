defmodule FixAlchemy.SpecParserTest do
  use ExUnit.Case, async: false

  alias FixAlchemy.SpecParser

  @spec_file Path.join([__DIR__, "..", "..", "..", "FIXFXCM10.xml"])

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

  describe "populate_ets_tables/2" do
    test "creates ETS tables with spec-specific names" do
      {:ok, spec_data} = SpecParser.parse_spec_file(@spec_file)
      spec_hash = SpecParser.populate_ets_tables(spec_data, @spec_file)

      # Tables should exist
      assert :ets.whereis(:"fix_fields_#{spec_hash}") != :undefined
      assert :ets.whereis(:"fix_message_types_#{spec_hash}") != :undefined

      # Should be able to lookup field names
      assert [{_, :account}] = :ets.lookup(:"fix_fields_#{spec_hash}", "1")
      assert [{_, :msg_type}] = :ets.lookup(:"fix_fields_#{spec_hash}", "35")

      # Should be able to lookup message types
      assert [{_, :logon}] = :ets.lookup(:"fix_message_types_#{spec_hash}", "A")

      # Cleanup
      :ets.delete(:"fix_fields_#{spec_hash}")
      :ets.delete(:"fix_message_types_#{spec_hash}")
    end

    test "converts field names to snake_case atoms" do
      {:ok, spec_data} = SpecParser.parse_spec_file(@spec_file)
      spec_hash = SpecParser.populate_ets_tables(spec_data, @spec_file)

      # BeginString -> begin_string
      assert [{_, :begin_string}] = :ets.lookup(:"fix_fields_#{spec_hash}", "8")

      # MsgSeqNum -> msg_seq_num
      assert [{_, :msg_seq_num}] = :ets.lookup(:"fix_fields_#{spec_hash}", "34")

      # Cleanup
      :ets.delete(:"fix_fields_#{spec_hash}")
      :ets.delete(:"fix_message_types_#{spec_hash}")
    end
  end

  describe "parse_and_populate/1" do
    setup do
      # Cleanup any existing tables before each test
      :ets.all()
      |> Enum.filter(&is_atom/1)
      |> Enum.filter(&(Atom.to_string(&1) |> String.starts_with?("fix_")))
      |> Enum.each(&:ets.delete/1)

      :ok
    end

    test "parses spec and populates ETS tables" do
      spec_hash = SpecParser.parse_and_populate(@spec_file)

      assert is_integer(spec_hash)
      assert :ets.whereis(:"fix_fields_#{spec_hash}") != :undefined
      assert :ets.whereis(:"fix_message_types_#{spec_hash}") != :undefined

      # Cleanup
      :ets.delete(:"fix_fields_#{spec_hash}")
      :ets.delete(:"fix_message_types_#{spec_hash}")
    end

    test "raises error for invalid file" do
      assert_raise RuntimeError, ~r/Failed to parse FIX spec/, fn ->
        SpecParser.parse_and_populate("non_existent.xml")
      end
    end

    test "creates deterministic hash for same file" do
      # Parse the spec file
      spec_hash1 = SpecParser.parse_and_populate(@spec_file)

      # Calculate what the hash should be
      expected_hash = :erlang.phash2(@spec_file)

      # Hash should be deterministic
      assert spec_hash1 == expected_hash

      # Cleanup
      :ets.delete(:"fix_fields_#{spec_hash1}")
      :ets.delete(:"fix_message_types_#{spec_hash1}")
    end
  end
end
