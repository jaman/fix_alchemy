defmodule FixAlchemy.PubSub.Group do
  @moduledoc """
  `FixAlchemy.PubSub` implementation over `Group` process groups.

  The server is the name of a running `Group` instance. Subscribing joins the
  calling process to the group keyed by the topic; publishing dispatches to every
  member of that group, on any connected node. A process subscribed twice to one
  topic receives each message once.

      config :fix_alchemy,
        pubsub: FixAlchemy.PubSub.Group,
        pubsub_server: :my_app_events

  Publishing and subscribing are no-ops when no server is given or when `group`
  is not a dependency of the host application, so the engine carries no
  requirement on it.
  """

  @behaviour FixAlchemy.PubSub

  @compile {:no_warn_undefined, Group}

  @impl FixAlchemy.PubSub
  def broadcast(server, topic, message) do
    if available?(server), do: Group.dispatch(server, topic, message)
    :ok
  end

  @impl FixAlchemy.PubSub
  def subscribe(server, topic) do
    if available?(server), do: Group.join(server, topic)
    :ok
  end

  @impl FixAlchemy.PubSub
  def unsubscribe(server, topic) do
    if available?(server), do: Group.leave(server, topic)
    :ok
  end

  defp available?(server) when is_atom(server) and not is_nil(server),
    do: Code.ensure_loaded?(Group)

  defp available?(_server), do: false
end
