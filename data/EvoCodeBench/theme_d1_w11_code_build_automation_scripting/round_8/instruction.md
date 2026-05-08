# Round 8: Build Targets and Pre/Post Hooks

ForgeKit needs a way to run custom per-package commands beyond just `build` and `test`. Add support for named build targets and lifecycle hooks.

## Custom Targets

Packages can define custom targets in their `package.forge` manifest under a `[targets]` section:

```ini
[targets]
lint = scripts/lint.sh
format = scripts/format.sh
docs = scripts/generate_docs.sh
```

Each target maps a name to a script path (relative to the package directory). The script is executed in the package directory with the standard build environment variables set (`FORGE_ROOT`, `FORGE_CFLAGS`, `FORGE_LDFLAGS`, `FORGE_LIBS`, `FORGE_PROFILE`).

## Running Targets

Add `forge run TARGET [--all|--package NAME] [--profile debug|release]`:

- `forge run lint --all` runs the `lint` target for every package that defines it, in dependency order. Packages that don't define the target are silently skipped.
- `forge run lint --package svc-auth` runs just that package's `lint` target (after ensuring dependencies' targets have run).
- Target scripts receive exit status handling: if a target script exits non-zero, the package is marked as failed and the overall exit status is non-zero.
- Output is labeled per-package: `=== [libbase:lint] ===` followed by the script's stdout/stderr.

## Lifecycle Hooks

Packages can define lifecycle hooks in their manifest under a `[hooks]` section:

```ini
[hooks]
pre_build = scripts/pre_build.sh
post_build = scripts/post_build.sh
pre_test = scripts/pre_test.sh
post_test = scripts/post_test.sh
```

Hook behavior:
- `pre_build` runs before the build step. If it exits non-zero, the build is aborted for that package and treated as a build failure.
- `post_build` runs after a successful build. If it exits non-zero, a warning is logged but the build is still considered successful.
- `pre_test` and `post_test` work the same way around the test step.
- Hooks run with the same environment as the build/test step.
- If a hook script path doesn't exist, it is silently skipped (not an error).
- Hooks are per-package. If a package doesn't define hooks, none run.

## Hook and Target Listing

Add `forge hooks [--package NAME]`:
- Without `--package`: lists all packages and their configured hooks, one line per hook.
- With `--package NAME`: lists hooks for just that package.

Format:
```
libbase      pre_build   scripts/pre_build.sh
svc-auth     post_build  scripts/post_build.sh
svc-auth     pre_test    scripts/pre_test.sh
```

If no hooks are configured, print `No hooks configured.`

Add `forge targets [--package NAME]` with similar format:
```
libbase      lint        scripts/lint.sh
svc-auth     lint        scripts/lint.sh
svc-auth     format      scripts/format.sh
```

If no targets are configured, print `No targets configured.`

## Journal Integration

Target and hook executions should be recorded in the journal with event types:
- `hook_run` for hooks, with `package`, `profile`, and `hook` fields (`hook` is `pre_build`, `post_build`, etc.)
- `target_run` for custom targets, with `package`, `profile`, and `target` fields (`target` is the target name)

## Updated CLI

```
Usage: forge <command> [options]

Commands:
  build [--all|--package NAME|--changed] [-j N] [--profile debug|release]
  test  [--all|--package NAME] [--profile debug|release]
  run   TARGET [--all|--package NAME] [--profile debug|release]
  list
  deps  NAME
  deps  --why NAME NAME
  impact NAME
  cache status [--package NAME] [--profile debug|release]
  journal [--last N] [--package NAME] [--profile PROF] [--builds-only]
  journal clear
  hooks [--package NAME]
  targets [--package NAME]
  report
  config generate ENV
  artifact pack NAME [--profile debug|release]
  clean [--all|--package NAME] [--profile debug|release]
  graph [--reverse NAME]
```
