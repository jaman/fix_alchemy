defmodule FixAlchemy.Feed do
  @moduledoc """
  Publishes one price to many sessions, applying each venue transform once.

  A subscription is a symbol and an ordered path of permission stages. Paths
  sharing a prefix share the computation of that prefix: the stages form a tree,
  a published price walks it from the root, each stage is applied once however
  many sessions lie beneath it, and every node hands its value to the sessions
  subscribed at exactly that node.

      path = [{:stream, "SUPERFINE"}, {:spread, :tier_a}, {:markup, 1.2}]

      FixAlchemy.Feed.subscribe("AUD/USD", path, md_req_id)
      FixAlchemy.Feed.publish("AUD/USD", {:stream, "SUPERFINE"}, price_id, price, MyVenue.Prices)

  A subscriber receives, for each node it is subscribed to:

      {:feed, %{symbol: symbol, price_id: price_id, price: price, ref: ref}}

  `price` is the value as it reached that node. `price_id` identifies the source
  price and is the same for every session the publish reaches, whatever
  transforms were applied. `ref` is the term given at subscribe time. The path
  is not delivered.

  ## Stages

  A stage is any comparable term. Two subscriptions share a node only when their
  stages compare equal, so a stage names a transform rather than being one:
  `{:markup, 1.2}` and not `fn price -> price * 1.2 end`, which produces an
  unequal term each time it is written and would split a node that should be
  shared.

  The venue turns a stage into a computation through
  `c:FixAlchemy.Feed.Pipeline.apply_stage/2`.

  Stages must be ordered consistently across subscriptions. `[a, b]` and
  `[b, a]` are different paths sharing no work beyond the root, which is
  correct — their values differ — but a venue that lets clients order stages
  freely fragments its own tree.

  ## Lifetime

  Subscribers are monitored; every subscription a process holds is dropped when
  it exits.
  """

  use GenServer

  @tree :fix_alchemy_feed_tree
  @nodes :fix_alchemy_feed_nodes
  @parallel_threshold 64

  @type symbol :: binary()
  @type stage :: term()
  @type path :: [stage(), ...]

  @spec start_link(term()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Subscribe the calling process to `symbol` at `path`, carrying `ref`.

  Subscribing the same process to the same symbol and path again replaces its
  reference rather than adding a second subscription.
  """
  @spec subscribe(symbol(), path(), term()) :: :ok
  def subscribe(symbol, [_first | _rest] = path, ref \\ nil) do
    GenServer.call(__MODULE__, {:subscribe, symbol, path, ref, self()})
  end

  @doc "Remove the calling process's subscription to `symbol` at `path`."
  @spec unsubscribe(symbol(), path()) :: :ok
  def unsubscribe(symbol, path) do
    GenServer.call(__MODULE__, {:unsubscribe, symbol, path, self()})
  end

  @doc "Remove every subscription the calling process holds."
  @spec unsubscribe_all() :: :ok
  def unsubscribe_all do
    GenServer.call(__MODULE__, {:unsubscribe_all, self()})
  end

  @doc """
  Walk the tree under `root`, delivering to every subscribed node.

  `pipeline` is a module implementing `FixAlchemy.Feed.Pipeline`. Returns the
  number of stages applied, which is one per live edge below the root and does
  not grow with the number of subscribers.
  """
  @spec publish(symbol(), stage(), term(), term(), module()) :: non_neg_integer()
  def publish(symbol, root, price_id, price, pipeline) do
    case :ets.lookup(@tree, {symbol, root}) do
      [{_key, tree}] ->
        {applied, deliveries, total} = collect(tree, price, pipeline, 0, [], 0)
        dispatch(deliveries, total, symbol, price_id)
        applied

      [] ->
        0
    end
  end

  @doc "The sessions subscribed at exactly this node, as `%{pid => ref}`."
  @spec subscribers(symbol(), path()) :: %{pid() => term()}
  def subscribers(symbol, path) do
    case node_at(symbol, path) do
      nil -> %{}
      node -> Map.new(holders(node.id))
    end
  end

  @doc "The stages reachable directly below this node."
  @spec children(symbol(), path()) :: [stage()]
  def children(symbol, path) do
    case node_at(symbol, path) do
      nil -> []
      node -> Map.keys(node.children)
    end
  end

  @impl true
  def init(_opts) do
    :ets.new(@tree, [:named_table, :public, :set, read_concurrency: true])
    :ets.new(@nodes, [:named_table, :public, :set, read_concurrency: true, keypos: 1])

    {:ok, %{next_id: 1, paths: %{}, monitors: %{}}}
  end

  @impl true
  def handle_call({:subscribe, symbol, [root | stages], ref, pid}, _from, state) do
    key = {symbol, root}
    {tree, next_id} = ensure_path(current_tree(key), stages, state.next_id)

    :ets.insert(@tree, {key, tree})

    node = find(tree, stages)
    subscribers = List.keystore(holders(node.id), pid, 0, {pid, ref})
    :ets.insert(@nodes, {node.id, length(subscribers), subscribers})

    state = %{state | next_id: next_id}
    {:reply, :ok, track(state, pid, {symbol, [root | stages]})}
  end

  @impl true
  def handle_call({:unsubscribe, symbol, path, pid}, _from, state) do
    drop(symbol, path, pid)
    {:reply, :ok, forget(state, pid, {symbol, path})}
  end

  @impl true
  def handle_call({:unsubscribe_all, pid}, _from, state) do
    {:reply, :ok, drop_everything(state, pid)}
  end

  @impl true
  def handle_info({:DOWN, _reference, :process, pid, _reason}, state) do
    {:noreply, drop_everything(state, pid)}
  end

  @impl true
  def handle_info(_message, state), do: {:noreply, state}

  defp collect(node, price, pipeline, applied, acc, total) do
    {acc, total} =
      case :ets.lookup(@nodes, node.id) do
        [{_id, count, subscribers}] -> {[{subscribers, price} | acc], total + count}
        [] -> {acc, total}
      end

    Enum.reduce(node.children, {applied, acc, total}, fn {stage, child}, {applied, acc, total} ->
      collect(child, pipeline.apply_stage(stage, price), pipeline, applied + 1, acc, total)
    end)
  end

  defp dispatch(deliveries, total, symbol, price_id) when total < @parallel_threshold do
    Enum.each(deliveries, fn {subscribers, price} ->
      send_each(subscribers, symbol, price_id, price)
    end)
  end

  defp dispatch(deliveries, _total, symbol, price_id) do
    parent = self()

    deliveries
    |> Enum.map(fn {subscribers, price} ->
      reference = make_ref()

      spawn(fn ->
        send_each(subscribers, symbol, price_id, price)
        send(parent, reference)
      end)

      reference
    end)
    |> Enum.each(fn reference ->
      receive do
        ^reference -> :ok
      end
    end)
  end

  defp send_each(subscribers, symbol, price_id, price) do
    Enum.each(subscribers, fn {pid, ref} ->
      send(pid, {:feed, %{symbol: symbol, price_id: price_id, price: price, ref: ref}})
    end)
  end

  defp holders(id) do
    case :ets.lookup(@nodes, id) do
      [{_id, _count, subscribers}] -> subscribers
      [] -> []
    end
  end

  defp current_tree(key) do
    case :ets.lookup(@tree, key) do
      [{_key, tree}] -> tree
      [] -> nil
    end
  end

  defp node_at(symbol, [root | stages]) do
    case current_tree({symbol, root}) do
      nil -> nil
      tree -> find(tree, stages)
    end
  end

  defp find(node, []), do: node
  defp find(nil, _stages), do: nil
  defp find(node, [stage | rest]), do: find(Map.get(node.children, stage), rest)

  defp ensure_path(nil, stages, next_id) do
    ensure_path(%{id: next_id, children: %{}}, stages, next_id + 1)
  end

  defp ensure_path(node, [], next_id), do: {node, next_id}

  defp ensure_path(node, [stage | rest], next_id) do
    {child, next_id} = ensure_path(Map.get(node.children, stage), rest, next_id)
    {%{node | children: Map.put(node.children, stage, child)}, next_id}
  end

  defp drop(symbol, [root | stages], pid) do
    key = {symbol, root}

    with tree when not is_nil(tree) <- current_tree(key),
         node when not is_nil(node) <- find(tree, stages) do
      remaining = List.keydelete(holders(node.id), pid, 0)

      if remaining == [] do
        :ets.delete(@nodes, node.id)
      else
        :ets.insert(@nodes, {node.id, length(remaining), remaining})
      end

      case prune(tree, stages) do
        nil -> :ets.delete(@tree, key)
        kept -> :ets.insert(@tree, {key, kept})
      end
    else
      _missing -> :ok
    end
  end

  defp prune(node, []) do
    if bare?(node), do: nil, else: node
  end

  defp prune(node, [stage | rest]) do
    case Map.get(node.children, stage) do
      nil ->
        node

      child ->
        children =
          case prune(child, rest) do
            nil -> Map.delete(node.children, stage)
            kept -> Map.put(node.children, stage, kept)
          end

        pruned = %{node | children: children}
        if bare?(pruned), do: nil, else: pruned
    end
  end

  defp bare?(node) do
    map_size(node.children) == 0 and :ets.lookup(@nodes, node.id) == []
  end

  defp track(state, pid, subscription) do
    held = Map.get(state.paths, pid, MapSet.new())

    %{
      state
      | paths: Map.put(state.paths, pid, MapSet.put(held, subscription)),
        monitors: monitor_once(state.monitors, pid)
    }
  end

  defp forget(state, pid, subscription) do
    held = state.paths |> Map.get(pid, MapSet.new()) |> MapSet.delete(subscription)

    if MapSet.size(held) == 0 do
      release(state, pid)
    else
      %{state | paths: Map.put(state.paths, pid, held)}
    end
  end

  defp drop_everything(state, pid) do
    state.paths
    |> Map.get(pid, MapSet.new())
    |> Enum.each(fn {symbol, path} -> drop(symbol, path, pid) end)

    release(state, pid)
  end

  defp release(state, pid) do
    case Map.get(state.monitors, pid) do
      nil -> :ok
      reference -> Process.demonitor(reference, [:flush])
    end

    %{state | paths: Map.delete(state.paths, pid), monitors: Map.delete(state.monitors, pid)}
  end

  defp monitor_once(monitors, pid) do
    if Map.has_key?(monitors, pid) do
      monitors
    else
      Map.put(monitors, pid, Process.monitor(pid))
    end
  end
end
