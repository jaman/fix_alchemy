defmodule FixAlchemy.Server.Acceptor do
  @moduledoc """
  Owns an acceptor's listening socket and turns each connection into a session.

  Accepting blocks, so it happens in a linked process that hands the socket back
  and exits. This process then starts a `FixAlchemy.Server.Session` under the
  server's `DynamicSupervisor`, transfers socket ownership to it, and waits for
  the next connection. A session that dies takes only its own connection with
  it.

  A failed TLS handshake, a peer that aborts mid-accept, a session that fails to
  start, and a crash in the accepting task are each logged, and accepting
  continues. The listener stops when its own socket closes.

  Started by `FixAlchemy.Server`; it holds no configuration of its own.
  """

  use GenServer

  require Logger

  alias FixAlchemy.Server
  alias FixAlchemy.Server.Session
  alias FixAlchemy.Transport

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    server_id = Keyword.fetch!(opts, :server_id)
    GenServer.start_link(__MODULE__, opts, name: Server.via(server_id, :acceptor))
  end

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)

    transport = Transport.from_opts(opts)
    port = Keyword.fetch!(opts, :port)

    case Transport.listen(transport, port, listen_opts(opts)) do
      {:ok, listen_socket} ->
        {:ok, listen_port} = Transport.listen_port(transport, listen_socket)

        Logger.info("FIX acceptor listening on port #{listen_port}")

        state = %{
          opts: opts,
          transport: transport,
          listen_socket: listen_socket,
          port: listen_port,
          server_id: Keyword.fetch!(opts, :server_id)
        }

        {:ok, accept_next(state)}

      {:error, reason} ->
        {:stop, {:listen_failed, reason}}
    end
  end

  @impl true
  def handle_call(:port, _from, state), do: {:reply, state.port, state}

  @impl true
  def handle_info({:accepted, socket}, state) do
    case start_session(socket, state) do
      {:ok, session} ->
        Transport.controlling_process(state.transport, socket, session)
        Session.take_socket(session)

      {:error, reason} ->
        Logger.error("Could not start a session for an accepted connection: #{inspect(reason)}")
        Transport.close(state.transport, socket)
    end

    {:noreply, accept_next(state)}
  end

  @impl true
  def handle_info({:connection_failed, reason}, state) do
    Logger.warning("Rejected an incoming connection: #{inspect(reason)}")
    {:noreply, accept_next(state)}
  end

  @impl true
  def handle_info(:listener_closed, state) do
    {:stop, :normal, state}
  end

  @impl true
  def handle_info({:EXIT, _pid, :normal}, state), do: {:noreply, state}

  @impl true
  def handle_info({:EXIT, _pid, reason}, state) do
    Logger.error("Accept task died, resuming: #{inspect(reason)}")
    {:noreply, accept_next(state)}
  end

  @impl true
  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    Transport.close(state.transport, state.listen_socket)
    :ok
  end

  defp start_session(socket, state) do
    opts = Keyword.merge(state.opts, transport: state.transport)

    DynamicSupervisor.start_child(
      Server.via(state.server_id, :sessions),
      {Session, {state.transport, socket, opts}}
    )
  end

  defp accept_next(state) do
    acceptor = self()
    transport = state.transport
    listen_socket = state.listen_socket

    spawn_link(fn ->
      try do
        case Transport.accept(transport, listen_socket, :infinity) do
          {:ok, socket} ->
            Transport.controlling_process(transport, socket, acceptor)
            send(acceptor, {:accepted, socket})

          {:error, reason} when reason in [:closed, :einval] ->
            send(acceptor, :listener_closed)

          {:error, reason} ->
            send(acceptor, {:connection_failed, reason})
        end
      rescue
        error -> send(acceptor, {:connection_failed, error})
      catch
        :exit, reason -> send(acceptor, {:connection_failed, {:exit, reason}})
      end
    end)

    state
  end

  defp listen_opts(opts) do
    tls_opts = Keyword.get(opts, :tls_opts, [])

    case Keyword.get(opts, :ip) do
      nil -> tls_opts
      ip -> Keyword.put(tls_opts, :ip, ip)
    end
  end
end
