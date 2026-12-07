# Known gaps

## Certification against a counterparty

Every acceptor test drives it from `FixAlchemy.Client` or a raw socket. Because
both roles share `FixAlchemy.Engine`, a place where the engine misreads the
session specification is invisible in those tests: both sides make the same
assumption and agree. Certification against the counterparty's own engine is
what would find it, and belongs to whoever runs the venue integration.

## `FixAlchemy.Session` holds the better name

The shared session protocol is `FixAlchemy.Engine` because `FixAlchemy.Session`
was taken by the handshake-subscriber base. If that base is ever renamed — to
`FixAlchemy.SessionHandler` or similar — the protocol module has a better name
available. Renaming it breaks every adapter with `use FixAlchemy.Session`.

## `FixAlchemy.Feed` is single-node

A session on one node does not receive a price published on another. A
clustered deployment — connections spread across machines, instruments priced
on several hosts — needs the source price replicated to every node, each node
then walking its own local tree. What crosses the network is the source price,
one message per node, not the transformed values.

The transport for that belongs behind `FixAlchemy.PubSub`, which already exists
for status and portfolio events, rather than a hand-rolled `Node.list/0`
broadcast: cluster membership, node up and down, and per-symbol interest are
what a pub/sub library is for, and its per-message cost is irrelevant at one
message per node.

Local dispatch inside a node is a separate question. `Registry` with duplicate
keys, partitions, and `parallel: true` measures the same as the hand-rolled ETS
and spawn in `FixAlchemy.Feed`, and frees subscriptions on exit without the
monitor bookkeeping the current implementation carries.
