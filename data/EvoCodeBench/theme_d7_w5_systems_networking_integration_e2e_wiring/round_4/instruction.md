Update connection limit handling for `data-store` and add endpoint warm-up support.

## Per-service connection limit mode

Add a new per-service config field `connection_limit_mode` (string). Accepted values are `"per-endpoint"` (default, preserves existing behavior) and `"per-service"`.

When `connection_limit_mode = "per-service"`, the existing `max_connections_per_endpoint` value is reinterpreted as the maximum **total** active connections across all endpoints of that service combined, rather than a cap per individual endpoint.

Update the `data-store` service config to use `connection_limit_mode = "per-service"`. Its `max_connections_per_endpoint` is 3, so data-store now allows at most 3 simultaneous connections in total (spread across both endpoints), not 3 per endpoint. All other services remain `"per-endpoint"`.

`connection_limit_mode` must be reloadable via SIGHUP. The `get_service` IPC response should include the current `connection_limit_mode` for the service.

## Endpoint warm-up period

Add a per-endpoint config field `warmup_duration_ms` (integer, default 0, 0 = disabled).

When an endpoint transitions from unhealthy or unknown state to healthy — either via health check recovery or via `reset_circuit_breaker` — start a warm-up timer. For the duration of `warmup_duration_ms` milliseconds the endpoint's **effective weight** is 25% of its configured weight (round down, minimum 1). After the timer expires the effective weight instantly becomes the full configured weight.

During warm-up the endpoint remains eligible for routing; only its weight is reduced.

`warmup_duration_ms` is reloadable via SIGHUP. Set `warmup_duration_ms = 5000` for both data-store endpoints.

### IPC additions

`get_service` response: add two fields per endpoint entry:
- `warming_up` (bool)
- `warmup_remaining_ms` (int)

New IPC command `get_warmup_status`:
- args: `{"name": "<service>"}`
- returns per endpoint: `endpoint`, `warming_up`, `warmup_remaining_ms`, `effective_weight`, `config_weight`

### CLI addition

`meshctl warmup <service>` — calls `get_warmup_status` and prints a table:

```
ENDPOINT          WARMING_UP  REMAINING_MS  EFFECTIVE_WEIGHT  CONFIG_WEIGHT
127.0.0.1:8091    true        2500          1                 4
127.0.0.1:8092    false       0             4                 4
```
