defmodule FixAlchemy.PubSub do
  @moduledoc """
  Contract for publishing engine events to interested processes.

  Session status changes, and the position, order and account updates the
  subscriber bases produce, are published through the module configured here.
  The default is `FixAlchemy.PubSub.Phoenix`, which forwards to `Phoenix.PubSub`
  when it is available; with no server configured, publishing is a no-op and the
  engine runs unchanged.

      config :fix_alchemy,
        pubsub: FixAlchemy.PubSub.Phoenix,
        pubsub_server: MyApp.PubSub

  A host that publishes some other way supplies its own module:

      defmodule MyApp.FixEvents do
        @behaviour FixAlchemy.PubSub

        @impl FixAlchemy.PubSub
        def broadcast(_server, topic, message) do
          MyApp.Telemetry.emit(topic, message)
          :ok
        end
      end
  """

  @doc """
  Publish `message` on `topic`.

  `server` is the per-session `:pubsub_module` option, or the value of
  `config :fix_alchemy, :pubsub_server` for engine-wide events. Implementations
  must return `:ok` and must tolerate a `nil` server.
  """
  @callback broadcast(server :: term(), topic :: String.t(), message :: term()) :: :ok

  @doc "Publish `message` on `topic` through the configured implementation."
  @spec broadcast(term(), String.t(), term()) :: :ok
  def broadcast(nil, _topic, _message), do: :ok
  def broadcast(server, topic, message), do: impl().broadcast(server, topic, message)

  @doc "The configured implementation (default `FixAlchemy.PubSub.Phoenix`)."
  @spec impl() :: module()
  def impl, do: Application.get_env(:fix_alchemy, :pubsub, FixAlchemy.PubSub.Phoenix)

  @doc "The engine-wide server name, from `config :fix_alchemy, :pubsub_server`."
  @spec server() :: term()
  def server do
    Application.get_env(:fix_alchemy, :pubsub_server) ||
      Application.get_env(:fix_alchemy, :pubsub_module)
  end
end
