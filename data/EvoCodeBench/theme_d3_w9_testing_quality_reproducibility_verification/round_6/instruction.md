The specification has been updated in `/app/docs/spec_v6.md` with a new feature.

**Extension (Section 20)**: Add a `repro-verify export <report.json>` subcommand that exports step-level data from a verification report to CSV format on stdout.

Key integration requirements for the export subcommand:
- The CSV output MUST have a header line: `step_id,status,output_count`.
- One data line per step, in report order: `<id>,<status>,<count>`.
- `output_count` is the number of entries in the step's `outputs` array (0 if missing or null).
- Exit code `0` on success (even with zero steps — just output the header). Exit code `2` for errors (file not found, invalid JSON, missing required fields).
- No quotes around fields, no trailing whitespace.
