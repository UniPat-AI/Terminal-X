Add resource quotas to the pipeline orchestrator. Quotas allow setting environment-level limits on the number of services and total replicas.

**`pipeline.sh quota <environment> set <resource> <limit>`** — Set a resource quota for an environment. Supported resources: `max_services` (maximum number of deployed services) and `max_total_replicas` (maximum sum of all service replica counts). Limit must be a positive integer (>= 1). Output: `QUOTA <env>: <resource>=<limit>`. Error if resource is unsupported: `ERROR: unknown quota resource '<resource>' (must be max_services or max_total_replicas)`. Error if limit is not a positive integer: `ERROR: invalid quota limit '<limit>'`. Error if environment doesn't exist: `ERROR: unknown environment '<env>'`. Validation order: env exists → valid resource → valid limit. Lock enforcement applies (mutation).

**`pipeline.sh quota <environment> get <resource>`** — Get a specific quota's limit and current usage. Output: `<resource>: <limit> (current: <usage>)`. If quota is not set: `<resource>: not set (current: <usage>)`. Usage for `max_services` is the number of currently deployed services. Usage for `max_total_replicas` is the sum of all service replica counts (default 1 per service if not explicitly scaled). Error if resource is unsupported or environment doesn't exist (same errors as set).

**`pipeline.sh quota <environment> list`** — List all set quotas with current usage. Each line: `<resource>: <limit> (current: <usage>)`. Only shows quotas that have been explicitly set. If no quotas set, print nothing. Error if environment doesn't exist.

**`pipeline.sh quota <environment> remove <resource>`** — Remove a quota. Output: `QUOTA <env>: removed <resource>`. Error if quota was not set: `ERROR: quota '<resource>' not set in <env>`. Error if resource unsupported or env doesn't exist. Lock enforcement applies.

**`pipeline.sh quota <environment> --check`** — Check all quotas and report violations. For each set quota, output: `<resource>: OK (<usage>/<limit>)` if within limit, or `<resource>: EXCEEDED (<usage>/<limit>)` if over. At the end, print `All quotas OK` if none exceeded, or `<N> quota(s) exceeded` if any are over. Error if environment doesn't exist.

**Lock enforcement** — `quota set` and `quota remove` (writes) are blocked on locked environments. `quota get`, `quota list`, and `quota --check` (reads) work on locked environments.

**Deploy enforcement** — When deploying a NEW service (not redeploying an existing one) to an environment, check the `max_services` quota. If deploying this service would cause the number of deployed services to exceed the limit, error: `ERROR: deploying <service> would exceed max_services quota (<current+1>/<limit>) in <env>`. This check happens AFTER the lock check but BEFORE the actual deployment. Re-deploying (updating) an already-deployed service does NOT trigger this check. The check applies per service in the deploy loop — if deploying with dependencies, each new service is checked individually.

**Scale enforcement** — When scaling a service (single `scale set`), check `max_total_replicas`. Calculate the projected total: sum of all current replica counts, minus the service's current count, plus the new count. If projected exceeds the limit, error: `ERROR: scaling <service> to <count> would exceed max_total_replicas quota (<projected>/<limit>) in <env>`. This check happens AFTER the health check but BEFORE the replica update. For `scale --all`, calculate the projected total as: new_count * number_of_services. If this exceeds the limit, error: `ERROR: scaling all to <count> would exceed max_total_replicas quota (<projected>/<limit>) in <env>`. The --all check happens AFTER the health check in the pre-check phase.

**History integration** — Each quota set/remove writes an event:
- Set event: `{"timestamp": <unix>, "iso_timestamp": "<ISO8601>", "action": "QUOTA_SET", "service": "-", "version": "-", "resource": "<resource>", "limit": <limit>}`
- Remove event: `{"timestamp": <unix>, "iso_timestamp": "<ISO8601>", "action": "QUOTA_REMOVE", "service": "-", "version": "-", "resource": "<resource>"}`
- History display: `<iso_timestamp> QUOTA_SET <resource>=<limit>` and `<iso_timestamp> QUOTA_REMOVE <resource>`

**Status integration** — The `status <environment>` overview must show quota info after the config line (if quotas are set). Format: `Quotas: <resource>=<limit> (<usage>/<limit>), ...` — one line with all set quotas, comma-separated. Only shown if at least one quota is set.

Quota state is stored in `/app/.pipeline/quotas/<environment>.json` as `{"resource_name": limit_integer}`.
