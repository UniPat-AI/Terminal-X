# Round 6: Build Event Journal and Timing

We need observability into the build process. Add a structured event journal that records every build action with timing information.

## Event Journal

Every `forge build` invocation writes JSON events to `.forge_journal/events.jsonl` (one JSON object per line, append-only). Each event has the following fields:

```json
{
  "timestamp": "2024-01-15T10:30:45Z",
  "event": "build_start|build_complete|build_skip|build_fail",
  "package": "libbase",
  "profile": "release",
  "duration_ms": 1234,
  "cache_hit": true,
  "trigger": "source_changed|dep_changed|manual|no_cache"
}
```

Field semantics:
- `timestamp`: ISO 8601 format (output of `date -u +%Y-%m-%dT%H:%M:%SZ`)
- `event`: one of `build_start`, `build_complete`, `build_skip`, `build_fail`
- `package`: package name
- `profile`: build profile used
- `duration_ms`: milliseconds elapsed (0 for `build_skip` and `build_start`)
- `cache_hit`: `true` for `build_skip`, `false` for `build_start`/`build_complete`/`build_fail`
- `trigger`: why this build action was initiated. For actual builds, use the first matching reason in this priority order: `no_cache` if no cache entry exists, `source_changed` if the package's own source changed, `dep_changed` if a dependency changed, and `manual` for an explicit rebuild that is not otherwise stale. For `build_skip` events, use `manual`; the cache hit itself is represented by `cache_hit: true`.

For each package processed during a build:
- If cache is valid: emit a single `build_skip` event
- If cache is invalid: emit `build_start` at the beginning, then `build_complete` or `build_fail` at the end (with `duration_ms` measuring the actual build time)

## Journal Query Command

Add `forge journal` which reads and displays recent events from the journal:

```
$ forge journal
2024-01-15T10:30:45Z  build_skip     libbase          release  (cached)
2024-01-15T10:30:45Z  build_complete libcrypto        release  342ms
2024-01-15T10:30:46Z  build_complete libstore         release  289ms
...
```

Formatting: columns are timestamp, event type, package name (left-padded to 16 chars), profile, and detail (duration or "cached").

Options:
- `forge journal --last N` -- show only the N most recent events (default: 50)
- `forge journal --package NAME` -- filter to events for the named package
- `forge journal --profile PROF` -- filter to events for the named profile
- `forge journal --builds-only` -- only show `build_complete` and `build_fail` events (exclude start/skip)

If the journal file doesn't exist, print `No build events recorded.`

## Journal File Handling

- The journal directory `.forge_journal/` is created automatically on first build.
- `forge clean --all` does NOT clear the journal (it's an audit trail).
- Add `forge journal clear` to explicitly truncate the journal.
- Parallel builds must not corrupt the journal -- use file locking (`flock`) when appending events.

## Build Timing in Report

Update `forge report` to include a "Last Build" column showing the duration of the most recent build for each package (read from the journal). If no journal entry exists, show `-`.

## Updated CLI

```
Usage: forge <command> [options]

Commands:
  build [--all|--package NAME|--changed] [-j N] [--profile debug|release]
  test  [--all|--package NAME] [--profile debug|release]
  list
  deps  NAME
  deps  --why NAME NAME
  impact NAME
  cache status [--package NAME] [--profile debug|release]
  journal [--last N] [--package NAME] [--profile PROF] [--builds-only]
  journal clear
  report
  config generate ENV
  artifact pack NAME [--profile debug|release]
  clean [--all|--package NAME] [--profile debug|release]
  graph [--reverse NAME]
```
