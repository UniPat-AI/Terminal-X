# Service Mesh Health Router

Build a service mesh health monitoring and traffic routing system in Go. The system consists of three integrated components that must work together end-to-end: a **health monitor daemon**, a **traffic router/proxy**, and a **CLI control tool**. All three share state through a local Unix domain socket protocol.

## System Overview

The system manages a set of backend services defined in a TOML configuration file at `/app/config/services.toml`. Each service has multiple endpoints (host:port pairs), health check parameters, and routing weights. The health monitor continuously checks endpoint liveness, the router forwards incoming TCP connections to healthy endpoints using weighted selection, and the CLI queries/controls the system state.

The system implements a **circuit breaker pattern** per-endpoint that adds resilience beyond basic health checking, enforces **per-endpoint connection limits** to prevent overload, and supports **live configuration reload** via SIGHUP without disrupting active connections.

## Configuration Format (`/app/config/services.toml`)

```toml
[global]
health_interval_ms = 2000
unhealthy_threshold = 3
healthy_threshold = 2
stats_window_sec = 60
circuit_breaker_threshold = 3
circuit_breaker_timeout_ms = 5000

[[service]]
name = "api-gateway"
listen_port = 9001
routing_mode = "weighted-round-robin"
drain_timeout_ms = 5000
max_connections_per_endpoint = 50

  [[service.endpoint]]
  address = "127.0.0.1:8081"
  weight = 5
  health_check = "tcp"

  [[service.endpoint]]
  address = "127.0.0.1:8082"
  weight = 3
  health_check = "http"
  health_path = "/healthz"

  [[service.endpoint]]
  address = "127.0.0.1:8083"
  weight = 2
  health_check = "tcp"

[[service]]
name = "data-store"
listen_port = 9002
routing_mode = "least-connections"
drain_timeout_ms = 10000
max_connections_per_endpoint = 3

  [[service.endpoint]]
  address = "127.0.0.1:8091"
  weight = 1
  health_check = "tcp"

  [[service.endpoint]]
  address = "127.0.0.1:8092"
  weight = 1
  health_check = "exec"
  health_cmd = "nc -z 127.0.0.1 8092"

[[service]]
name = "cache-layer"
listen_port = 9003
routing_mode = "weighted-round-robin"
drain_timeout_ms = 3000
max_connections_per_endpoint = 100

  [[service.endpoint]]
  address = "127.0.0.1:8071"
  weight = 4
  health_check = "tcp"

  [[service.endpoint]]
  address = "127.0.0.1:8072"
  weight = 4
  health_check = "tcp"

  [[service.endpoint]]
  address = "127.0.0.1:8073"
  weight = 2
  health_check = "http"
  health_path = "/health"
```

## Component 1: Health Monitor Daemon (`meshd`)

`meshd` is the long-running daemon. Run it as: `./meshd --config /app/config/services.toml`

Health check types:
- **tcp**: Attempt a TCP connection to the endpoint address. Success if connection establishes within 1 second.
- **http**: Send an HTTP GET to `http://<address><health_path>`. Success if response status is 200 and body contains the string `ok` (case-insensitive). Timeout 2 seconds.
- **exec**: Run the specified `health_cmd` as a shell command. Success if exit code is 0. Timeout 3 seconds.

State transitions use threshold counting:
- An endpoint starts as `unknown`. After `healthy_threshold` consecutive successful checks, it transitions to `healthy`.
- After `unhealthy_threshold` consecutive failed checks, a `healthy` endpoint transitions to `unhealthy`.
- Counters reset on state transitions.
- When an endpoint transitions to `unhealthy`, existing connections through the router to that endpoint must be allowed to drain for `drain_timeout_ms` before being forcefully closed.

### Circuit Breaker

Each endpoint has an independent circuit breaker with three states: `closed`, `open`, and `half_open`.

- **Initial state**: `closed`. The endpoint is eligible for routing (subject to health state and weight).
- **Opening**: When an endpoint's health transitions from `healthy` to `unhealthy`, its circuit breaker immediately transitions to `open`.
- **Open state**: The endpoint is completely excluded from routing. No new connections are sent to it. Health checks continue running normally.
- **Half-open transition**: After the circuit has been `open` for `circuit_breaker_timeout_ms` milliseconds, it transitions to `half_open`.
- **Half-open state**: The endpoint is eligible for routing, but only one connection at a time is allowed (as a probe). While a probe connection is active, no additional connections are routed to this endpoint.
  - If the probe connection completes without a backend connection error (i.e., the TCP connection to the backend succeeds), the circuit transitions to `closed`.
  - If the probe connection fails (backend connection refused or timeout), the circuit transitions back to `open` and the timeout restarts.
- **Health recovery does not close the circuit**: If health checks transition the endpoint back to `healthy` while the circuit is `open`, the circuit remains `open`. The circuit must follow its own state machine (open → half_open → successful probe → closed). This ensures the endpoint is genuinely serving traffic before being fully reinstated.
- **Manual reset**: The `reset_circuit_breaker` IPC command forces a circuit back to `closed` regardless of current state.

The circuit breaker state is an additional routing gate on top of health state. An endpoint is eligible for regular routing only when: health state is `healthy`, circuit is `closed`, weight > 0, and state is not `draining`. An endpoint in `half_open` state is eligible for at most one probe connection (if health is `healthy` and no probe is already active).

### Connection Limits

Each service has a `max_connections_per_endpoint` setting. When selecting an endpoint for routing:
- If the selected endpoint's active connection count has reached `max_connections_per_endpoint`, skip it and try the next candidate according to the routing algorithm.
- If all eligible endpoints are at their connection limit, reject the incoming connection immediately (close the socket).
- Connection limit violations are tracked in stats as `rejected_connections` per endpoint (the endpoint that would have been selected but was at capacity gets the rejection counted).

### IPC Protocol

The daemon exposes a Unix domain socket at `/tmp/meshd.sock` using a line-based JSON protocol for IPC:

**Request format**: `{"cmd": "<command>", "args": {<args>}}\n`
**Response format**: `{"status": "ok"|"error", "data": <data>}\n`

Commands:
- `{"cmd": "list_services"}` — returns all services with their endpoints, current health states, and circuit breaker states
- `{"cmd": "get_service", "args": {"name": "<service>"}}` — returns a specific service's full state including circuit breaker state for each endpoint
- `{"cmd": "get_stats", "args": {"name": "<service>"}}` — returns per-endpoint connection statistics within the stats window: total connections, active connections, bytes transferred (in+out), average latency in milliseconds, error count, and rejected_connections
- `{"cmd": "set_weight", "args": {"name": "<service>", "address": "<endpoint>", "weight": <int>}}` — dynamically update an endpoint's routing weight (0 effectively disables it without marking unhealthy)
- `{"cmd": "drain_endpoint", "args": {"name": "<service>", "address": "<endpoint>"}}` — immediately start draining an endpoint (transition to `draining` state, stop sending new connections, wait for existing ones)
- `{"cmd": "get_health_log", "args": {"name": "<service>", "last_n": <int>}}` — returns the last N health check events for the service (timestamp, endpoint, old_state, new_state, check_result)
- `{"cmd": "get_circuit_breakers", "args": {"name": "<service>"}}` — returns per-endpoint circuit breaker state: address, circuit_state (closed/open/half_open), consecutive_failures, time_in_state_ms, probe_active
- `{"cmd": "reset_circuit_breaker", "args": {"name": "<service>", "address": "<endpoint>"}}` — force-reset circuit breaker to `closed`, clear failure counts
- `{"cmd": "reload_config"}` — trigger a configuration reload (same as sending SIGHUP)

## Component 2: Traffic Router (integrated into `meshd`)

The router listens on each service's `listen_port` and forwards incoming TCP connections to healthy endpoints.

Routing modes:
- **weighted-round-robin**: Distribute connections across healthy endpoints proportional to their weights. Track a current index and step through endpoints, accounting for weights. Skip unhealthy, draining, circuit-open, weight-zero, and over-limit endpoints.
- **least-connections**: Route to the healthy endpoint with the fewest active connections. Break ties by selecting the endpoint with the lowest address (lexicographic). Skip unhealthy, draining, circuit-open, weight-zero, and over-limit endpoints.

An endpoint is eligible for regular routing when ALL of the following are true:
1. Health state is `healthy`
2. Circuit breaker state is `closed`
3. Weight is greater than 0
4. State is not `draining`
5. Active connections are below `max_connections_per_endpoint`

An endpoint in `half_open` circuit state is eligible for a single probe connection when: health state is `healthy`, no other probe is currently active on that endpoint, weight > 0, not draining, and below connection limit. When the regular routing finds no eligible endpoints, the router checks for half-open endpoints that can accept a probe before rejecting the connection.

Connection handling:
- Bidirectional byte forwarding between client and selected backend endpoint.
- Track per-connection: start time, bytes in, bytes out, backend endpoint address.
- On backend disconnect, close the client side and vice versa.
- If no healthy endpoints are available when a new connection arrives, reject it immediately (close the socket).
- For half-open probe connections: if the TCP connection to the backend succeeds, the probe is considered successful and the circuit transitions to `closed`. If the backend connection fails (connect error), the probe fails and the circuit transitions back to `open`.

## Component 3: CLI Tool (`meshctl`)

Build as: `./meshctl <command> [args]`

Commands (communicate with `meshd` via the Unix socket):
- `meshctl status` — Print a table showing all services, their endpoints, health states, weights, circuit breaker states, and active connections. Format:
  ```
  SERVICE        ENDPOINT          STATE      WEIGHT  CIRCUIT     ACTIVE
  api-gateway    127.0.0.1:8081    healthy    5       closed      2
  api-gateway    127.0.0.1:8082    unhealthy  3       open        0
  api-gateway    127.0.0.1:8083    healthy    2       closed      1
  data-store     127.0.0.1:8091    healthy    1       closed      5
  data-store     127.0.0.1:8092    healthy    1       closed      3
  cache-layer    127.0.0.1:8071    healthy    4       closed      0
  cache-layer    127.0.0.1:8072    healthy    4       closed      0
  cache-layer    127.0.0.1:8073    unknown    2       closed      0
  ```
- `meshctl stats <service>` — Print per-endpoint statistics as JSON to stdout:
  ```json
  {
    "service": "api-gateway",
    "window_sec": 60,
    "endpoints": [
      {
        "address": "127.0.0.1:8081",
        "total_connections": 150,
        "active_connections": 2,
        "bytes_in": 524288,
        "bytes_out": 1048576,
        "avg_latency_ms": 12.5,
        "errors": 0,
        "rejected_connections": 0
      }
    ]
  }
  ```
- `meshctl set-weight <service> <endpoint> <weight>` — Update endpoint weight. Print `OK` on success.
- `meshctl drain <service> <endpoint>` — Drain an endpoint. Print `OK` on success.
- `meshctl health-log <service> [--last N]` — Print recent health events as JSON array. Default N=20.
- `meshctl resolve <service>` — Print the endpoint that would be selected for the next connection based on current routing state. This is a read-only query that does not advance or modify the routing state. Format: `<address>` (just the address string). Only returns endpoints that pass all routing eligibility criteria (healthy, circuit closed, weight > 0, not draining, below connection limit). If a half-open endpoint is the only option, return it. Returns an error if no endpoint is available.
- `meshctl circuits <service>` — Print per-endpoint circuit breaker states as a table:
  ```
  ENDPOINT          CIRCUIT     FAILURES  TIME_IN_STATE_MS  PROBE
  127.0.0.1:8081    closed      0         15230             false
  127.0.0.1:8082    open        3         4521              false
  127.0.0.1:8083    half_open   0         1205              true
  ```
- `meshctl reset-circuit <service> <endpoint>` — Reset circuit breaker to closed. Print `OK` on success.
- `meshctl reload` — Trigger configuration reload. Print `OK` on success.

## Live Configuration Reload

When `meshd` receives SIGHUP, or when the `reload_config` IPC command is issued, it re-reads the configuration file from its original path and applies changes:

- **New services**: Start listening on the new port, begin health checking new endpoints.
- **Removed services**: Stop accepting new connections on the old port, drain existing connections (respecting `drain_timeout_ms`), then close the listener.
- **New endpoints** added to an existing service: Begin health checking, start as `unknown` with circuit `closed`.
- **Removed endpoints** from an existing service: Drain existing connections, then remove.
- **Updated weights**: Apply immediately to existing endpoints.
- **Updated global parameters** (health_interval_ms, thresholds, etc.): Apply to subsequent health check cycles.
- **Updated per-service parameters** (routing_mode, drain_timeout_ms, max_connections_per_endpoint): Apply immediately.

Active connections must not be disrupted by a reload. Health check history, circuit breaker state, and connection statistics are preserved for endpoints that remain in the configuration.

## Build and Integration Requirements

- The entire system must be buildable with `cd /app && go build ./...` (all packages must compile), producing two binaries: `meshd` and `meshctl`.
- `meshd` must be a single binary that runs both the health monitor and router.
- `meshctl` must be a separate binary that communicates only through the Unix socket.
- All Go source must be under `/app/` with a valid `go.mod`.
- The system must handle concurrent connections safely.
- When `meshd` receives SIGTERM, it must: stop accepting new connections, drain all active connections (respecting per-service `drain_timeout_ms`), close the Unix socket, and exit cleanly.
