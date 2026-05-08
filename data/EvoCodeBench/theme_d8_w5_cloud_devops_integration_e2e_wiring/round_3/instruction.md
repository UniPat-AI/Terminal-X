Migrate the pipeline orchestrator to semantic versioning. Each service in the manifest must now include a `version` field in `N.N.N` format (three dot-separated non-negative integers). Add the following initial versions to the manifest:

| Service | Version |
|---------|---------|
| api-gateway | 2.1.0 |
| user-service | 1.3.0 |
| order-service | 1.0.0 |
| notification-service | 0.8.0 |
| analytics-service | 1.9.0 |

This migration changes the build artifact format and version comparison logic across multiple commands.

**Changes to `validate`** — Additionally validate that every service has a `version` field matching the pattern `N.N.N` (three dot-separated non-negative integers). Missing or malformed version is a validation error.

**Changes to `build`** — Build artifact format changes from `<name>:<timestamp>:built` to `<name>:<version>+build.<timestamp>`, where `<version>` is the service's version from the manifest. Example: `api-gateway:2.1.0+build.1713500000`.

**Changes to `diff`** — Version comparison now uses semver-first logic:
1. Extract the semver portion (between the first colon and `+build.`) and the build timestamp (after `+build.`) from each version string.
2. Compare semver components numerically: major, then minor, then patch. Higher semver = newer.
3. If semver is identical, use build timestamp as tiebreaker (higher = newer).
4. If both semver and timestamp are identical, versions are the same.

Comparison must be numeric, not lexicographic: `1.10.0` is newer than `1.9.0`.

The output format remains: `DIFFERS: <service> <v1> vs <v2> (<envX> newer)`.

**Changes to `promote`** — Add downgrade conflict detection and a `--force` flag. When promoting, extract the semver portion from both source and target version strings. If the target environment already has a strictly higher semver for a service, this is a downgrade conflict:

- Without `--force`: print `CONFLICT: <service> -> <target>: downgrade (<source_semver> < <target_semver>)` and do not promote that service.
- With `--force`: override the conflict, promote the service, and print `PROMOTE <service> -> <target> OK (forced)`.
- The summary line changes to: `Promoted N, skipped M, conflicts C` where C is the number of services blocked by conflicts. When `--force` is used, forced overrides count as promotions (not conflicts), so C is zero.
- Conflict-blocked services do NOT generate event log entries. Forced promotions DO generate PROMOTE events.
- In dry-run mode, conflicts show as `  Would conflict <service> (downgrade)` regardless of whether `--force` is specified.

**Changes to `history`** — Forced promotion events include a `(forced)` suffix: `<timestamp> PROMOTE <service> <version> from <source-env> (forced)`.

**New command: `pipeline.sh bump <service> <major|minor|patch>`** — Bump a service's version in the manifest file. The version change is written back to the manifest and affects subsequent `build` commands.

- `major`: increment major version, reset minor and patch to 0 (e.g., `1.3.0` → `2.0.0`)
- `minor`: increment minor version, reset patch to 0 (e.g., `1.3.0` → `1.4.0`)
- `patch`: increment patch version (e.g., `1.3.0` → `1.3.1`)
- Print `BUMP <service> <old_version> -> <new_version>`
- Error if the service does not exist.
