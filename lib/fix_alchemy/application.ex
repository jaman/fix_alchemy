defmodule FixAlchemy.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      {Registry, keys: :unique, name: FixAlchemy.Registry},
      FixAlchemy.SessionStatus,
      {DynamicSupervisor, strategy: :one_for_one, name: FixAlchemy.ClientSupervisor}
    ]

    opts = [strategy: :one_for_one, name: FixAlchemy.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
