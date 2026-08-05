defmodule FixAlchemy.SessionSupervisor do
  @moduledoc """
  Per-session supervision tree for one FIX connection.

  Supervises the session `Client` for a single `{connection_id, session_name}`
  pair, alongside any per-session subscriber processes the caller supplies via
  the `:handlers` option. The client starts first; the subscribers follow and
  register their interest with it. Under `:rest_for_one`, a subscriber that
  crashes restarts alone, while a client restart also restarts the subscribers
  after it — so they re-subscribe against the fresh session.

  The session is named by `:session_name` (default `:trading`) and serves the
  roles given by `:session_roles` (default `[:trading, :market_data]`), which
  are the value of its registry entry — the source `FixAlchemy.SessionDirectory`
  resolves a role against.

  `:handlers` is a list of modules (or child specs); each module receives the
  full connection `opts`. The generic engine ships no handlers — a broker
  adapter supplies its own (e.g. handshake, market-data, and portfolio
  subscribers).

  The connection's dictionary is built before any child starts. A dictionary
  that cannot be built fails the start with that reason.
  """

  use Supervisor

  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts) do
    connection_id = Keyword.fetch!(opts, :connection_id)
    session_name = Keyword.get(opts, :session_name, :trading)
    roles = Keyword.get(opts, :session_roles, [:trading, :market_data])

    name =
      {:via, Registry, {FixAlchemy.Registry, {connection_id, session_name, :supervisor}, roles}}

    Supervisor.start_link(__MODULE__, opts, name: name)
  end

  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    connection_id = Keyword.fetch!(opts, :connection_id)
    session_name = Keyword.get(opts, :session_name, :trading)

    %{
      id: {__MODULE__, connection_id, session_name},
      start: {__MODULE__, :start_link, [opts]},
      restart: :temporary,
      type: :supervisor
    }
  end

  @spec stop(binary(), FixAlchemy.SessionConfig.name()) :: :ok
  def stop(connection_id, session_name) do
    case Registry.lookup(FixAlchemy.Registry, {connection_id, session_name, :supervisor}) do
      [{pid, _}] -> Supervisor.stop(pid)
      [] -> :ok
    end
  end

  @impl true
  def init(opts) do
    FixAlchemy.Parser.init(opts)

    handlers = Keyword.get(opts, :handlers, [])

    children =
      [Supervisor.child_spec({FixAlchemy.Client, opts}, restart: :transient)] ++
        Enum.map(handlers, &handler_child(&1, opts))

    Supervisor.init(children, strategy: :rest_for_one, max_restarts: 5, max_seconds: 60)
  end

  defp handler_child(module, opts) when is_atom(module), do: {module, opts}
  defp handler_child(child_spec, _opts), do: child_spec
end
