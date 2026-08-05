defmodule FixAlchemy.DictionaryOptionsTest do
  @moduledoc """
  A session's dictionaries come from its own options, so connections to venues
  speaking different dialects run side by side. Application configuration does
  not supply them.
  """

  use ExUnit.Case, async: false

  alias FixAlchemy.Parser

  @spec_file Path.join([__DIR__, "..", "..", "examples", "specs", "FIX44.xml"])
  @transport Path.join([__DIR__, "..", "..", "examples", "specs", "FIXT1.1.xml"])
  @application Path.join([__DIR__, "..", "..", "examples", "specs", "FIX50SP2.xml"])

  test "a session names its own dictionary" do
    assert {"fix44", _modules} = Parser.init(spec_file: @spec_file)
  end

  test "two sessions run on different dictionaries at once" do
    {versioned, _modules} = Parser.init(spec_file: @spec_file)
    {transport, _modules} = Parser.init(spec_file: @transport, app_spec_file: @application)

    assert versioned == "fix44"
    assert transport == "fixt1_1_fix50_sp2"
  end

  test "a session with no dictionary is refused" do
    assert_raise RuntimeError, ~r/spec_file/, fn -> Parser.init([]) end
  end

  test "application configuration does not supply a dictionary" do
    Application.put_env(:fix_alchemy, :spec_file, @spec_file)
    on_exit(fn -> Application.delete_env(:fix_alchemy, :spec_file) end)

    assert_raise RuntimeError, ~r/spec_file/, fn -> Parser.init([]) end
  end

  test "the environment does not supply a dictionary" do
    System.put_env("FIX_SPEC_FILE", @spec_file)
    on_exit(fn -> System.delete_env("FIX_SPEC_FILE") end)

    assert_raise RuntimeError, ~r/spec_file/, fn -> Parser.init([]) end
  end
end
