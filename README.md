# FixAlchemy

A FIX protocol engine for Elixir, driven by the venue's FIX dictionary.

FixAlchemy frames the FIX byte stream, runs the session protocol, and routes
each message to your code by type. A message you handle is decoded at its
handler, over the fields the handler reads. A message no handler registers is
routed and discarded without being decoded.

## Features

- **Dictionary-driven.** Given a FIX dictionary XML (`FIX44.xml`, `FIXT11.xml`,
  or a vendor variant), FixAlchemy generates the field, message, and
  repeating-group parsers for that dialect. All begin strings are supported,
  including `FIXT.1.1` for FIX 5.x.
- **Per-message decoding.** Decoding is performed by the handler for a message
  type, over the fields it reads. Unhandled types are not decoded.
- **Pluggable session behaviour.** The engine runs the FIX session protocol.
  The logon handshake and per-message reactions are supplied as a function; the
  default is a plain FIX session, and broker adapters (such as `fxcm_alchemy`)
  provide their own.
- **Optional, off by default.** TLS, inbound checksum validation, and sequence
  recovery — gap detection, ResendRequest, SequenceReset, and message replay.

## Installation

```elixir
def deps do
  [
    {:fix_alchemy, github: "your-org/fix_alchemy"}
  ]
end
```

FixAlchemy requires a FIX dictionary XML. Configure it globally:

```elixir
# config/config.exs
config :fix_alchemy, spec_file: "priv/specs/FIX44.xml"
```

or pass `:spec_file` per connection.

## Quick start

```elixir
{:ok, conn} =
  FixAlchemy.connect(
    host: "fixdemo.example.com",
    port: 9043,
    username: "demo",
    sender_comp_id: "CLIENT1",
    target_comp_id: "SERVER",
    spec_file: "priv/specs/FIX44.xml"
  )

FixAlchemy.subscribe_market_data(conn, ["EUR/USD", "GBP/USD"])
FixAlchemy.get_instrument(conn, "EUR/USD")
#=> %{bid: "1.0828", ask: "1.0829", ...}

FixAlchemy.disconnect(conn)
```

Send any message the built-in helpers don't cover directly:

```elixir
FixAlchemy.send_message(conn, {"D", [{55, "EUR/USD"}, {54, "1"}, {38, "1000"}]})
```

## Connection options

| Option | Default | Description |
|---|---|---|
| `:host` / `:port` | — | Server address (required) |
| `:username` / `:sender_comp_id` | — | Session identity (required) |
| `:target_comp_id` | — | Counterparty CompID (required) |
| `:target_sub_id` | — | TargetSubID, when the venue requires one |
| `:password` | — | Sent in logon when `:user_on_login` is set |
| `:spec_file` | app config | Path to the FIX dictionary XML |
| `:heartbeat_interval` | `30` | Seconds |
| `:reset_seq_number` | `"Y"` | Reset sequence numbers on each logon |
| `:tls` | `false` | Connect over TLS (verified against the OS trust store) |
| `:validate_checksum` | `false` | Drop inbound messages that fail their checksum |
| `:sequence_recovery` | `false` | Inbound/outbound sequence recovery (see below) |

## Sequence recovery

By default (`reset_seq_number: "Y"`) FixAlchemy resets sequence numbers on each
logon. For counterparties that maintain sequence numbers across sessions and
expect gap-fill recovery, enable it:

```elixir
FixAlchemy.connect(
  # ...
  reset_seq_number: "N",
  sequence_recovery: true
)
```

With recovery enabled, FixAlchemy tracks inbound `MsgSeqNum`, sends a
`ResendRequest` on a gap (holding later messages until the gap is filled, so
handlers receive them in order), answers inbound `ResendRequest`s by replaying
stored messages with `PossDupFlag` and gap-filling admin messages, and honours
`SequenceReset`. Sent messages are retained in a `FixAlchemy.MessageStore`
(in-memory by default; provide a module for durable storage).

## Architecture

Each connection is a supervision tree — the session process and the handlers
you supply:

```
SessionSupervisor
├── Client      # the socket: framing, session protocol, liveness, reconnect
└── handlers…   # per-session state, fed decoded messages off the socket loop
```

The `Client` frames the stream, runs the FIX session protocol, and routes each
message by type. Field decoding, and any decode failure, occurs in a handler
rather than on the socket loop. `FixAlchemy.Parser` performs framing and, at a
handler's request, the field decode for a single message.

## Performance

Single core, FIX 4.4, hardware-dependent:

| Operation | Throughput |
|---|---|
| Frame a complete message | ~2M msg/s |
| Frame and route by type | ~1.2M msg/s |
| Full field decode of one message | ~130–150k msg/s |

## Running on the BEAM

Each session is a supervised process: a crash or a slow handler on one
connection does not affect another, and sessions run concurrently across cores.
Reconnection, backpressure, and hot code upgrades are provided by the runtime.

## Testing

```
mix test
```

## License

MIT
