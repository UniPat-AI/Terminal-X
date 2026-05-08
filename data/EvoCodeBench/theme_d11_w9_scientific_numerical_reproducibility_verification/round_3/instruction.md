/app is the NumeriForge scientific experiment platform. Review `/app/docs/legacy_api.md` for the current interface and `/app/docs/reproducibility_spec.md` for the full reproducibility requirements.

The platform supports seed-based determinism, SHA-256 checksums, integrity verification, tolerance comparison, and environment fingerprinting. However, two issues have been identified:

1. **CSV export correction**: The CSV export format is incomplete. It currently outputs only `label,value` data rows. It should include comment lines at the top with experiment metadata before the header row:
   - `# id: <id>`
   - `# experiment: <experiment_name>`
   - `# timestamp: <timestamp>`
   - `# seed: <seed>` (only if the seed exists in metadata)

   These comment lines must appear before the `label,value` header line.

2. **Audit command**: Add a new `audit` command for single-result reproducibility auditing:

   ```
   numeriforge audit <result_id> --store-dir <dir>
   ```

   The audit command must:
   - Load the stored result by ID
   - First verify checksum integrity of the stored result. If the checksum fails, print `AUDIT_FAIL: <id>` with a reason mentioning checksum and exit 1.
   - Re-execute the experiment using the stored parameters and seed
   - Compare re-executed values against stored values using exact bit-level equality
   - If all values match: print `AUDIT_PASS: <id>` and exit 0
   - If any values diverge: print `AUDIT_FAIL: <id>` followed by per-value divergence details showing `stored=` and `re-executed=` values for each mismatched value, and exit 1

All existing functionality (seed determinism, checksums, verify, tolerance comparison, list, export, compare, environment fingerprinting) must continue to work unchanged.
