defmodule FixAlchemy.PubSub.Phoenix do
  @moduledoc """
  Default `FixAlchemy.PubSub` implementation, forwarding to `Phoenix.PubSub`.

  Publishing and subscribing are no-ops when no server is given, when
  `phoenix_pubsub` is not a dependency of the host application, or when the named
  server is not running, so the engine carries no requirement on it.
  """

  @behaviour FixAlchemy.PubSub

  @compile {:no_warn_undefined, Phoenix.PubSub}

  @impl FixAlchemy.PubSub
  def broadcast(nil, _topic, _message), do: :ok

  def broadcast(server, topic, message) do
    if Code.ensure_loaded?(Phoenix.PubSub) do
      Phoenix.PubSub.broadcast(server, topic, message)
    end

    :ok
  end

  @impl FixAlchemy.PubSub
  def subscribe(server, topic) do
    if running?(server), do: Phoenix.PubSub.subscribe(server, topic)
    :ok
  end

  @impl FixAlchemy.PubSub
  def unsubscribe(server, topic) do
    if running?(server), do: Phoenix.PubSub.unsubscribe(server, topic)
    :ok
  end

  defp running?(server) when is_atom(server) and not is_nil(server),
    do: Code.ensure_loaded?(Phoenix.PubSub) and is_pid(Process.whereis(server))

  defp running?(_server), do: false
end
