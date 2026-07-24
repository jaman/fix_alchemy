defmodule FixAlchemy.Session do
  @moduledoc """
  The session reaction contract.

  The engine handles the universal FIX session protocol itself — heartbeats,
  TestRequest, logout, reject, resend/sequence-reset. Everything else (the
  post-logon handshake, market-data and trading messages) is decided by a
  **reaction**: a plain function

      (trigger, raw_message, context) :: [command]

  `trigger` is `:logon` (the counterparty accepted our logon) or the inbound
  message's MsgType string. The reaction returns a list of `command` data that
  the engine interprets; it never touches engine internals. A broker adapter
  supplies its reaction as a function value via the `:react` option — no
  behaviour to implement, no module to inject, just a function.

  ## Commands

    * `{:send, msg_type, fields}` — send a FIX message with these body fields
    * `:logged_in` — the session is now usable (updates status, flushes any
      queued market-data subscriptions)
    * `{:account, account}` — record the account id discovered from the wire

  ## Default

  `standard/3` is the default reaction: a plain FIX session that sends nothing
  extra and is usable the moment logon is accepted.
  """

  @type trigger :: :logon | binary()

  @type command ::
          {:send, msg_type :: binary(), fields :: keyword()}
          | :logged_in
          | {:account, binary()}

  @doc """
  Default reaction — a plain FIX session with no broker-specific handshake.
  """
  @spec standard(trigger(), binary(), map()) :: [command()]
  def standard(:logon, _raw, _ctx), do: [:logged_in]
  def standard(_trigger, _raw, _ctx), do: []
end
