defmodule FixAlchemy.PubSub.Phoenix do
  @moduledoc """
  Default `FixAlchemy.PubSub` implementation, forwarding to `Phoenix.PubSub`.

  Publishing is a no-op when no server is given or when `phoenix_pubsub` is not
  a dependency of the host application, so the engine carries no requirement on
  it.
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
end
