Implement the `mlforge` CLI tool as specified in the project documentation.

The complete specification is spread across four documents in `/app/docs/`:

- `spec.md` — System overview, CLI commands, flags, exit codes, and general behavior
- `formats.md` — Binary MLCK checkpoint format, training log shard format (JSONL), and configuration file format
- `analysis_rules.md` — Timeline reconstruction algorithm, all anomaly detection rules with thresholds, and the query filter language grammar
- `output_schema.md` — Exact JSON output structure for every command (`ingest`, `timeline`, `verify`, `detect`, `lineage`, `query`, `report`)

Three packages are already provided as starter code:

- `internal/types/types.go` — Shared type definitions (`TimelineEntry`, `Anomaly`, `TensorInfo`, `Provenance`, `CheckpointFile`). You may extend these types but do not remove existing fields.
- `internal/checkpoint/parser.go` — Full MLCK binary format parser. Exports `Parse(path)` and `ParseAll(dir)`. Use these directly; do not rewrite the parser. The parser handles the complete MLCK format: header validation (FNV-1a checksum), tensor block parsing with SHA-256 verification, metadata section (key-value pairs), and provenance section (git commit, framework, epoch, parent hash, etc.). `CheckpointFile.FileHash` is the SHA-256 hex digest of the entire file. `CheckpointFile.Provenance` contains all provenance fields. `CheckpointFile.HeaderValid` indicates if the header checksum passed. Each `TensorInfo.Valid` indicates if the tensor's SHA-256 matched.
- `internal/logparser/logparser.go` — JSONL training log parser. Exports `ParseAll(dir)` which reads all `.jsonl` files and returns entries with source filename annotations and per-shard summaries. Malformed lines are silently skipped.

A CLI skeleton is provided at `cmd/mlforge/main.go` with argument parsing, JSON output formatting, and stub builder functions (`buildIngest`, `buildTimeline`, `buildVerify`, `buildDetect`, `buildLineage`, `buildQuery`, `buildReport`). Replace each stub with the real implementation. You may add new files or restructure as needed.

You must implement the remaining command logic and wire it up. Build with `go build -o mlforge ./cmd/mlforge` from `/app`. The tool must handle all seven subcommands described in the spec.
