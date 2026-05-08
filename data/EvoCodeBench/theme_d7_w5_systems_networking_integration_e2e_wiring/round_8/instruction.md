Update circuit breaker probing behavior and add connection mirroring support.

**Circuit breaker half_open probes**

The half_open state currently allows exactly one probe connection at a time. Change it to allow a configurable batch of concurrent probes.

Add a global config field `half_open_max_probes` (integer, default 3). In half_open state, accept up to that many concurrent connections as probes. Once the batch limit is reached, reject further connections until the batch finishes. When all probes in the batch have completed, evaluate the results: if more than half succeeded, close the circuit; otherwise reopen it and restart the open timeout. This replaces the previous single-probe logic.

`half_open_max_probes` should be reloadable via SIGHUP.

**Connection mirroring**

Add traffic shadowing support per service. New per-service config fields:
- `mirror_endpoint` (string, `address:port`, empty means disabled)
- `mirror_sample_pct` (integer 0–100)

Update the existing `cache-layer` service config to set `mirror_endpoint = "127.0.0.1:8073"` and `mirror_sample_pct = 100`. Leave mirroring disabled for the other services by default.

When a connection is selected for mirroring (sampled according to `mirror_sample_pct`), after connecting to the primary endpoint also dial the mirror endpoint. Forward client-sent data to both. Discard any response from the mirror; only the primary response reaches the client. If the mirror connection fails to establish or drops at any point, ignore it — the primary connection is unaffected.

Add a per-service stat `mirrored_connections` counting how many connections have been mirrored since startup.

New IPC command `get_mirror_status` with args `{"name": "<service>"}` — return the mirror config (`mirror_endpoint`, `mirror_sample_pct`) and current `mirrored_connections` count.

New CLI subcommand `meshctl mirror <service>` — calls `get_mirror_status` and prints the mirror endpoint, sample percentage, and mirrored connection count.

Access log entries for mirrored connections should include a `mirrored: true` field (omit or set false for non-mirrored).

`mirror_endpoint` and `mirror_sample_pct` are reloadable via SIGHUP.
