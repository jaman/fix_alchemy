defmodule FixAlchemy.SessionSupervisor do
  @moduledoc """
  Per-session supervision tree for one FIX connection.

  Supervises the session `Client` for a single `{connection_id, session_type}`
  pair, alongside any per-session handler processes the caller supplies via the
  `:handlers` option. Handlers are started before the client and restart
  independently when a message crashes them; the client restarts on abnormal
  exits, re-establishing the session.

  `:handlers` is a list of modules (or child specs); each module receives the
  full connection `opts`. The generic engine ships no handlers — a broker
  adapter supplies its own (e.g. market-data and portfolio processes).
  """

  use Supervisor

  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts) do
    connection_id = Keyword.fetch!(opts, :connection_id)
    session_type = Keyword.get(opts, :session_type, :trading)

    name =
      {:via, Registry, {FixAlchemy.Registry, {connection_id, session_type, :supervisor}}}

    Supervisor.start_link(__MODULE__, opts, name: name)
  end

  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    connection_id = Keyword.fetch!(opts, :connection_id)
    session_type = Keyword.get(opts, :session_type, :trading)

    %{
      id: {__MODULE__, connection_id, session_type},
      start: {__MODULE__, :start_link, [opts]},
      restart: :temporary,
      type: :supervisor
    }
  end

  @spec stop(binary(), atom()) :: :ok
  def stop(connection_id, session_type) do
    case Registry.lookup(FixAlchemy.Registry, {connection_id, session_type, :supervisor}) do
      [{pid, _}] -> Supervisor.stop(pid)
      [] -> :ok
    end
  end

  @impl true
  def init(opts) do
    handlers = Keyword.get(opts, :handlers, [])

    children =
      Enum.map(handlers, &handler_child(&1, opts)) ++
        [Supervisor.child_spec({FixAlchemy.Client, opts}, restart: :transient)]

    Supervisor.init(children, strategy: :one_for_one, max_restarts: 5, max_seconds: 60)
  end

  defp handler_child(module, opts) when is_atom(module), do: {module, opts}
  defp handler_child(child_spec, _opts), do: child_spec
end
