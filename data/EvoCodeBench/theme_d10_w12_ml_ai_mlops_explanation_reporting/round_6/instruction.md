The specification has been updated to v6 (`/app/docs/spec_v6.md`). The changes from v5 include:

1. **Bootstrap default change (conflict with v2-v5)**: The `--bootstrap` flag for the `evaluate` command now defaults to `0` instead of `1000`. This means confidence intervals are no longer computed by default. To enable CI computation, you must explicitly pass `--bootstrap N` where `N > 0`. This is a breaking change from v2-v5 where CIs were computed by default with 1000 iterations.

2. **`--split` flag for `compare` command (extension)**: A new `--split` flag has been added to the `compare` command. It accepts a comma-separated list of split names. When specified, only those splits are compared, and the validation is relaxed: only the specified splits need to exist in both baseline and candidate manifests (other splits can differ). When `--split` is not specified, the existing behavior is preserved: all splits must match exactly. If a specified split does not exist in either baseline or candidate, the tool exits with code 2.

Update the implementation to match the new specification. All existing functionality from v1/v2/v3/v4/v5 must continue to work unchanged (except where explicitly overridden by the conflict).
