defmodule FixAlchemy.Session.Fxcm do
  @moduledoc """
  FXCM's session reaction — its login handshake, account discovery, and
  routing of market-data/trading messages to the per-session handlers.

  This is the reference broker adapter and is slated to move to a standalone
  `fxcm_alchemy` package; it lives here temporarily so the reaction seam can be
  proven against the existing tests. Nothing in the generic engine references
  it — it is wired in purely as the `:react` function value.

  The FXCM flow: on logon, send UserRequest (BE); on UserResponse (BF), send
  CollateralInquiry (BB) unless the account is already known; on
  CollateralInquiry ack (BG), the session is usable; on CollateralReport (BA),
  learn the account and request positions/orders.
  """

  alias FixAlchemy.MarketData
  alias FixAlchemy.Parser
  alias FixAlchemy.Portfolio

  @market_data ["X", "W", "y", "Y"]
  @portfolio ["8", "9", "AP", "AO", "j"]

  @doc """
  React to a session trigger, returning `FixAlchemy.Session` commands.
  """
  @spec react(FixAlchemy.Session.trigger(), binary(), map()) :: [FixAlchemy.Session.command()]
  def react(:logon, _raw, %{user_on_login: false} = ctx) do
    [{:send, "BE", user_request(ctx)}]
  end

  def react(:logon, _raw, %{user_on_login: true} = ctx) do
    complete_login(ctx)
  end

  def react("BF", _raw, ctx), do: complete_login(ctx)

  def react("BG", raw, ctx) do
    dispatch(ctx, Portfolio, "BG", raw)
    on_ready(ctx)
  end

  def react("BA", raw, ctx) do
    dispatch(ctx, Portfolio, "BA", raw)

    case List.keyfind(Parser.split_fields(raw), "1", 0) do
      {"1", account} -> [{:account, account} | trading_state(account, ctx)]
      nil -> []
    end
  end

  def react(type, raw, ctx) when type in @market_data do
    dispatch(ctx, MarketData, type, raw)
    []
  end

  def react(type, raw, ctx) when type in @portfolio do
    dispatch(ctx, Portfolio, type, raw)
    []
  end

  def react(_trigger, _raw, _ctx), do: []

  defp complete_login(ctx) do
    cond do
      MapSet.member?(ctx.rejected_message_types, "BB") -> on_ready(ctx)
      present?(ctx.account) -> on_ready(ctx)
      true -> [{:send, "BB", [{263, "1"}, {909, "3"}]}]
    end
  end

  defp on_ready(ctx) do
    [:logged_in | instrument_catalogue(ctx) ++ trading_state(ctx.account, ctx)]
  end

  defp instrument_catalogue(ctx) do
    if serves_market_data?(ctx) do
      [{:send, "x", [{320, "instruments_#{System.system_time(:millisecond)}"}, {559, "4"}]}]
    else
      []
    end
  end

  defp serves_market_data?(%{session_type: :md}), do: true

  defp serves_market_data?(ctx) do
    Registry.lookup(FixAlchemy.Registry, {ctx.connection_id, :md}) == []
  end

  defp trading_state(account, %{session_type: :trading} = _ctx) do
    if present?(account) do
      [{:send, "AN", positions_request(account)}, {:send, "AF", orders_request()}]
    else
      []
    end
  end

  defp trading_state(_account, _ctx), do: []

  defp positions_request(account) do
    [
      {710, "pos_#{System.system_time(:millisecond)}"},
      {724, "0"},
      {263, "1"},
      {1, account},
      {60, timestamp()},
      {581, "1"},
      {715, DateTime.utc_now() |> DateTime.to_date() |> Date.to_iso8601(:basic)}
    ]
  end

  defp orders_request do
    [{584, "orders_#{System.system_time(:millisecond)}"}, {585, "7"}]
  end

  defp user_request(ctx) do
    [{553, ctx.username}, {554, ctx.password}, {923, "1"}, {924, "1"}]
  end

  defp dispatch(ctx, handler, type, raw) do
    handler.dispatch(ctx.connection_id, ctx.session_type, type, raw)
  end

  defp present?(value), do: is_binary(value) and value != ""

  defp timestamp do
    <<ret::binary-size(21), _::binary>> =
      DateTime.utc_now() |> Calendar.strftime("%Y%m%d-%H:%M:%S.%f")

    ret
  end
end
