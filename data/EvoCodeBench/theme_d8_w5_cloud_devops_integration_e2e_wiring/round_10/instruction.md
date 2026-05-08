Add environment cloning to the pipeline orchestrator. Cloning creates a new environment by copying the full operational state from an existing source environment.

**`pipeline.sh clone <source_env> <target_env_name> [--max-replicas N]`** — Clone a source environment into a new target environment. The target environment must not already exist (in the manifest or in state). The source environment must exist. The source environment must not be locked. Output on success: `CLONE <source_env> -> <target_env_name> (<N> services)` where N is the number of deployed services copied (0 if source has no deployments).

Error if source environment doesn't exist: `ERROR: unknown environment '<source_env>'`. Error if target environment already exists: `ERROR: environment '<target_env_name>' already exists`. Error if source environment is locked: `ERROR: <source_env> is locked (<reason>)`. Validation order: source exists -> target does not exist -> source not locked.

**What is copied** — The clone copies the following state from the source environment to the target:
- Deployed services (deployment state including versions and timestamps)
- Replica counts for each service
- Service-level replica bounds
- Health states (including state snapshots)
- Config variables
- Quotas

**What is NOT copied** — The following are NOT transferred to the target:
- Locks (the new environment starts unlocked)
- Events/history (the new environment starts with a fresh event log containing only the CLONE event)
- Snapshots (the new environment starts with no snapshots)

**Manifest update** — The new environment must be added to the `environments` section of `pipeline.yaml` so it persists across invocations. The new entry uses `deploy_target: "/deployments/<target_env_name>"`, `health_check_port` copied from the source environment, and `max_replicas` set to the value of the `--max-replicas` flag. If `--max-replicas` is not specified, the source environment's `max_replicas` value is used. The `--max-replicas` value must be a positive integer (>= 1); error if invalid: `ERROR: invalid max-replicas '<value>'`. The max-replicas validation happens after the lock check.

**History integration** — A single CLONE event is written to the TARGET environment's event log (the source environment's event log is not modified):
- Event: `{"timestamp": <unix>, "iso_timestamp": "<ISO8601>", "action": "CLONE", "service": "-", "version": "-", "source": "<source_env>"}`
- History display: `<iso_timestamp> CLONE from <source_env>`

**Status integration** — After cloning, `status` (without arguments) must include the new environment in its summary. `status <target_env_name>` must show the cloned services, replicas, health states, config, and quotas exactly as they would appear for any other environment.

**Interaction with other commands** — The cloned environment is fully operational. All existing commands (deploy, rollback, promote, scale, health, config, quota, lock, unlock, snapshot, restore, diff, history) work on the cloned environment the same as any other environment. The cloned environment can itself be used as a source for promote, diff, or further clone operations.
