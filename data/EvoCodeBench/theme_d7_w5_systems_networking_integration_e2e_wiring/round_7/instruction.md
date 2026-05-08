Now add service dependency health checking to meshrouter.

Add a `depends_on` field to each service block in the config (array of service names, default empty). For example, setting `depends_on = ["data-store"]` on api-gateway means api-gateway requires data-store to be available before accepting connections.

Update the existing `api-gateway` service config to set `depends_on = ["data-store"]`. Leave `data-store` and `cache-layer` with no dependencies by default.

Before accepting any new connection (prior to rate limiting), check that every service listed in `depends_on` has at least one healthy endpoint with its circuit breaker closed. If any dependency fails this check, reject the connection immediately with a new access log result `"rejected_dependency"`. The access log entry for such rejections must include a `failed_dependency` field containing the name of the first unavailable dependency service.

Track a new per-service stat `dependency_rejections` counting how many connections were rejected due to dependency unavailability.

Add a new IPC command `get_dependencies` that accepts `{"name": "<service>"}` and returns:
```json
{"status": "ok", "data": {"service": "api-gateway", "dependencies": [{"name": "data-store", "available": true, "healthy_endpoints": 2}]}}
```

Add a new CLI subcommand `meshctl deps [service]` that prints a table:
```
SERVICE        DEPENDS_ON    AVAILABLE  HEALTHY_ENDPOINTS
api-gateway    data-store    true       2
api-gateway    cache-layer   true       3
```
If no service is specified, show all services that have at least one dependency configured.

At config load time (both initial load and SIGHUP reload), detect circular dependencies (e.g. A depends on B, B depends on A). If a cycle is found, log a warning and drop the edge that closes the cycle. The `depends_on` field must be reloadable via SIGHUP.

Test with the existing three services: api-gateway (9001), data-store (9002), cache-layer (9003).
