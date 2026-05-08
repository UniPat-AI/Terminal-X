The TOML parsing is fragile. Dotted keys at root level (`experiment.name = "test"` without a `[experiment]` header) don't resolve — the field just vanishes. Inline comments after values (`name = "test" # comment`) bleed into the parsed value. Fix both.

Error reporting is inconsistent across commands. `verify-checkpoint` and `validate-manifest` already have command-specific JSON failure payloads for invalid checkpoint or manifest content; keep those existing payloads unchanged. For usage errors, unreadable inputs, invalid arguments, and the commands that currently dump plain text to stderr (`compare-outputs`, `merge-checkpoints`, and `drift-analysis`), every command should output `{"error": "<message>"}` on stdout with exit code 1. Same for the top-level handler — no arguments or an unknown subcommand should produce a JSON error too.

All existing correct outputs must stay identical.
