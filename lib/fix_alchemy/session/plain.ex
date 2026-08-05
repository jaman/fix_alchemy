defmodule FixAlchemy.Session.Plain do
  @moduledoc """
  The plain-FIX session handler for the baseline `:fix` backend.

  Uses `FixAlchemy.Session` with no overrides: subscribes to logon and marks the
  session ready the moment logon is accepted.
  """

  use FixAlchemy.Session
end
