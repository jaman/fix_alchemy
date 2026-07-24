defmodule FixAlchemy.Capabilities do
  @moduledoc """
  Trading capabilities derived from a venue's FIX specification.

  A venue's tailored spec advertises what it supports: the message types it
  defines (order entry, cancels, amendments) and the enumerated values it
  accepts for OrdType (40) and TimeInForce (59). Deriving capabilities from
  the spec means the platform offers only what the venue claims to accept —
  with the caveat that a spec can advertise more than the venue honours.
  """

  @ord_type_tag "40"
  @tif_tag "59"

  @order_types %{
    "1" => :market,
    "2" => :limit,
    "3" => :stop,
    "4" => :stop_limit
  }

  @tifs %{
    "0" => :day,
    "1" => :gtc,
    "3" => :ioc,
    "4" => :fok,
    "6" => :gtd
  }

  @type t :: %{
          order_types: [atom()],
          tifs: [atom()],
          order_entry: boolean(),
          order_cancel: boolean(),
          order_amend: boolean(),
          brackets: boolean(),
          protections: [atom()],
          contingencies: [atom()]
        }

  @spec from_spec(module(), module()) :: t()
  def from_spec(fields_module, messages_module) do
    order_entry = messages_module.defined?("D")
    order_list = messages_module.defined?("E")

    %{
      order_types:
        if(order_entry, do: supported(fields_module, @ord_type_tag, @order_types), else: []),
      tifs: if(order_entry, do: supported(fields_module, @tif_tag, @tifs), else: []),
      order_entry: order_entry,
      order_cancel: messages_module.defined?("F"),
      order_amend: messages_module.defined?("G"),
      brackets: order_entry and order_list,
      protections: if(order_entry and order_list, do: [:stop_loss, :take_profit], else: []),
      contingencies: if(order_list, do: [:oco, :oto, :els], else: [])
    }
  end

  @spec order_type_code(atom()) :: String.t() | nil
  def order_type_code(order_type) do
    Enum.find_value(@order_types, fn {code, name} -> if name == order_type, do: code end)
  end

  @spec tif_code(atom()) :: String.t() | nil
  def tif_code(tif) do
    Enum.find_value(@tifs, fn {code, name} -> if name == tif, do: code end)
  end

  defp supported(fields_module, tag, known) do
    codes = fields_module.field_values(tag) |> Enum.map(& &1.enum) |> MapSet.new()

    for {code, name} <- known, MapSet.member?(codes, code), do: name
  end
end
