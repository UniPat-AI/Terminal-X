/app is the NumeriForge scientific experiment platform. Review `/app/docs/legacy_api.md` for the current interface and `/app/docs/reproducibility_spec.md` for the full reproducibility requirements.

Add a summary report command for reproducibility assessment:

**Report Command**

Implement `numeriforge report --store-dir <dir>` that generates a text summary of all experiment results in the store:

- Print a header line: `=== NumeriForge Reproducibility Report ===`
- For each unique experiment name, print:
  - The experiment name and count of results
  - The date range (earliest to latest timestamp)
- Print an environment summary showing the unique environments (OS + arch combinations) across all results
- Print an integrity summary: run `verify` on each result and report the count of OK, FAIL, and NO_CHECKSUM results
- Print a final line: `Report complete: <total> results across <N> experiments`
- Exit 0 on success

If the store is empty, print `No results found.` and exit 0.

All existing functionality must continue to work unchanged.
