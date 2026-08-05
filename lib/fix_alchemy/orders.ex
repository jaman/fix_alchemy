defmodule FixAlchemy.Orders do
  @moduledoc """
  Normalization of working orders from parsed ExecutionReports.

  `FixAlchemy.Portfolio` keeps active orders as raw parsed messages keyed by
  order id; this module turns them into the backend-neutral order shape the
  platform renders and acts on. Unknown FIX codes pass through untouched.
  """

  @sides %{"1" => :buy, "2" => :sell}
  @types %{"1" => :market, "2" => :limit, "3" => :stop, "4" => :stop_limit}
  @tifs %{"0" => :day, "1" => :gtc, "3" => :ioc, "4" => :fok, "6" => :gtd}

  @statuses %{
    "0" => :new,
    "1" => :partially_filled,
    "2" => :filled,
    "3" => :done_for_day,
    "4" => :cancelled,
    "5" => :replaced,
    "6" => :pending_cancel,
    "7" => :stopped,
    "8" => :rejected,
    "9" => :suspended,
    "A" => :pending_new,
    "C" => :expired,
    "E" => :pending_replace
  }

  @type summary :: %{
          order_id: String.t(),
          cl_ord_id: String.t() | nil,
          symbol: String.t() | nil,
          side: atom() | String.t() | nil,
          type: atom() | String.t() | nil,
          quantity: integer(),
          filled: integer(),
          price: String.t() | nil,
          stop_price: String.t() | nil,
          tif: atom() | String.t() | nil,
          status: atom() | String.t() | nil,
          time: String.t() | nil,
          account: String.t() | nil
        }

  @spec summarize(map()) :: summary()
  def summarize(order) do
    %{
      order_id: Map.get(order, :order_id),
      cl_ord_id: Map.get(order, :cl_ord_id),
      symbol: Map.get(order, :symbol),
      side: decode(@sides, Map.get(order, :side)),
      type: decode(@types, Map.get(order, :ord_type)),
      quantity: int(Map.get(order, :order_qty)),
      filled: int(Map.get(order, :cum_qty)),
      price: Map.get(order, :price),
      stop_price: Map.get(order, :stop_px),
      tif: decode(@tifs, Map.get(order, :time_in_force)),
      status: decode(@statuses, Map.get(order, :ord_status)),
      time: Map.get(order, :transact_time),
      account: Map.get(order, :account)
    }
  end

  @spec summarize_all(%{String.t() => map()}) :: [summary()]
  def summarize_all(orders) do
    orders
    |> Map.values()
    |> Enum.map(&summarize/1)
    |> Enum.sort_by(& &1.time, :desc)
  end

  defp decode(_mapping, nil), do: nil
  defp decode(mapping, code), do: Map.get(mapping, code, code)

  defp int(value) when is_binary(value) do
    case Integer.parse(value) do
      {parsed, _rest} -> parsed
      :error -> 0
    end
  end

  defp int(_value), do: 0
end
