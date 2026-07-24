# FixAlchemy

A FIX protocol engine for Elixir. Frame, route, and (only when you ask) decode
FIX messages, with the session layer — logon, heartbeats, liveness,
reconnects, and optional sequence recovery — handled for you.

It's built for the BEAM's strengths: each session is a supervised process, so
one connection crashing never touches another, and N sessions genuinely run on
N cores. Messages are parsed the cheap way by default — you route on message
type and decode only the ones you handle — which keeps the hot path fast on a
busy feed.

## Features

- **Minimal-parse by default.** Framing and message-type routing cost a
  fraction of a full field decode. You opt into full decoding per message.
- **Spec-driven.** Point it at a FIX spec XML file (`FIX44.xml`,
  `FIXFXCM10.xml`, …) and it generates the field/message/group parsers for that
  dialect. Any begin string is supported, including `FIXT.1.1` for FIX 5.x.
- **Complete session layer.** Logon, heartbeats, TestRequest liveness probes,
  dead-connection detection, and reconnect with backoff — no configuration
  required.
- **Opt-in correctness knobs** that stay off the hot path when disabled:
  checksum validation, and full sequence recovery (gap detection,
  ResendRequest, SequenceReset, message replay).
- **TLS** for venues that require it.
- **One process per session**, supervised, with market-data and portfolio
  state handled off the socket process so a bad message can't stall the feed.

## Installation

Add it as a dependency (from git until published to Hex):

```elixir
def deps do
  [
    {:fix_alchemy, github: "your-org/fix_alchemy"}
  ]
end
```

FixAlchemy needs a FIX specification XML file. Point to it globally:

```elixir
# config/config.exs
config :fix_alchemy, spec_file: "priv/specs/FIXFXCM10.xml"
```

or pass `spec_file:` per connection.

## Quick start

```elixir
{:ok, conn} =
  FixAlchemy.connect(
    host: "fixdemo.example.com",
    port: 9043,
    username: "demo",
    sender_comp_id: "CLIENT1",
    target_comp_id: "SERVER",
    spec_file: "priv/specs/FIXFXCM10.xml"
  )

# Market data
FixAlchemy.subscribe_market_data(conn, ["EUR/USD", "GBP/USD"])
FixAlchemy.get_instrument(conn, "EUR/USD")
#=> %{bid: "1.0828", ask: "1.0829", ...}

# Orders
FixAlchemy.order(conn, "EUR/USD", 1000, :buy)
FixAlchemy.limit_order(conn, "GBP/USD", 5000, :sell, "1.2650")
FixAlchemy.stop_order(conn, "USD/JPY", 2000, :buy, "158.40")
FixAlchemy.cancel_order(conn, order_id)

# Account & positions
FixAlchemy.get_account_summary(conn)
FixAlchemy.get_positions(conn)
FixAlchemy.get_orders(conn)

FixAlchemy.disconnect(conn)
```

Anything the built-in helpers don't cover, send yourself:

```elixir
FixAlchemy.send_message(conn, {"D", [{55, "EUR/USD"}, {54, "1"}, {38, "1000"}]})
```

## Connection options

| Option | Default | Description |
|---|---|---|
| `:host` / `:port` | — | Server address (required) |
| `:username` / `:sender_comp_id` | — | Session identity (required) |
| `:target_comp_id` | `"FXCM"` | Counterparty CompID |
| `:target_sub_id` | — | TargetSubID, when the venue needs one |
| `:password` | — | Sent in logon when `:user_on_login` is set |
| `:spec_file` | app config | Path to the FIX spec XML |
| `:heartbeat_interval` | `30` | Seconds |
| `:reset_seq_number` | `"Y"` | Reset sequence numbers on each logon |
| `:tls` | `false` | Connect over TLS (verifies against the OS trust store) |
| `:validate_checksum` | `false` | Drop inbound messages that fail their checksum |
| `:sequence_recovery` | `false` | Full inbound/outbound sequence recovery (see below) |

## Sequence recovery

Most FX/CFD venues reset sequence numbers on every logon, so the default
(`reset_seq_number: "Y"`) is all you need. For counterparties that expect
gap-fill recovery instead, turn it on:

```elixir
FixAlchemy.connect(
  # ...
  reset_seq_number: "N",
  sequence_recovery: true
)
```

With recovery enabled, FixAlchemy tracks inbound `MsgSeqNum`, requests resends
on a gap (queuing later messages until the gap fills so your handlers never see
them out of order), answers inbound `ResendRequest`s by replaying stored
messages with `PossDupFlag` (gap-filling admin messages), and honours
`SequenceReset`. Sent messages are kept in a `FixAlchemy.MessageStore`
(in-memory by default; implement the behaviour for durable storage).

## Architecture

Each connection is a small supervision tree:

```
SessionSupervisor
├── Client        # the TCP socket: framing, logon, liveness, reconnect, sending
├── MarketData    # instrument/quote state, off the socket process
└── Portfolio     # positions, orders, account state, off the socket process
```

The `Client` frames the byte stream and routes each message by type; market
data and trading messages are handed to their own processes, so decoding work
and any decode failure are isolated from the socket loop. `FixAlchemy.Parser`
does the framing and, on demand, full field decoding via modules generated from
your spec.

## Performance

Single core, parsing FIX 4.4 messages (your hardware will differ):

- **Framing** (find and slice a complete message): ~2M msg/s
- **Frame + route** on message type (the default hot path): ~1.2M msg/s
- **Full field decode** into a structured map: ~130–150k msg/s

Full decode is the expensive step, so FixAlchemy skips it unless a handler
needs it. Because sessions are independent processes, aggregate throughput
scales with core count.

## Testing

```
mix test
```

## License

MIT
