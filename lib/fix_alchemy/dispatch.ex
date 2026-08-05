defmodule FixAlchemy.Dispatch do
  @moduledoc """
  Keyed pub/sub subscription state for one session.

  Subscribers (processes) register interest in a message type as one of:

    * **all** — every message of that type (`subscribe(d, pid, "8")`)
    * **exact** — messages where a tag equals a value
      (`subscribe(d, pid, "W", "EUR/USD")`)
    * **predicate** — messages where a tag satisfies a function
      (`subscribe(d, pid, "8", tag: 271, where: &(String.to_integer(&1) > 10_000))`)

  Pure state: every function returns a new struct, and delivery is the caller's
  job.

  ## Routing tag resolution

  For a keyed or predicate subscription the routing tag resolves, most specific
  first: the subscription's `:tag` option, then the connection's `routing_keys`
  override for that message type, then the shipped default for that type, then
  the fallback (Symbol, tag 55).
  """

  @fallback_tag 55

  @default_routing_keys %{
    "W" => 55,
    "X" => 55,
    "y" => 55,
    "8" => 55,
    "AE" => 55
  }

  defstruct routing_keys: %{}, subs: %{}

  @type tag :: pos_integer()
  @type predicate :: (binary() -> boolean())
  @type type_subs :: %{
          all: MapSet.t(pid()),
          exact: %{{tag(), binary()} => MapSet.t(pid())},
          preds: [{tag(), predicate(), pid()}]
        }
  @type t :: %__MODULE__{
          routing_keys: %{binary() => tag()},
          subs: %{binary() => type_subs()}
        }

  @doc "The protocol-level default routing tags, overridable per connection."
  @spec default_routing_keys() :: %{binary() => tag()}
  def default_routing_keys, do: @default_routing_keys

  @doc "Build dispatch state; `overrides` merge over the shipped defaults."
  @spec new(%{binary() => tag()}) :: t()
  def new(overrides \\ %{}) do
    %__MODULE__{routing_keys: Map.merge(@default_routing_keys, overrides)}
  end

  @doc """
  Subscribe `pid` to `type`.

    * `subscribe(d, pid, type)` — all messages of that type
    * `subscribe(d, pid, type, value)` — where the routing tag equals `value`
    * `subscribe(d, pid, type, :all, tag: t, where: fun)` — where `fun.(tag_value)`
  """
  @spec subscribe(t(), pid(), binary(), binary() | :all, keyword()) :: t()
  def subscribe(dispatch, pid, type, value \\ :all, opts \\ []) do
    cond do
      opts[:where] ->
        add_pred(dispatch, type, routing_tag(dispatch, type, opts), opts[:where], pid)

      value == :all ->
        update_type(dispatch, type, &%{&1 | all: MapSet.put(&1.all, pid)})

      true ->
        add_exact(dispatch, type, {routing_tag(dispatch, type, opts), value}, pid)
    end
  end

  @doc "Remove `pid` from every subscription (e.g. on its :DOWN)."
  @spec remove(t(), pid()) :: t()
  def remove(dispatch, pid) do
    subs =
      dispatch.subs
      |> Enum.map(fn {type, ts} ->
        {type,
         %{
           all: MapSet.delete(ts.all, pid),
           exact:
             ts.exact
             |> Enum.map(fn {k, pids} -> {k, MapSet.delete(pids, pid)} end)
             |> Enum.reject(fn {_k, pids} -> Enum.empty?(pids) end)
             |> Map.new(),
           preds: Enum.reject(ts.preds, fn {_t, _f, p} -> p == pid end)
         }}
      end)
      |> Enum.reject(fn {_type, ts} -> empty_type?(ts) end)
      |> Map.new()

    %{dispatch | subs: subs}
  end

  @doc "Whether any subscriber wants this message type."
  @spec subscribed?(t(), binary()) :: boolean()
  def subscribed?(dispatch, type), do: Map.has_key?(dispatch.subs, type)

  @doc "The distinct routing tags subscribed for a type (the tags to scan)."
  @spec tags_for(t(), binary()) :: [tag()]
  def tags_for(dispatch, type) do
    case Map.get(dispatch.subs, type) do
      nil ->
        []

      ts ->
        exact_tags = Enum.map(Map.keys(ts.exact), &elem(&1, 0))
        pred_tags = Enum.map(ts.preds, &elem(&1, 0))
        Enum.uniq(exact_tags ++ pred_tags)
    end
  end

  @doc """
  Pids to deliver a message of `type` to, given `values` (`%{tag => wire_value}`
  extracted for the subscribed tags).
  """
  @spec recipients(t(), binary(), %{tag() => binary()}) :: MapSet.t(pid())
  def recipients(dispatch, type, values) do
    case Map.get(dispatch.subs, type) do
      nil ->
        MapSet.new()

      ts ->
        ts.all
        |> union_exact(ts.exact, values)
        |> union_preds(ts.preds, values)
    end
  end

  defp union_exact(acc, exact, values) do
    Enum.reduce(exact, acc, fn {{tag, value}, pids}, acc ->
      if Map.get(values, tag) == value, do: MapSet.union(acc, pids), else: acc
    end)
  end

  defp union_preds(acc, preds, values) do
    Enum.reduce(preds, acc, fn {tag, fun, pid}, acc ->
      union_pred(acc, pid, fun, Map.get(values, tag))
    end)
  end

  defp union_pred(acc, _pid, _fun, nil), do: acc

  defp union_pred(acc, pid, fun, wire) do
    if fun.(wire), do: MapSet.put(acc, pid), else: acc
  end

  defp routing_tag(dispatch, type, opts) do
    Keyword.get(opts, :tag) || Map.get(dispatch.routing_keys, type, @fallback_tag)
  end

  defp add_exact(dispatch, type, key, pid) do
    update_type(dispatch, type, fn ts ->
      pids = ts.exact |> Map.get(key, MapSet.new()) |> MapSet.put(pid)
      %{ts | exact: Map.put(ts.exact, key, pids)}
    end)
  end

  defp add_pred(dispatch, type, tag, fun, pid) do
    update_type(dispatch, type, &%{&1 | preds: [{tag, fun, pid} | &1.preds]})
  end

  defp update_type(dispatch, type, fun) do
    ts = Map.get(dispatch.subs, type, %{all: MapSet.new(), exact: %{}, preds: []})
    %{dispatch | subs: Map.put(dispatch.subs, type, fun.(ts))}
  end

  defp empty_type?(ts) do
    Enum.empty?(ts.all) and map_size(ts.exact) == 0 and ts.preds == []
  end
end
