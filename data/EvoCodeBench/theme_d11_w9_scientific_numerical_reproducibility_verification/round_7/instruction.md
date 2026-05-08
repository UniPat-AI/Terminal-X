/app is the NumeriForge scientific experiment platform. Review `/app/docs/legacy_api.md` for the current interface and `/app/docs/reproducibility_spec.md` for the full reproducibility requirements.

Two changes are needed:

**Bug Fix (correction)**

The batch audit command (`audit --all`) currently crashes or produces incorrect results when it encounters a stored result that has no seed in its parameters or metadata. Deterministic ODE experiments without noise and without a seed parameter are an example of this. The audit cannot meaningfully re-execute these experiments because the result depends on the global random state at the time of execution.

Fix the batch audit to gracefully handle seedless results:
- When auditing a result that has no seed parameter and no seed in metadata, print `AUDIT_SKIP: <id> (no seed)` instead of crashing or reporting a false failure.
- Skipped results should not count as failures in the summary. The summary should show: `Audit Summary: <N> passed, <M> failed, <S> skipped out of <total> total`
- Batch audit should exit 0 if there are no failures (skips are OK).

**Markdown Export**

Add `--format markdown` to the export command:
- Output the result as a Markdown document with:
  - A heading: `# <experiment_name> (<id>)`
  - A metadata section showing timestamp, seed, and environment info
  - A table with columns `| Label | Value |` showing all result values
- The table must use standard Markdown table syntax with a header separator row (`|---|---|`).

All existing functionality must continue to work unchanged.
