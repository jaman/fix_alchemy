defmodule FixAlchemy.SessionDirectory do
  @moduledoc """
  The sessions a connection is running, and the roles each one serves.

  Every session registers its supervisor under `{connection_id, name,
  :supervisor}` with its roles as the registration value, so the sessions of a
  connection and their purposes are read from the registry rather than from the
  connection's config, and are forgotten the moment a session stops.

  Names are returned sorted, so a role that two sessions declare resolves to the
  same one on every call.
  """

  alias FixAlchemy.SessionConfig

  @doc "The `{name, roles}` of every running session of `connection_id`."
  @spec sessions(binary()) :: [{SessionConfig.name(), [SessionConfig.role()]}]
  def sessions(connection_id) do
    FixAlchemy.Registry
    |> Registry.select([
      {{{:"$1", :"$2", :supervisor}, :_, :"$3"}, [{:==, :"$1", connection_id}],
       [{{:"$2", :"$3"}}]}
    ])
    |> Enum.map(fn {name, roles} -> {name, List.wrap(roles)} end)
    |> Enum.sort_by(fn {name, _roles} -> to_string(name) end)
  end

  @doc "The names of every running session of `connection_id`, sorted."
  @spec names(binary()) :: [SessionConfig.name()]
  def names(connection_id) do
    connection_id |> sessions() |> Enum.map(&elem(&1, 0))
  end

  @doc """
  The name of the session serving `role`.

  Falls back to a session serving `:trading` when none declares `role`, so a
  connection with no session of its own for a purpose uses its trading session
  for it. Returns `:error` when neither exists.
  """
  @spec resolve(binary(), SessionConfig.role()) :: {:ok, SessionConfig.name()} | :error
  def resolve(connection_id, role) do
    sessions = sessions(connection_id)

    case Enum.find(sessions, fn {_name, roles} -> role in roles end) do
      {name, _roles} -> {:ok, name}
      nil -> sessions |> Enum.find(fn {_name, roles} -> :trading in roles end) |> resolved()
    end
  end

  @doc "The roles session `name` of `connection_id` serves."
  @spec roles(binary(), SessionConfig.name()) :: [SessionConfig.role()]
  def roles(connection_id, name) do
    case Registry.lookup(FixAlchemy.Registry, {connection_id, name, :supervisor}) do
      [{_pid, roles}] -> List.wrap(roles)
      [] -> []
    end
  end

  defp resolved(nil), do: :error
  defp resolved({name, _roles}), do: {:ok, name}
end
