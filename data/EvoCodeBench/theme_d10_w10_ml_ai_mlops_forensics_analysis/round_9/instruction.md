Update `/app/docs/output_schema.md`, `/app/docs/spec.md`, and the implementation so every command's JSON output includes execution metadata. The existing docs may not contain this metadata contract yet, so use the structure below.

Every JSON command output must include a top-level `"metadata"` object:

```json
{
  "metadata": {
    "tool": "mlforge",
    "version": "1.0",
    "command": "detect",
    "evidence_dir": "/tmp/test_evidence",
    "timestamp": "2024-01-15T10:30:00Z"
  }
}
```

Field requirements:

- `tool`: always `"mlforge"`.
- `version`: always `"1.0"`.
- `command`: the subcommand name, such as `"ingest"`, `"timeline"`, `"verify"`, `"detect"`, `"lineage"`, `"query"`, `"diff"`, or `"report"`.
- `evidence_dir`: the evidence directory path passed to the command.
- `timestamp`: the command execution time as an ISO 8601 / RFC3339 UTC timestamp.

This applies to JSON output for all commands: `ingest`, `timeline`, `verify`, `detect`, `lineage`, `query`, `diff`, and `report`.

Do not wrap or move the existing output fields. Add `metadata` as another top-level field alongside the existing fields such as `status`, `summary`, `entries`, `anomalies`, or `version`.

`detect --format csv` remains CSV-only: do not add a JSON metadata object to CSV output, and keep the CSV header as the first line.

For the `report` command, the report output itself must include top-level metadata with `command: "report"`. The nested report sections (`ingest`, `timeline`, `verify`, `detect`, `lineage`) do not need their own metadata objects.

No other output changes are required.
