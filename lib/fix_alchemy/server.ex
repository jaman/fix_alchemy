defmodule FixAlchemy.Server do
  @moduledoc """
  A FIX acceptor: listens for initiators and runs a session for each.

  Where `FixAlchemy.Client` dials a venue, a server waits to be dialed. It owns
  a listening socket, and every connection it accepts becomes a
  `FixAlchemy.Server.Session` that identifies itself by its Logon before it
  becomes a session at all.

  Both sides run the same `FixAlchemy.Engine`, so an accepted session behaves
  the same as an initiated one once logon is complete: subscribers receive
  `{:fix, type, raw, meta}`, sequence recovery and validation work the same way,
  and sessions register in `FixAlchemy.Registry` under
  `{connection_id, session_name}`.

      {:ok, _server} =
        FixAlchemy.Server.start_link(
          server_id: "acme",
          port: 5001,
          spec_file: "priv/specs/FIX44.xml",
          validate_inbound: true,
          sessions: [
            [
              connection_id: "acme_client",
              sender_comp_id: "ACME",
              target_comp_id: "CLIENT",
              handlers: [MyApp.OrderHandler]
            ]
          ]
        )

  ## Options

    * `:server_id` - names the server in the registry (required)
    * `:port` - the port to listen on; 0 asks the operating system for one,
      readable afterwards with `port/1` (required)
    * `:sessions` - the sessions this server accepts, each carrying at least
      `:sender_comp_id` and `:target_comp_id`; see `FixAlchemy.Server.Logon`
      (required)
    * `:spec_file` / `:app_spec_file` - the FIX dictionary, as
      `FixAlchemy.Parser.init/1` takes them
    * `:tls` - accept TLS rather than plain TCP; pass `:certfile` and `:keyfile`
      (or any other `:ssl` server option) in `:tls_opts`
    * `:ip` - the interface to bind, default all
    * `:authenticate` - a function replacing per-session credential checking
    * `:validate_inbound` - check every inbound message and Reject a bad one,
      default `false`; an acceptor exposed to a counterparty it does not control
      should turn this on
    * `:sequence_recovery`, `:validate_checksum`, `:message_store`,
      `:routing_keys` - passed to each session's `FixAlchemy.Engine`

  Everything a matched session declares overrides the server-wide value, so one
  server can accept sessions with different handlers, roles, or storage.
  """

  use Supervisor

  alias FixAlchemy.Parser
  alias FixAlchemy.Server.Acceptor

  @doc """
  Start an acceptor.

  Returns `{:error, {:invalid_config, reason}}` when the options cannot describe
  a working server; no process is started in that case.
  """
  @spec start_link(keyword()) :: Supervisor.on_start() | {:error, {:invalid_config, term()}}
  def start_link(opts) do
    with :ok <- validate(opts) do
      server_id = Keyword.fetch!(opts, :server_id)
      Supervisor.start_link(__MODULE__, opts, name: via(server_id, :supervisor))
    end
  end

  @doc """
  Check that `opts` describe a startable server.

  Reports the first problem it finds. `start_link/1` calls this itself; call it
  directly to check a configuration before committing to it.
  """
  @spec validate(keyword()) :: :ok | {:error, {:invalid_config, term()}}
  def validate(opts) do
    with :ok <- check_server_id(opts),
         :ok <- check_port(opts),
         :ok <- check_sessions(opts) do
      check_dictionary(opts)
    end
  end

  defp check_server_id(opts) do
    case Keyword.get(opts, :server_id) do
      id when is_binary(id) and id != "" -> :ok
      other -> invalid("`:server_id` must be a non-empty string, got #{inspect(other)}")
    end
  end

  defp check_port(opts) do
    case Keyword.get(opts, :port) do
      port when is_integer(port) and port >= 0 and port <= 65_535 -> :ok
      other -> invalid("`:port` must be an integer from 0 to 65535, got #{inspect(other)}")
    end
  end

  defp check_sessions(opts) do
    case Keyword.get(opts, :sessions) do
      [_first | _rest] = sessions -> check_each_session(sessions)
      other -> invalid("`:sessions` must be a non-empty list, got #{inspect(other)}")
    end
  end

  defp check_each_session(sessions) do
    Enum.find_value(sessions, :ok, fn session ->
      cond do
        not is_list(session) and not is_map(session) ->
          invalid("each session must be a keyword list or map, got #{inspect(session)}")

        blank?(session_value(session, :sender_comp_id)) ->
          invalid("session #{inspect(session)} is missing `:sender_comp_id`")

        blank?(session_value(session, :target_comp_id)) ->
          invalid("session #{inspect(session)} is missing `:target_comp_id`")

        true ->
          nil
      end
    end)
  end

  defp check_dictionary(opts) do
    Parser.init(opts)
    :ok
  rescue
    error -> invalid("the FIX dictionary could not be loaded: #{Exception.message(error)}")
  end

  defp session_value(session, key) when is_map(session), do: Map.get(session, key)
  defp session_value(session, key), do: Keyword.get(session, key)

  defp blank?(value), do: is_nil(value) or value == ""

  defp invalid(reason), do: {:error, {:invalid_config, reason}}

  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    %{
      id: {__MODULE__, Keyword.fetch!(opts, :server_id)},
      start: {__MODULE__, :start_link, [opts]},
      type: :supervisor
    }
  end

  @doc "The port the server is listening on, resolved when `:port` was 0."
  @spec port(binary()) :: :inet.port_number()
  def port(server_id), do: GenServer.call(via(server_id, :acceptor), :port)

  @doc "Stop the server and every session it is running."
  @spec stop(binary()) :: :ok
  def stop(server_id) do
    case Registry.lookup(FixAlchemy.Registry, {:server, server_id, :supervisor}) do
      [{pid, _value}] -> Supervisor.stop(pid)
      [] -> :ok
    end
  end

  @doc "The sessions this server currently has open, as `{connection_id, session_name}`."
  @spec sessions(binary()) :: [{binary() | nil, atom() | binary()}]
  def sessions(server_id) do
    server_id
    |> session_pids()
    |> Enum.flat_map(fn pid ->
      case FixAlchemy.Server.Session.session_key(pid) do
        nil -> []
        key -> [key]
      end
    end)
  end

  @doc false
  @spec session_pids(binary()) :: [pid()]
  def session_pids(server_id) do
    FixAlchemy.Registry
    |> Registry.lookup({:server, server_id, :sessions})
    |> case do
      [{supervisor, _value}] ->
        supervisor
        |> DynamicSupervisor.which_children()
        |> Enum.flat_map(fn
          {_id, pid, _type, _modules} when is_pid(pid) -> [pid]
          _other -> []
        end)

      [] ->
        []
    end
  end

  @doc false
  @spec via(binary(), atom()) :: {:via, Registry, term()}
  def via(server_id, role) do
    {:via, Registry, {FixAlchemy.Registry, {:server, server_id, role}}}
  end

  @impl true
  def init(opts) do
    server_id = Keyword.fetch!(opts, :server_id)
    {spec_name, spec_modules} = Parser.init(opts)

    opts = Keyword.merge(opts, spec_name: spec_name, spec_modules: spec_modules)

    children = [
      {DynamicSupervisor, strategy: :one_for_one, name: via(server_id, :sessions)},
      {Acceptor, opts}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end
end
