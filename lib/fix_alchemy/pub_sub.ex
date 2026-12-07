defmodule FixAlchemy.PubSub do
  @moduledoc """
  Contract for publishing engine events to interested processes, and for
  subscribing to them.

  Session status changes, and the position, order and account updates the
  subscriber bases produce, are published through the module configured here;
  backends built on the engine subscribe to those topics through the same module.
  The default is `FixAlchemy.PubSub.Phoenix`, which forwards to `Phoenix.PubSub`
  when it is available; with no server configured, publishing and subscribing are
  no-ops and the engine runs unchanged.

      config :fix_alchemy,
        pubsub: FixAlchemy.PubSub.Phoenix,
        pubsub_server: MyApp.PubSub

  A host that publishes some other way supplies its own module:

      defmodule MyApp.FixEvents do
        @behaviour FixAlchemy.PubSub

        @impl FixAlchemy.PubSub
        def broadcast(_server, topic, message), do: MyApp.Events.publish(topic, message)

        @impl FixAlchemy.PubSub
        def subscribe(_server, topic), do: MyApp.Events.subscribe(topic)

        @impl FixAlchemy.PubSub
        def unsubscribe(_server, topic), do: MyApp.Events.unsubscribe(topic)
      end

  `subscribe/2` and `unsubscribe/2` are optional: a module that only publishes
  leaves them out, and subscribing through it is a no-op.
  """

  @doc """
  Publish `message` on `topic`.

  `server` is the per-session `:pubsub_module` option, or the value of
  `config :fix_alchemy, :pubsub_server` for engine-wide events. Implementations
  must return `:ok` and must tolerate a `nil` server.
  """
  @callback broadcast(server :: term(), topic :: String.t(), message :: term()) :: :ok

  @doc """
  Subscribe the calling process to `topic`; messages published on it arrive in
  its mailbox as they were published. Implementations must return `:ok` and must
  tolerate a `nil` server.
  """
  @callback subscribe(server :: term(), topic :: String.t()) :: :ok

  @doc "Remove the calling process's subscription to `topic`. Returns `:ok`."
  @callback unsubscribe(server :: term(), topic :: String.t()) :: :ok

  @optional_callbacks subscribe: 2, unsubscribe: 2

  @doc "Publish `message` on `topic` through the configured implementation."
  @spec broadcast(term(), String.t(), term()) :: :ok
  def broadcast(nil, _topic, _message), do: :ok
  def broadcast(server, topic, message), do: impl().broadcast(server, topic, message)

  @doc "Subscribe the calling process to `topic` through the configured implementation."
  @spec subscribe(term(), String.t()) :: :ok
  def subscribe(nil, _topic), do: :ok
  def subscribe(server, topic), do: call_optional(:subscribe, [server, topic])

  @doc "Unsubscribe the calling process from `topic` through the configured implementation."
  @spec unsubscribe(term(), String.t()) :: :ok
  def unsubscribe(nil, _topic), do: :ok
  def unsubscribe(server, topic), do: call_optional(:unsubscribe, [server, topic])

  @doc "The configured implementation (default `FixAlchemy.PubSub.Phoenix`)."
  @spec impl() :: module()
  def impl, do: Application.get_env(:fix_alchemy, :pubsub, FixAlchemy.PubSub.Phoenix)

  @doc "The engine-wide server name, from `config :fix_alchemy, :pubsub_server`."
  @spec server() :: term()
  def server do
    Application.get_env(:fix_alchemy, :pubsub_server) ||
      Application.get_env(:fix_alchemy, :pubsub_module)
  end

  defp call_optional(callback, args) do
    module = impl()

    if Code.ensure_loaded?(module) and function_exported?(module, callback, length(args)) do
      apply(module, callback, args)
    else
      :ok
    end
  end
end
