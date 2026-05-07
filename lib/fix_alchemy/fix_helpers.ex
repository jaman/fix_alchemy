defmodule FixAlchemy.FixHelpers do
  @moduledoc """
  Macros and helpers for working with FIX messages using symbolic field names.

  Provides compile-time translation of field names to tag numbers for performance.
  """

  defmacro __using__(opts) do
    spec_path = Keyword.get(opts, :spec_path)

    quote do
      require FixAlchemy.FixHelpers
      import FixAlchemy.FixHelpers

      @fix_spec_path unquote(spec_path) || Application.compile_env(:fix_alchemy, :spec_file)

      if @fix_spec_path do
        @fix_fields FixAlchemy.SpecLoader.load_spec(@fix_spec_path)

        def __fix_field__(name) when is_atom(name) do
          Map.get(@fix_fields, name)
        end
      else
        def __fix_field__(_name), do: nil
      end
    end
  end

  @doc """
  Translate a field name to its tag number at compile time.

  ## Examples

      fix_tag(:Account)        # => 1
      fix_tag(:CashOutstanding) # => 901
      fix_tag(:EndCash)        # => 922
  """
  defmacro fix_tag(field_name) when is_atom(field_name) do
    quote do
      __fix_field__(unquote(field_name))
    end
  end

  @doc """
  Get a field value from a FIX message map using symbolic name.

  ## Examples

      fix_get(msg, :Account)
      fix_get(msg, :CashOutstanding)
  """
  defmacro fix_get(map, field_name) when is_atom(field_name) do
    quote do
      Map.get(unquote(map), __fix_field__(unquote(field_name)))
    end
  end

  @doc """
  Build a map with symbolic field names that get translated to tag numbers.

  ## Examples

      fix_map(%{
        balance: fix_get(collateral, :CashOutstanding),
        equity: fix_get(collateral, :EndCash),
        account_id: fix_get(collateral, :Account)
      })
  """
  defmacro fix_map(map_ast) do
    map_ast
  end
end
