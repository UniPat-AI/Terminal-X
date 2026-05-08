Update the mesh router to fix least-connections tie-breaking and add per-service connection idle timeouts.

**Least-connections tie-breaking**

The current tie-breaking in least-connections routing is wrong. When multiple endpoints share the same active-connection count, they should be preferred by weight (higher weight wins), not just by address order. Keep lexicographic address as the secondary tie-breaker (i.e., weight first, then address). Update the selection logic accordingly.

**Per-service connection idle timeout**

Add an `idle_timeout_ms` integer field to each service config (default 0, meaning disabled). When set, any proxied connection that sees no data transferred in either direction for that many milliseconds should be forcefully closed. On close, increment a new per-endpoint stat `idle_timeouts`.

This field must be reloadable via SIGHUP / `reload_config`. The `get_service` IPC response should include the current `idle_timeout_ms` value for the service.

New IPC command `get_connections`:
- Request: `{"cmd": "get_connections", "args": {"name": "<service>"}}`
- Response: `{"status": "ok", "data": {"connections": [{"endpoint": "addr", "client": "addr", "age_ms": N, "idle_ms": N, "bytes_in": N, "bytes_out": N}]}}`

New CLI command `meshctl connections <service>` — print a table to stdout:
```
ENDPOINT          CLIENT            AGE_MS   IDLE_MS  BYTES_IN  BYTES_OUT
127.0.0.1:8091    127.0.0.1:54321   5230     120      1024      2048
```
