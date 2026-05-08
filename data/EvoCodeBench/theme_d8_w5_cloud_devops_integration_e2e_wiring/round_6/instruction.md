Add per-environment configuration variable management to the pipeline orchestrator. Config variables are key-value pairs stored per environment that can be set, queried, listed, and compared.

**`pipeline.sh config set <environment> <KEY> <VALUE>`** — Set a configuration variable for an environment. Keys are case-sensitive strings (alphanumeric and underscores only). Values are arbitrary strings. Output: `CONFIG <env>: <KEY>=<VALUE>`. Setting an existing key updates its value (idempotent). Error if environment doesn't exist: `ERROR: unknown environment '<env>'`.

**`pipeline.sh config get <environment> <KEY>`** — Get the value of a single config variable. Output: just the value on a single line. Error if key not found: `ERROR: key '<KEY>' not found in <env>`. Error if environment doesn't exist: `ERROR: unknown environment '<env>'`.

**`pipeline.sh config list <environment>`** — List all config variables for an environment, sorted alphabetically by key. Each line: `<KEY>=<VALUE>`. Print nothing if no variables are set. Error if environment doesn't exist: `ERROR: unknown environment '<env>'`.

**`pipeline.sh config diff <env1> <env2>`** — Compare configuration between two environments. Output lines sorted alphabetically by key:
- Keys only in env1: `+ <KEY>=<VALUE> (only in <env1>)`
- Keys only in env2: `- <KEY>=<VALUE> (only in <env2>)`
- Keys in both with different values: `~ <KEY>: <env1_value> -> <env2_value>`
- Keys in both with same values are NOT shown (silent agreement)

If both environments have identical configs (or both empty), print nothing. Error if either environment doesn't exist.

**`pipeline.sh config delete <environment> <KEY>`** — Delete a configuration variable. Output: `CONFIG <env>: deleted <KEY>`. Error if key doesn't exist: `ERROR: key '<KEY>' not found in <env>`. Error if environment doesn't exist: `ERROR: unknown environment '<env>'`.

**`pipeline.sh config export <environment>`** — Export all config variables as a JSON object to stdout. Output is a single line of valid JSON (e.g. `{"DB_HOST":"localhost","DB_PORT":"5432"}`). Keys are sorted alphabetically in the output. If no config variables are set, output `{}`. Error if environment doesn't exist: `ERROR: unknown environment '<env>'`.

**`pipeline.sh config import <environment>`** — Import config variables from JSON provided on stdin. The JSON must be an object with string keys and string values. Each key-value pair is merged into the environment's config (existing keys are updated, new keys are added). Output one `CONFIG <env>: <KEY>=<VALUE>` line per key imported, sorted alphabetically by key. Key validation is applied to every key in the import — if any key is invalid, reject the entire import with `ERROR: invalid key '<KEY>'` (check all keys before writing any). Lock enforcement applies (mutates state). Each imported key generates a CONFIG_SET event in the history.

**Key validation** — Keys passed to `config set`, `config delete`, and `config import` must match the pattern `^[A-Za-z_][A-Za-z0-9_]*$` (start with letter or underscore, then letters/digits/underscores). Reject invalid keys with: `ERROR: invalid key '<KEY>'`. This validation is applied before any other checks (including lock checks).

**Lock enforcement** — `config set`, `config delete`, and `config import` are blocked on locked environments (they mutate state). The error must match the standard lock format: `ERROR: <env> is locked (<reason>)`. Commands `config get`, `config list`, `config diff`, and `config export` work on locked environments (read-only).

**History integration** — Each `config set` operation writes a CONFIG_SET event, and each `config delete` operation writes a CONFIG_DELETE event to the environment's event log:
- CONFIG_SET event: `{"timestamp": <unix>, "iso_timestamp": "<ISO8601>", "action": "CONFIG_SET", "service": "-", "version": "-", "key": "<KEY>", "value": "<VALUE>"}`
- CONFIG_DELETE event: `{"timestamp": <unix>, "iso_timestamp": "<ISO8601>", "action": "CONFIG_DELETE", "service": "-", "version": "-", "key": "<KEY>"}`
- History display for set: `<iso_timestamp> CONFIG_SET <KEY>=<VALUE>`
- History display for delete: `<iso_timestamp> CONFIG_DELETE <KEY>`

**Status integration** — The `status <environment>` detail view must show config count after lock status (if any) and before service listings: `Config: <N> variables`. Omit this line entirely if no config variables are set for the environment.

Config state is stored in `/app/.pipeline/config/<environment>.json` and persists across command invocations.
