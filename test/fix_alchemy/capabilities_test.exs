defmodule FixAlchemy.CapabilitiesTest do
  use ExUnit.Case

  alias FixAlchemy.Capabilities
  alias FixAlchemy.Generator

  @spec_file Path.join([__DIR__, "..", "..", "examples", "specs", "FIX44.xml"])

  setup do
    {:ok, [fields_module, _groups, messages_module | _rest]} = Generator.generate(@spec_file)
    {:ok, fields: fields_module, messages: messages_module}
  end

  test "derives order types from the spec's OrdType values", ctx do
    capabilities = Capabilities.from_spec(ctx.fields, ctx.messages)

    assert :market in capabilities.order_types
    assert :limit in capabilities.order_types
    assert :stop in capabilities.order_types
    assert :stop_limit in capabilities.order_types
  end

  test "derives time-in-force options from the spec's TimeInForce values", ctx do
    capabilities = Capabilities.from_spec(ctx.fields, ctx.messages)

    assert :gtc in capabilities.tifs
    assert :day in capabilities.tifs
    assert :ioc in capabilities.tifs
    assert :fok in capabilities.tifs
  end

  test "reports order entry support from message availability", ctx do
    capabilities = Capabilities.from_spec(ctx.fields, ctx.messages)

    assert capabilities.order_entry
    assert capabilities.order_cancel
  end

  test "reports bracket support when NewOrderList is defined", ctx do
    capabilities = Capabilities.from_spec(ctx.fields, ctx.messages)

    assert capabilities.brackets
    assert :oco in capabilities.contingencies
    assert :els in capabilities.contingencies
  end

  test "advertises stop-loss and take-profit protections when brackets are supported", ctx do
    capabilities = Capabilities.from_spec(ctx.fields, ctx.messages)

    assert :stop_loss in capabilities.protections
    assert :take_profit in capabilities.protections
    refute :trailing_stop in capabilities.protections
  end

  test "a spec without order messages yields no trading capability" do
    defmodule EmptyFields do
      def field_values(_tag), do: []
    end

    defmodule EmptyMessages do
      def defined?(_msg_type), do: false
    end

    capabilities = Capabilities.from_spec(EmptyFields, EmptyMessages)

    assert capabilities.order_types == []
    assert capabilities.tifs == []
    refute capabilities.order_entry
  end
end
