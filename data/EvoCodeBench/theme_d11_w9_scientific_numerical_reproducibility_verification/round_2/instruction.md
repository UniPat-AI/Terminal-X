/app is the NumeriForge scientific experiment platform. Review `/app/docs/legacy_api.md` for the current interface and `/app/docs/reproducibility_spec.md` for the full reproducibility requirements.

The platform now supports seed-based determinism, SHA-256 checksums, integrity verification, and tolerance comparison. However, experiment results do not yet record any information about the execution environment, making it impossible to trace which machine, OS, or runtime version produced a given result.

Extend the platform with environment fingerprinting:

- Every experiment run must capture the execution environment and store it in the result's metadata map before saving. Add the following four metadata keys:
  - `env_go_version`: the Go runtime version string (from `runtime.Version()`)
  - `env_os`: the operating system (from `runtime.GOOS`)
  - `env_arch`: the CPU architecture (from `runtime.GOARCH`)
  - `env_hostname`: the machine hostname (from `os.Hostname()`)
- These four fields must be injected into the result's Metadata map in the `cmdRun` function, after the experiment executes but before the result is saved to storage.
- The JSON export (`export --format json`) must include a top-level `environment` object that aggregates these fields with keys `go_version`, `os`, `arch`, and `hostname`.
- All existing functionality (seed determinism, checksums, verify, tolerance comparison, list, export, compare) must continue to work unchanged.
