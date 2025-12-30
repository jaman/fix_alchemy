# FIXAlchemy

High-performance FIX protocol engine for Elixir. Designed as a pluggable backend for trading platforms like TradeAlchemy.

## Features

- **Ultra-fast binary pattern matching parser** (0.5 μs per message)
- **16x faster** than traditional string-based parsing
- **Any FIX version support** (FIX.4.4, FIX.4.2, FIX.T.1, FIX.5.0SP2, etc.)
- **GenServer client** managing connection lifecycle
- **Automatic heartbeat management**
- **Session management** (login, reconnect, sequence numbers)
- **Market data subscriptions**
- **Order management**
- Clean, documented API

## Installation

Add `fix_alchemy` to your list of dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:fix_alchemy, "~> 0.1.0"}
  ]
end
```

## Quick Start

```elixir
# Connect to a FIX server
{:ok, client} = FixAlchemy.connect(
  host: "fixdemo.fxcorporate.com",
  port: 9043,
  username: "demo_user",
  sender_comp_id: "CLIENT1",
  target_sub_id: "DEMO"
)

# Subscribe to market data
FixAlchemy.subscribe_market_data(client, ["EUR/USD", "GBP/USD", "USD/JPY"])

# Get current market data for an instrument
instrument_data = FixAlchemy.get_instrument(client, "EUR/USD")

# Send a market order
FixAlchemy.order(client, "EUR/USD", 1000, :buy)

# Get account information
account = FixAlchemy.get_account(client)

# Request available instruments
FixAlchemy.request_instruments(client)
instruments = FixAlchemy.list_instruments(client)

# Disconnect
FixAlchemy.disconnect(client)
```

## Backend Architecture

FIXAlchemy implements the `TradingBackend` behavior, providing a standardized interface for trading platforms. This allows your application to swap between different broker protocols (FIX, REST, WebSocket) without changing application code.

### Using the Backend Interface

```elixir
# Connect using the backend adapter
{:ok, conn} = TradingBackend.FIXAdapter.connect(
  host: "fixdemo.fxcorporate.com",
  port: 9043,
  username: "demo_user",
  sender_comp_id: "CLIENT1",
  spec_file: "FIXFXCM10.xml"
)

# All operations return consistent {:ok, result} | {:error, reason} tuples
{:ok, order_id} = TradingBackend.FIXAdapter.market_order(conn, "EUR/USD", 1000, :buy)
{:ok, positions} = TradingBackend.FIXAdapter.get_positions(conn)
{:ok, summary} = TradingBackend.FIXAdapter.get_account_summary(conn)
```

### Multi-Backend Support

The `TradingBackend` behavior enables connecting to multiple brokers simultaneously:

```elixir
# Connect to different brokers
{:ok, fxcm} = TradingBackend.FIXAdapter.connect(fxcm_opts)
{:ok, oanda} = TradingBackend.OandaAdapter.connect(oanda_opts)  # Future

# Execute on specific backends
TradingBackend.FIXAdapter.market_order(fxcm, "EUR/USD", 1000, :buy)
TradingBackend.OandaAdapter.market_order(oanda, "EUR/USD", 1000, :buy)
```

### Implementing Custom Backends

To add support for a new broker protocol, implement the `TradingBackend` behavior:

```elixir
defmodule TradingBackend.MyBrokerAdapter do
  @behaviour TradingBackend

  @impl true
  def connect(opts), do: # Your implementation

  @impl true
  def market_order(conn, instrument, size, side, opts), do: # Your implementation

  # ... implement all required callbacks
end
```

See `TradingBackend` module documentation for the complete behavior specification.

## FIX Specification Configuration

FIXAlchemy uses XML spec files to dynamically load field and message type definitions. This allows support for any FIX version and broker-specific extensions.

### Providing a Spec File

You can configure the FIX spec file in three ways (in order of precedence):

#### 1. Per-Connection Override

```elixir
{:ok, client} = FixAlchemy.connect(
  spec_file: "/path/to/FIXFXCM10.xml",  # Connection-specific spec
  host: "fixdemo.fxcorporate.com",
  port: 9043,
  username: "demo_user",
  sender_comp_id: "CLIENT1"
)
```

#### 2. Application Configuration

In `config/config.exs` or `config/runtime.exs`:

```elixir
config :fix_alchemy, spec_file: "/path/to/FIXFXCM10.xml"
```

#### 3. Environment Variable

```bash
export FIX_SPEC_FILE=/path/to/FIXFXCM10.xml
mix run
```

### Multiple Simultaneous Specs

FIXAlchemy supports multiple connections with different FIX specs simultaneously. Each connection creates its own namespaced ETS tables based on the spec file hash, allowing:

- Connection A using `FIXFXCM10.xml` (FXCM-specific fields)
- Connection B using `FIX44.xml` (standard FIX 4.4)
- Connection C using `FIX50SP2.xml` (FIX 5.0 SP2)

All running in the same application without conflicts.

### Spec File Format

FIXAlchemy parses standard FIX XML specification files with the following structure:

```xml
<fix major="4" minor="4">
  <messages>
    <message name="Logon" msgtype="A" msgcat="admin">
      <field name="..." required="Y/N" />
    </message>
  </messages>
  <fields>
    <field number="1" name="Account" type="STRING" />
    <field number="35" name="MsgType" type="STRING">
      <value enum="A" description="LOGON" />
      <value enum="0" description="HEARTBEAT" />
    </field>
  </fields>
</fix>
```

## Configuration Options

```elixir
FixAlchemy.connect(
  # Required
  host: "fixdemo.fxcorporate.com",        # Server hostname
  port: 9043,                              # Server port
  username: "demo_user",                   # FIX username
  sender_comp_id: "CLIENT1",               # Sender component ID

  # Optional
  spec_file: "/path/to/spec.xml",          # FIX spec file (see above for precedence)
  password: "secret",                      # FIX password
  target_sub_id: "DEMO",                   # Target sub ID
  target_comp_id: "FXCM",                  # Target component (default: "FXCM")
  fix_version: "FIX.4.4",                  # FIX version (default: "FIX.4.4")
  heartbeat_interval: 30,                  # Heartbeat interval in seconds (default: 30)
  reset_seq_number: "Y",                   # Reset sequence on login (default: "Y")
  user_on_login: false                     # Send credentials in logon (default: false)
)
```

## Architecture

FIXAlchemy is composed of three main components:

### FixAlchemy.SpecParser

XML specification parser:
- Parses FIX spec XML files at initialization
- Extracts field definitions (tag → name mappings)
- Extracts message type definitions (code → name mappings)
- Populates namespaced ETS tables per spec file
- Supports multiple simultaneous specs via hash-based table naming
- Built on Erlang's `:xmerl` for zero external dependencies

### FixAlchemy.Parser

Ultra-fast binary pattern matching parser:
- **0.5 μs per message** (500 nanoseconds)
- **16x faster** than string-based parsing
- Zero-copy binary operations with compiler-optimized dispatch
- Supports any FIX version (optimized for common FIX.4.4)
- Field and message type lookups via spec-specific ETS tables
- Optional full message processing to structured maps with atom keys
- Handles TCP stream fragmentation (partial messages, multiple messages in buffer)

### FixAlchemy.Client

GenServer managing FIX session lifecycle:
- TCP connection management
- Automatic login and heartbeat
- Message routing and handling
- Market data subscription management
- Order submission
- Per-connection spec file support

## Usage as a Backend

FIXAlchemy is designed to implement the `TradingBackend` protocol for integration with platforms like TradeAlchemy. The clean API allows it to be swapped with other backends (Oanda, Interactive Brokers, etc.) without changing application code.

## Development

```bash
# Get dependencies
mix deps.get

# Run tests
mix test

# Generate documentation
mix docs

# Format code
mix format
```

## Testing with Live Servers

See `SimpleFIX.livemd` in the project root for a reference implementation with live examples connecting to FXCM demo servers.

## License

MIT

