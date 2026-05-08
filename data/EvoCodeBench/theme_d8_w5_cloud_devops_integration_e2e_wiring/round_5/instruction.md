Add environment locking to the pipeline orchestrator. Locking prevents destructive operations on an environment while allowing read-only queries to continue.

**`pipeline.sh lock <environment> [--reason REASON]`** — Lock an environment. Output: `LOCKED <env>: <reason>` (default reason is `manual lock` if not specified). Locking an already-locked environment updates the reason and prints the same output (idempotent). Error if the environment doesn't exist in the manifest: `ERROR: unknown environment <env>`.

**`pipeline.sh unlock <environment>`** — Unlock an environment. Output: `UNLOCKED <env>`. Unlocking an already-unlocked environment prints the same output (idempotent, not an error). Error if the environment doesn't exist: `ERROR: unknown environment <env>`.

**`pipeline.sh lock --list`** — List all currently locked environments. Each line: `<env>: <reason> (locked since <ISO8601_timestamp>)`. Print nothing if no environments are locked. Environments are listed alphabetically.

**Lock enforcement** — When an environment is locked, the following commands must fail with `ERROR: <env> is locked (<reason>)` and perform no state changes:
- `deploy` (deploying to a locked environment)
- `promote` (when the target environment is locked; source being locked is OK)
- `rollback` (rolling back from a locked environment)
- `restore` (restoring into a locked environment)

Commands that continue to work on locked environments (read-only): `status`, `diff`, `history`, `snapshot`, `validate`, `order`, `build`, `test`, `graph`, `bump`, `lock`, `unlock`.

**Status integration** — The `status <environment>` detail view (when an environment argument is given) must include lock status. If the environment is locked, add a line at the top before service listings: `[LOCKED: <reason>]`. If unlocked, add nothing extra.

**History integration** — Lock and unlock operations must write events to the environment's event log (the same JSONL file used by deploy, rollback, promote, and restore). This ensures `history` shows a complete audit trail.

- Lock event: `{"timestamp": <unix>, "iso_timestamp": "<ISO8601>", "action": "LOCK", "service": "-", "version": "-", "reason": "<reason>"}`
- Unlock event: `{"timestamp": <unix>, "iso_timestamp": "<ISO8601>", "action": "UNLOCK", "service": "-", "version": "-"}`

The `history <environment>` command must display these events:
- Lock: `<iso_timestamp> LOCK <reason>`
- Unlock: `<iso_timestamp> UNLOCK`

These events appear in chronological order alongside DEPLOY, ROLLBACK, PROMOTE, and RESTORE events.

Lock state must persist across command invocations (use the filesystem).
