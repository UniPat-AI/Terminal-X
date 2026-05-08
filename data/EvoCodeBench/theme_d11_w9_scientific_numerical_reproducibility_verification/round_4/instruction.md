/app is the NumeriForge scientific experiment platform. Review `/app/docs/legacy_api.md` for the current interface and `/app/docs/reproducibility_spec.md` for the full reproducibility requirements.

The platform now supports seed-based determinism, SHA-256 checksums, integrity verification, tolerance comparison, environment fingerprinting, CSV metadata export, and single-result auditing. Extend the audit system with batch mode and environment awareness:

**Batch Audit Mode**

- Add a batch mode to the audit command: `numeriforge audit --all --store-dir <dir>`
- The batch mode must audit every stored result in the store directory by re-executing each experiment with its stored parameters and seed, then comparing values exactly.
- For each result, print `AUDIT_PASS: <id>` or `AUDIT_FAIL: <id>` with details.
- After processing all results, print a summary line: `Audit Summary: <N> passed, <M> failed out of <total> total`
- If all results pass, exit 0. If any fail, exit 1.

**Environment Mismatch Warning**

- During audit (both single and batch), if the stored result's environment metadata differs from the current execution environment, print a warning line containing `WARNING` and `ENV_MISMATCH` to stderr before proceeding with the audit.
- Compare all four environment fields: `env_go_version`, `env_os`, `env_arch`, `env_hostname`.
- The audit must still proceed normally and report pass/fail based on value comparison regardless of environment mismatch.

All existing functionality must continue to work unchanged.
