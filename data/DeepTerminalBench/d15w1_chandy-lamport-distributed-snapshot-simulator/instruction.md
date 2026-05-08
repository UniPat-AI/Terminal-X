Build a simulator for the Chandy-Lamport distributed snapshot algorithm in Go.

You're given two data files: `/app/topology.json` defines a set of processes (each with an initial integer balance) and unidirectional communication channels between them. `/app/events.json` is a sequence of events ordered by a global sequence number — these include message sends and receives, internal state changes, snapshot triggers, process crashes, and recoveries.

Walk through the events one at a time, in sequence-number order. Every process tracks a balance (from topology.json), a Lamport logical clock (starts at 0), and an in-transit message queue per incoming channel. The Lamport clock follows the standard rules: internal events and sends increment by 1; receives set the clock to max(local_clock, sender_timestamp) + 1.

When a `snapshot_init` event fires on some process, that process kicks off the Chandy-Lamport protocol:
- Immediately save its own local state (balance + clock)
- Push a marker into every outgoing channel
- Begin recording all incoming messages on every incoming channel

On receiving a marker over channel C for a particular snapshot_id:
* First marker this process has seen for that snapshot → record local state, forward markers on all outgoing channels, mark channel C's state as empty (nothing recorded yet)
* Already recorded state for this snapshot → stop recording on C, and whatever messages arrived on C since the local snapshot was taken becomes C's channel state

A snapshot finishes once every process has saved its state and every channel has been captured.

Multiple snapshots can run concurrently — different `snapshot_init` events with different snapshot_ids. Keep each one's marker tracking and channel recording completely separate.

Regarding failures: a `process_fail` event takes a process down. While crashed, it ignores all subsequent events until it recovers. Messages headed for it pile up in the channel but don't get delivered. If an in-progress snapshot hasn't captured this process yet, the snapshot stays incomplete.

Recovery (`process_recover`) brings the process back with its pre-crash balance and Lamport clock intact. Upon recovery, check every active snapshot — if any still needs this process's state, record it right away and send out markers.

For completed snapshots, determine consistency: a snapshot is consistent when every received message reflected in a process's recorded state has a matching send in either the sender's recorded state or some channel state. Also compute a global virtual time for each snapshot — that's the minimum Lamport clock across all recorded process states.

Three output files go into `/app/output/`, all JSON:

* `snapshots.json` — array of snapshot objects, one per snapshot_id
* `final_states.json` — maps each process_id to its final state after all events have been processed
* `event_log.json` — the processed event stream, annotated with Lamport clock values

Check `/app/schema/` for the exact JSON structure each file needs to follow.

Entry point: `go run /app/snapshot_sim.go`

All communication is simulated — no real networking involved. A message only arrives when there's an explicit receive event for it in events.json. Channels maintain FIFO order.
