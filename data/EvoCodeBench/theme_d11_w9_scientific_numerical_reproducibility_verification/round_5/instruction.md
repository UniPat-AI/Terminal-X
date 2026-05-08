/app is the NumeriForge scientific experiment platform. Review `/app/docs/legacy_api.md` for the current interface and `/app/docs/reproducibility_spec.md` for the full reproducibility requirements.

The reproducibility spec has been updated with two changes:

**Specification Update (breaking change)**

The `verify` command output format has been revised for clarity. The previous output tokens must be replaced:
- `VERIFIED:` must change to `INTEGRITY_OK:`
- `CORRUPTED:` must change to `INTEGRITY_FAIL:`
- `NO_CHECKSUM:` remains unchanged.
- Exit codes remain the same (0 for OK, 1 for fail, 2 for no checksum).

Update the verify command and all internal code that produces these messages. The audit command's checksum verification should also use the updated terminology in its failure messages (e.g., "integrity check failed" instead of "checksum verification failed").

**Verbose Verify Mode**

Add a `--verbose` flag to the verify command: `numeriforge verify <id> --store-dir <dir> --verbose`
- In verbose mode, after the pass/fail line, also print the stored checksum value and the recomputed checksum value on separate lines:
  - `Stored checksum: <hex>`
  - `Computed checksum: <hex>`
- In non-verbose mode, behavior is unchanged (just the INTEGRITY_OK/INTEGRITY_FAIL line).

All existing functionality must continue to work unchanged except for the verify output format change described above.
