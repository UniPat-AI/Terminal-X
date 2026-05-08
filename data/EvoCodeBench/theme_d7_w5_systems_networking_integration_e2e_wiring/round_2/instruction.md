# Per-Service Rate Limiting and Connection Retry

Add per-service rate limiting using a token bucket algorithm and automatic connection retry with exponential backoff to the mesh router.

## Rate Limiting

Each service gets a configurable token bucket rate limiter applied before endpoint selection. New config fields on each `[[service]]`:

- `rate_limit_rps` (int) — tokens per second; 0 means unlimited (default)
- `rate_limit_burst` (int) — max bucket size; defaults to `rate_limit_rps` if omitted or 0
- `rate_limit_queue_depth` (int) — max connections waiting for a token; 0 means reject immediately when no tokens (default)
- `rate_limit_queue_timeout_ms` (int) — max time a queued connection waits for a token before being rejected; default 1000

When a connection arrives and no tokens are available:
- If `rate_limit_queue_depth > 0` and the queue is not full, the connection waits (up to `rate_limit_queue_timeout_ms`) for a token.
- If the queue is full or the timeout expires, the connection is rejected.

Implementation requirements:
- The token bucket uses lazy continuous refill computed at each request arrival: `tokens = min(burst, tokens + rps * elapsed_seconds)`. Do not use a background goroutine for refilling.
- `rate_limit_burst` is independently configurable from `rate_limit_rps`. For example, `rps=2` with `burst=8` allows bursts of 8 connections while refilling at 2 per second.
- When rate limit parameters change (via `set_rate_limit` or config reload), the current token count is preserved but capped to the new burst value if it exceeds.
- Rate limiting is applied before endpoint selection. A connection rejected by rate limiting must NOT count as a failure toward any endpoint's circuit breaker.
- The `rate_limited` counter increments on immediate no-token rejections and queue-full rejections. Queue timeout rejections increment `queue_timeouts`.

## Retry with Exponential Backoff

When a backend connection (dial) fails, the router can retry on a different endpoint. New config fields on each `[[service]]`:

- `max_retries` (int) — max retry attempts after initial failure; 0 means no retries (default)
- `retry_delay_ms` (int) — initial backoff delay in ms; default 100
- `retry_backoff_multiplier` (float) — multiplier applied to delay each attempt; default 2.0
- `retry_max_delay_ms` (int) — cap on backoff delay; default 5000

Retry behavior:
- On dial failure, select a different endpoint (never the same one consecutively).
- Delay: `retry_delay_ms * retry_backoff_multiplier^(attempt-1)`, capped at `retry_max_delay_ms`.
- Each failed dial attempt counts toward that endpoint's circuit breaker failure tracking.
- If all retries are exhausted, reject the connection.
- The retry delay (`retry_delay_ms * backoff_multiplier^(attempt-1)`, capped at `retry_max_delay_ms`) is a real wait: the connection is held for the computed duration between each retry attempt.

## New Stats

Per-endpoint statistics fields to add: `rate_limited`, `queued`, `queue_timeouts`, `retries`, `retry_successes`.

## New IPC Commands

- `get_rate_limit_status` with args `{"name": "<service>"}` — returns `tokens_available` (float), `queue_depth` (int), `rate_limited` (int), `queued` (int), `queue_timeouts` (int), `rps` (number), and `burst` (number) reflecting the active configuration.
- `set_rate_limit` with args `{"name": "<service>", "rps": <int>, "burst": <int>}` — dynamically update a service's rate limit parameters. Returns ok status.

## New CLI Commands

- `meshctl rate-limit <service>` — prints a table with columns: `SERVICE`, `RPS`, `BURST`, `TOKENS`, `QUEUED`, `RATE_LIMITED`, `QUEUE_TIMEOUTS`
- `meshctl set-rate-limit <service> <rps> <burst>` — updates rate limit and prints `OK`

## Config Reload

Rate limit configuration must be reloadable via SIGHUP and the `reload_config` IPC command, updating token bucket parameters for existing services without disrupting active connections.
