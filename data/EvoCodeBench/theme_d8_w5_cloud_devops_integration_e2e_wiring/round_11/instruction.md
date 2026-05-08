Add an audit report command to the pipeline orchestrator. The audit command generates a comprehensive compliance report for an environment, aggregating deployment state, replicas, health, quotas, config, lock status, and recent activity into a single read-only view.

**`pipeline.sh audit <environment>`** — Generate a full audit report for the given environment. The report is entirely read-only: it works on locked environments and does NOT generate any events. Error if the environment doesn't exist: `ERROR: unknown environment '<environment>'`.

The report consists of a header, seven sections, and a footer, printed in this exact order:

```
=== Audit Report: <environment> ===
--- Deployment Summary ---
  <service_name>: <version> (deployed <iso_timestamp>)
--- Replica Summary ---
  <service_name>: <count> replicas
--- Health Summary ---
  <service_name>: <state>
--- Quota Status ---
  <resource>: <limit> (current: <usage>) [OK|EXCEEDED]
--- Config Variables ---
  <key_name>
--- Lock Status ---
  Locked: <reason>
--- Recent Activity ---
  <iso_timestamp> <ACTION> <details>
=== End Audit Report ===
```

Each section is described in detail below.

**Deployment Summary** — Lists all deployed services with their version and deployment timestamp. Services are sorted alphabetically by name. Each line is indented with 2 spaces. Format per service: `  <service_name>: <version> (deployed <iso_timestamp>)` where `<version>` is the full artifact version string (e.g., `api-gateway:1713500000:built`) and `<iso_timestamp>` is the ISO 8601 UTC timestamp of the deployment. If no services are deployed, print a single indented line: `  (no services deployed)`.

**Replica Summary** — Shows the replica count for every deployed service, sorted alphabetically by service name. Each line is indented with 2 spaces. Format: `  <service_name>: <count> replicas`. The count is the explicit replica setting if one exists, otherwise 1 (the default for any deployed service). Only deployed services are listed. If no services are deployed, print: `  (no services deployed)`.

**Health Summary** — Shows the health state for every deployed service, sorted alphabetically by service name. Each line is indented with 2 spaces. Format: `  <service_name>: <state>` where `<state>` is one of `healthy`, `unhealthy`, or `degraded`. If a service has no explicit health state set (or its health state has been reset by a deploy/rollback/promote), the default is `healthy`. Only deployed services are listed. If no services are deployed, print: `  (no services deployed)`.

**Quota Status** — Shows all set quotas with their limits, current usage, and compliance status. Quotas are listed in alphabetical order by resource name. Each line is indented with 2 spaces. Format: `  <resource>: <limit> (current: <usage>) [OK]` if usage is within the limit (usage <= limit), or `  <resource>: <limit> (current: <usage>) [EXCEEDED]` if usage exceeds the limit (usage > limit). Usage for `max_services` is the number of currently deployed services. Usage for `max_total_replicas` is the sum of all deployed service replica counts (default 1 per service if not explicitly scaled). If no quotas are set, print: `  (no quotas set)`.

**Config Variables** — Lists the names of all config variables set for the environment, sorted alphabetically. Each line is indented with 2 spaces. Format: `  <key_name>`. Only key names are shown (values are omitted for security). If no config variables are set, print: `  (no config variables)`.

**Lock Status** — Shows whether the environment is currently locked. Indented with 2 spaces. If locked, print: `  Locked: <reason>`. If unlocked, print: `  Unlocked`.

**Recent Activity** — Shows the last 10 events from the environment's event log, ordered newest first (most recent event at the top). Each line is indented with 2 spaces. Format: `  <iso_timestamp> <ACTION> <details>` — the same display format used by the `history` command. If fewer than 10 events exist, show all of them. If no events exist, print: `  (no events)`.

**`pipeline.sh audit <environment> --section <name>`** — Show only the header, the specified section, and the footer. Valid section names: `deployment`, `replicas`, `health`, `quotas`, `config`, `lock`, `activity`. The mapping is: `deployment` shows the Deployment Summary section, `replicas` shows the Replica Summary section, `health` shows the Health Summary section, `quotas` shows the Quota Status section, `config` shows the Config Variables section, `lock` shows the Lock Status section, `activity` shows the Recent Activity section. Error if section name is not one of the valid names: `ERROR: unknown section '<name>' (valid: deployment, replicas, health, quotas, config, lock, activity)`. Error if environment doesn't exist: `ERROR: unknown environment '<environment>'`. Validation order: environment exists -> valid section name.

Output format with `--section`:
```
=== Audit Report: <environment> ===
--- <Section Title> ---
  <section content>
=== End Audit Report ===
```

**`pipeline.sh audit <environment> --json`** — Output the full report as a single line of valid JSON instead of the human-readable format. The JSON structure is:

```json
{
  "environment": "<environment>",
  "deployment": {
    "<service_name>": {"version": "<version>", "timestamp": "<iso_timestamp>"}
  },
  "replicas": {
    "<service_name>": <count>
  },
  "health": {
    "<service_name>": "<state>"
  },
  "quotas": {
    "<resource>": {"limit": <limit>, "current": <usage>, "status": "OK|EXCEEDED"}
  },
  "config": ["<key1>", "<key2>"],
  "lock": {"locked": true, "reason": "<reason>"},
  "activity": [
    {"timestamp": "<iso_timestamp>", "action": "<ACTION>", "details": "<details>"}
  ]
}
```

Details for each JSON field:
- `environment`: the environment name string.
- `deployment`: an object mapping service names to objects with `version` (string) and `timestamp` (ISO 8601 string). Empty object `{}` if no services deployed. Keys sorted alphabetically.
- `replicas`: an object mapping service names to integer counts. Default 1 for deployed services with no explicit replica setting. Empty object `{}` if no services deployed. Keys sorted alphabetically.
- `health`: an object mapping service names to state strings (`healthy`, `unhealthy`, or `degraded`). Default `healthy` if not explicitly set. Empty object `{}` if no services deployed. Keys sorted alphabetically.
- `quotas`: an object mapping resource names to objects with `limit` (integer), `current` (integer), and `status` (`"OK"` or `"EXCEEDED"`). Empty object `{}` if no quotas set. Keys sorted alphabetically.
- `config`: a JSON array of key name strings, sorted alphabetically. Empty array `[]` if no config variables.
- `lock`: an object with `locked` (boolean) and `reason` (string if locked, `null` if unlocked). When unlocked: `{"locked": false, "reason": null}`.
- `activity`: a JSON array of event objects, each with `timestamp` (ISO 8601 string), `action` (string), and `details` (string). Ordered newest first. Limited to last 10 events. Empty array `[]` if no events. The `details` field contains the remaining display text after the action (the same text shown in `history` output after the action word). If there is no additional detail beyond the action, `details` is an empty string.

The `--json` flag cannot be combined with `--section`. If both are provided: `ERROR: --json and --section cannot be combined`. This check happens after environment and section validation.

**Error handling summary** — Validation order for all audit subcommands: (1) environment exists, (2) section name is valid (if `--section` provided), (3) `--json` and `--section` not combined. Error messages:
- Unknown environment: `ERROR: unknown environment '<environment>'`
- Unknown section: `ERROR: unknown section '<name>' (valid: deployment, replicas, health, quotas, config, lock, activity)`
- Combined flags: `ERROR: --json and --section cannot be combined`

**No events** — The audit command is purely read-only. It does NOT write any events to the environment's event log. It does NOT modify any state files.

**Lock interaction** — The audit command works on locked environments without restriction. It never checks or enforces locks since it performs no mutations.
