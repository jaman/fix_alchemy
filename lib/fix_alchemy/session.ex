defmodule FixAlchemy.Session do
  @moduledoc """
  Base for a per-session handshake subscriber.

  `use FixAlchemy.Session` gives a GenServer that subscribes to the session's
  client for the message types it cares about and dispatches each to
  `c:handle_fix/4`. The defaults implement a plain FIX session: it subscribes to
  logon (`A`) and marks the session ready the moment logon is accepted.

  A broker adapter overrides the callbacks with `@impl FixAlchemy.Session` to add
  its own login flow — credentials, account discovery, entitlements — while
  reusing everything else:

      defmodule MyBroker.Session do
        use FixAlchemy.Session

        @impl FixAlchemy.Session
        def message_types, do: ["A", "BF", "BA"]

        @impl FixAlchemy.Session
        def handle_fix("A", _raw, meta, state) do
          FixAlchemy.Client.send_custom_message(meta.client, {"BE", credentials(state)})
          state
        end

        def handle_fix(type, raw, meta, state), do: super(type, raw, meta, state)
      end
  """

  alias FixAlchemy.Client

  @doc "Message types this session subscribes to (default `[\"A\"]`)."
  @callback message_types() :: [binary()]

  @doc "Build the session's state from its start options."
  @callback init_session(opts :: keyword()) :: term()

  @doc "Handle a dispatched message, returning the new state."
  @callback handle_fix(type :: binary(), raw :: binary(), meta :: map(), state :: term()) ::
              term()

  @doc "Subscribe `pid` to `types` on the session's client for `{connection_id, session_name}`."
  @spec subscribe_types(binary(), FixAlchemy.SessionConfig.name(), pid(), [binary()]) :: :ok
  def subscribe_types(connection_id, session_name, pid, types) do
    case Registry.lookup(FixAlchemy.Registry, {connection_id, session_name}) do
      [{client, _}] ->
        Enum.each(types, &Client.subscribe(client, pid, &1))

      [] ->
        require Logger

        Logger.warning(
          "No client for #{connection_id}/#{session_name}; #{inspect(types)} not subscribed"
        )

        :ok
    end
  end

  defmacro __using__(_opts) do
    quote do
      use GenServer
      @behaviour FixAlchemy.Session

      @spec start_link(keyword()) :: GenServer.on_start()
      def start_link(opts) do
        connection_id = Keyword.fetch!(opts, :connection_id)
        session_name = Keyword.get(opts, :session_name, :trading)
        name = {:via, Registry, {FixAlchemy.Registry, {connection_id, session_name, :handshake}}}
        GenServer.start_link(__MODULE__, opts, name: name)
      end

      @impl GenServer
      def init(opts) do
        connection_id = Keyword.fetch!(opts, :connection_id)
        session_name = Keyword.get(opts, :session_name, :trading)
        FixAlchemy.Session.subscribe_types(connection_id, session_name, self(), message_types())
        {:ok, init_session(opts)}
      end

      @impl GenServer
      def handle_info({:fix, type, raw, meta}, state) do
        {:noreply, handle_fix(type, raw, meta, state)}
      end

      def handle_info(_info, state), do: {:noreply, state}

      @impl FixAlchemy.Session
      def message_types, do: ["A"]

      @impl FixAlchemy.Session
      def init_session(opts) do
        %{
          connection_id: Keyword.fetch!(opts, :connection_id),
          session_name: Keyword.get(opts, :session_name, :trading)
        }
      end

      @impl FixAlchemy.Session
      def handle_fix("A", _raw, meta, state) do
        FixAlchemy.Client.ready(meta.client)
        state
      end

      def handle_fix(_type, _raw, _meta, state), do: state

      defoverridable FixAlchemy.Session
    end
  end
end
