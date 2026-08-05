defmodule FixAlchemy.Portfolio.Plain do
  @moduledoc """
  The plain-FIX portfolio handler for the baseline `:fix` backend.

  Uses `FixAlchemy.Portfolio` with no overrides: working orders from
  ExecutionReports, net-per-symbol positions, and an account-id summary.
  """

  use FixAlchemy.Portfolio
end
