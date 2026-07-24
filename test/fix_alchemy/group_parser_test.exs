defmodule FixAlchemy.GroupParserTest do
  use ExUnit.Case, async: true

  alias FixAlchemy.GroupParser

  describe "parse/2 flat groups" do
    test "splits entries on the delimiter field" do
      spec = %{
        delimiter: :md_entry_type,
        fields: MapSet.new([:md_entry_type, :md_entry_px]),
        nested: []
      }

      fields = [
        {:symbol, "EUR/USD"},
        {:md_entry_type, "0"},
        {:md_entry_px, "1.0828"},
        {:md_entry_type, "1"},
        {:md_entry_px, "1.0829"}
      ]

      assert GroupParser.parse(fields, spec) == [
               %{md_entry_type: "0", md_entry_px: "1.0828"},
               %{md_entry_type: "1", md_entry_px: "1.0829"}
             ]
    end

    test "a field outside the group ends the group" do
      spec = %{
        delimiter: :md_entry_type,
        fields: MapSet.new([:md_entry_type, :md_entry_px]),
        nested: []
      }

      fields = [
        {:md_entry_type, "0"},
        {:md_entry_px, "1.0828"},
        {:checksum, "123"},
        {:md_entry_type, "1"}
      ]

      assert GroupParser.parse(fields, spec) == [
               %{md_entry_type: "0", md_entry_px: "1.0828"}
             ]
    end
  end

  describe "parse/2 nested groups" do
    defp nested_spec do
      %{
        delimiter: :party_id,
        fields:
          MapSet.new([
            :party_id,
            :party_role,
            :no_party_sub_ids,
            :party_sub_id,
            :party_sub_id_type
          ]),
        nested: [
          {:no_party_sub_ids,
           %{
             delimiter: :party_sub_id,
             fields: MapSet.new([:party_sub_id, :party_sub_id_type]),
             nested: []
           }}
        ]
      }
    end

    test "parses nested entries in wire order without leaking nested fields" do
      fields = [
        {:party_id, "A"},
        {:party_role, "1"},
        {:no_party_sub_ids, "2"},
        {:party_sub_id, "s1"},
        {:party_sub_id_type, "t1"},
        {:party_sub_id, "s2"},
        {:party_sub_id_type, "t2"},
        {:party_id, "B"},
        {:party_role, "2"}
      ]

      assert GroupParser.parse(fields, nested_spec()) == [
               %{
                 party_id: "A",
                 party_role: "1",
                 no_party_sub_ids: [
                   %{party_sub_id: "s1", party_sub_id_type: "t1"},
                   %{party_sub_id: "s2", party_sub_id_type: "t2"}
                 ]
               },
               %{party_id: "B", party_role: "2"}
             ]
    end

    test "a declared but empty nested group parses to an empty list" do
      fields = [
        {:party_id, "A"},
        {:no_party_sub_ids, "0"},
        {:party_id, "B"}
      ]

      assert GroupParser.parse(fields, nested_spec()) == [
               %{party_id: "A", no_party_sub_ids: []},
               %{party_id: "B"}
             ]
    end
  end
end
