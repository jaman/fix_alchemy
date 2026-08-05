defmodule FixAlchemy.BackendConfigTest do
  @moduledoc """
  The baseline connection form offers a historical-source choice, because FIX
  carries no history of its own and every venue therefore needs one.
  """

  use ExUnit.Case, async: true

  alias FixAlchemy.Backend

  defp field(name), do: Enum.find(Backend.default_fields(), &(&1.name == name))

  test "a historical source can be chosen on any FIX connection" do
    assert %{group: :historical, type: :select} = field(:historical_source)
  end

  test "the historical source offers no options of its own" do
    assert field(:historical_source).options == []
  end

  test "a custom historical module can be named" do
    assert %{group: :historical, type: :string} = field(:historical_module)
  end

  test "history settings are not overridden per session" do
    assert field(:historical_source).overridable == false
    assert field(:historical_module).overridable == false
  end

  test "the form lays history out in its own section" do
    assert Enum.any?(Backend.default_groups(), &(&1.id == :historical))
  end

  test "no optional choice starts on a value that would be sent unasked" do
    for field <- Backend.default_fields(),
        field.type == :select,
        field.required == false,
        options = Map.get(field, :options, []),
        options != [] do
      assert hd(options).value == "",
             "#{field.name} offers #{inspect(hd(options).value)} first, which a form submits when the user chooses nothing"
    end
  end

  test "the FIX version is taken from the dictionary unless overridden" do
    refute Map.has_key?(field(:fix_version), :default)
  end

  test "every field belongs to a declared group" do
    declared = MapSet.new(Backend.default_groups(), & &1.id)

    for field <- Backend.default_fields() do
      assert MapSet.member?(declared, field.group), "#{field.name} is in an undeclared group"
    end
  end
end
