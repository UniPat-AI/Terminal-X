/app is the NumeriForge scientific experiment platform. Review `/app/docs/legacy_api.md` to understand the current interface, and `/app/docs/reproducibility_spec.md` for the full reproducibility requirements.

The platform currently has no reproducibility guarantees — all stochastic experiments use a shared global random source seeded at startup, results lack integrity checksums, the comparison framework only supports exact float equality, and the verify command is a stub.

Bring the platform up to the reproducibility spec:

- All experiment backends must honor a `--seed` parameter for deterministic results. Each invocation must use its own local random state, not the global one.
- Stored results must include SHA-256 checksums computed over the canonical value representation defined in the spec.
- The `verify` command must check result integrity against stored checksums.
- The `tolerance` comparison mode must be fully implemented per the spec's comparison rules (zero handling, absolute and relative tolerance).
- The seed used (whether provided or auto-generated) must appear in result metadata.

Existing functionality — experiment execution, storage, listing, export, and exact comparison — must continue to work unchanged.
