Add pre/post build hooks and fix cache keys.

Targets gain `pre_build` and `post_build` -- each an array of shell commands forming a hook chain. Pre-hooks run in order before the main command; post-hooks run after a successful main command. Hook failure stops the chain and fails the target immediately. All hooks and the main command share the target timeout as one deadline.

Hooks can export variables by printing `BUILDCTL_ENV:KEY=VALUE` to stdout, where KEY must be a valid identifier (`[A-Za-z_][A-Za-z0-9_]*`). Malformed lines are silently ignored. Exports carry forward to subsequent hooks in the same chain. Pre-build exports also feed into the main command's env and override any same-named target `env` entries. Post-build hooks start from the target's base env only -- pre-build exports do **not** carry over.

Fix cache keys: include sorted dependency names and sorted output paths alongside the existing inputs. The full hook arrays are included in the cache key.
