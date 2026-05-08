Add service health tracking to the pipeline orchestrator. Each deployed service has a health state that can be healthy, unhealthy, or degraded.

**`pipeline.sh health <environment> <service> set <state>`** — Set the health state for a deployed service. State must be one of: `healthy`, `unhealthy`, `degraded`. Output: `HEALTH <env>/<service> set to <state> (was <previous_state>)`. Default health state for any deployed service is `healthy`. Error if state is invalid: `ERROR: invalid health state '<state>' (must be healthy, unhealthy, or degraded)`. Error if service doesn't exist: `ERROR: unknown service '<service>'`. Error if environment doesn't exist: `ERROR: unknown environment '<env>'`. Error if service not deployed: `ERROR: <service> is not deployed to <env>`. Validation order: env exists → service exists → valid state → deployed. Lock enforcement applies (mutation).

**`pipeline.sh health <environment> <service>`** — Get the current health state for a deployed service. Output: `<service>: <state>`. Default is `healthy` if never explicitly set or after deploy/rollback/promote. Error if service not deployed: `ERROR: <service> is not deployed to <env>`. Error if service/env doesn't exist (same as above).

**`pipeline.sh health <environment>`** — List health states for all deployed services in an environment, sorted alphabetically by service name. Each line: `<service>: <state>`. If no services deployed, print nothing. Error if environment doesn't exist: `ERROR: unknown environment '<env>'`.

**`pipeline.sh health <environment> --filter <state>`** — List only services matching the given health state, sorted alphabetically. Each line: `<service>: <state>`. If no services match, print nothing. The filter value must be one of healthy, unhealthy, degraded. Error if invalid: `ERROR: invalid health state '<state>' (must be healthy, unhealthy, or degraded)`. Error if environment doesn't exist: `ERROR: unknown environment '<env>'`.

**Lock enforcement** — `health <env> <service> set <state>` (write) is blocked on locked environments. `health <env> <service>`, `health <env>`, and `health <env> --filter <state>` (reads) work on locked environments.

**History integration** — Each health set operation writes a HEALTH event:
- Event: `{"timestamp": <unix>, "iso_timestamp": "<ISO8601>", "action": "HEALTH", "service": "<service>", "version": "-", "state": "<new_state>", "previous_state": "<old_state>"}`
- History display: `<iso_timestamp> HEALTH <service> <previous_state> -> <new_state>`

**Status integration** — The `status <environment>` detail view must show health state after the replica count for each service: `<service>: <version> (deployed at <timestamp>) [<count> replicas] [<HEALTH_STATE>]`. The health state is displayed in UPPERCASE (e.g., `[HEALTHY]`, `[UNHEALTHY]`, `[DEGRADED]`). Default is `[HEALTHY]` if never set.

**Deploy interaction** — When a service is deployed (or redeployed), its health state resets to `healthy`. When a service is rolled back, its health state resets to `healthy`. When a promote happens, the target service gets health state `healthy` (regardless of source health state). Health state in the source environment is NOT affected by promote.

**Scale interaction** — Cannot scale UP (increase replica count) an unhealthy service. Error: `ERROR: cannot scale up unhealthy service '<service>' in <env>`. Scaling down or to the same count is allowed for unhealthy services. Degraded services CAN be scaled up normally. This restriction also applies to `scale --all`: if any service is unhealthy and the new count would increase its replica count, the entire batch fails with the error for the first alphabetically affected service. The `--all` health pre-check happens after the bounds pre-check.

**Promote interaction** — Cannot promote an unhealthy service from the source environment. If any service in the promotion batch is unhealthy in the source environment, the entire promote fails: `ERROR: cannot promote unhealthy service '<service>' from <source_env>` (report the first alphabetically that is unhealthy). Degraded services CAN be promoted normally. The health check happens before version comparison — even if the version would be skipped, an unhealthy source service still causes an error.

Health state is stored in `/app/.pipeline/health/<environment>.json` as `{"service_name": {"state": "<state>", "state_snapshot": <service_state_dict>}}`. The `state_snapshot` tracks the service's deployment state at the time health was set — when deployment state changes (deploy/rollback/promote), the snapshot no longer matches and the service reverts to default `healthy`.
