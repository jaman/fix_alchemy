defmodule FixAlchemyTest do
  use ExUnit.Case

  test "module is defined" do
    assert Code.ensure_loaded?(FixAlchemy)
  end
end
