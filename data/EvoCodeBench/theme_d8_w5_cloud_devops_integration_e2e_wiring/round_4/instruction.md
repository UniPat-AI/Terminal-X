The rollback behavior is wrong — rolling back a service should restore the previous version from event history, not just remove it entirely. Also, the deploy command has been silently overwriting versions without any record of what was there before.

Fix rollback to work as an actual rollback: when you roll back a service from an environment, find the most recent non-rollback event for that service *before* the current deployment and restore that version. If there is no prior version (the service was deployed for the first time), then remove it entirely as before.

The rollback output changes to: `ROLLBACK <service> from <env>: <current_version> -> <previous_version>` (or `ROLLBACK <service> from <env>: <current_version> -> (removed)` if no prior version exists).

Rollback should fail if the service is not currently deployed (same as before).

Additionally, add a `--to-version` flag to rollback that lets you roll back to a specific version from history rather than the most recent previous one. If the specified version doesn't exist in history for that service, print `ERROR: version not found in history for <service>`.

Add a new `pipeline.sh snapshot <environment>` command that captures the complete state of an environment as a named point-in-time snapshot. Each snapshot gets an auto-incrementing ID (starting from 1) and records all services with their current versions and timestamps. Output: `SNAPSHOT <env> #<id> (<N> services)`.

Add `pipeline.sh snapshot --list <environment>` to list all snapshots: `#<id> <iso_timestamp> (<N> services)`.

Add `pipeline.sh restore <environment> <snapshot_id>` to restore an environment to a snapshot state. This replaces the environment's entire service set with the snapshot's recorded versions. Output one line per service: `RESTORE <service> -> <env> (<version>)`, then a summary: `Restored <N> services from snapshot #<id>`. Restore generates RESTORE event log entries for each service.

The history command should now also show RESTORE events: `<timestamp> RESTORE <service> <version> from snapshot #<id>`.
