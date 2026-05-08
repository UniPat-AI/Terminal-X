# mlforge - ML Model Artifact Forensics Engine

## Overview

`mlforge` is a command-line tool for forensic analysis of machine learning model artifacts. Given a directory of evidence (model checkpoints, training log shards, configuration files), mlforge reconstructs training timelines, detects anomalies, verifies artifact integrity, builds model lineage graphs, and produces evidence-backed forensic reports.

## CLI Interface

The binary is built as `mlforge` and placed at `/app/mlforge` (or on `$PATH` after `go install`).

```
mlforge <command> <evidence-dir> [flags]
```

### Commands

| Command | Description |
|---------|-------------|
| `ingest` | Scan evidence directory, index all artifacts, print summary to stdout |
| `timeline` | Reconstruct unified training timeline from log shards |
| `verify` | Verify integrity of all checkpoint files |
| `detect` | Run anomaly detection across all evidence |
| `lineage` | Build and output model lineage DAG |
| `query` | Query the unified timeline with filter expressions |
| `report` | Generate full forensic report combining all analyses |

### Global Flags

| Flag | Type | Default | Description |
|------|------|---------|-------------|
| `--format` | string | `json` | Output format: `json` or `text` |
| `--verbose` | bool | false | Enable verbose diagnostic output to stderr |

### Command-Specific Behavior

#### `ingest`

Scan `<evidence-dir>` recursively for:
- `.mlck` files (model checkpoints)
- `.jsonl` files (training log shards)
- `.json` files matching `config_*.json` (training configurations)

Output (JSON to stdout): see `/app/docs/output_schema.md` section "Ingest Output".

If the evidence directory does not exist or contains no recognizable artifacts, exit with code 1 and print an error to stderr.

#### `timeline`

Parse all `.jsonl` log shards in `<evidence-dir>`, merge entries into a unified timeline.

**Merge Rules** (detailed in `/app/docs/analysis_rules.md` section "Timeline Reconstruction"):
- Entries are identified by `(epoch, step)` tuple
- When multiple shards contain the same `(epoch, step)`, apply conflict resolution
- Gaps in the step sequence are detected and reported

Output (JSON to stdout): see `/app/docs/output_schema.md` section "Timeline Output".

#### `verify`

For each `.mlck` file in `<evidence-dir>`:
1. Parse the file according to the MLCK format (see `/app/docs/formats.md`)
2. Validate the header checksum
3. Validate each tensor's SHA-256 data checksum
4. If the file is signed (Flags bit 0), validate the HMAC-SHA256 signature
5. Validate provenance fields are well-formed

Output (JSON to stdout): see `/app/docs/output_schema.md` section "Verify Output".

#### `detect`

Run all anomaly detection rules (defined in `/app/docs/analysis_rules.md`) across the evidence:
- Timeline-based anomalies (from log shards)
- Checkpoint integrity anomalies (from .mlck files)
- Cross-artifact anomalies (correlating checkpoints with logs)

Output (JSON to stdout): see `/app/docs/output_schema.md` section "Detect Output".

#### `lineage`

Build a directed acyclic graph of model checkpoint relationships using the `parent_hash` field from each checkpoint's provenance section.

**Rules**:
- Each checkpoint is a node identified by its SHA-256 file hash
- An edge `A -> B` exists if B's `parent_hash` matches A's file hash
- Root nodes have empty `parent_hash`
- Orphan nodes reference a parent not present in the evidence set
- If a cycle is detected, report it as an anomaly (the graph should be a DAG)

Output (JSON to stdout): see `/app/docs/output_schema.md` section "Lineage Output".

#### `query`

```
mlforge query <evidence-dir> "<expression>"
```

Filter the unified timeline using the query expression language defined in `/app/docs/analysis_rules.md` section "Query Language".

Output (JSON to stdout): list of matching timeline entries.

#### `report`

Generate a comprehensive forensic report by running all analyses (ingest, timeline, verify, detect, lineage) and combining results.

Output (JSON to stdout): see `/app/docs/output_schema.md` section "Report Output".

## Exit Codes

| Code | Meaning |
|------|---------|
| 0 | Success |
| 1 | Input error (missing directory, no artifacts, invalid arguments) |
| 2 | Parse error (corrupt or unreadable artifact) |

When a parse error occurs for individual artifacts within a batch operation (e.g., one corrupt checkpoint among several), the tool should continue processing remaining artifacts, report the error in the output, and exit with code 0. Exit code 2 is only for cases where the error prevents any meaningful output.

## Build

```bash
cd /app && go build -o mlforge ./cmd/mlforge
```

## Cross-References

- Binary formats: `/app/docs/formats.md`
- Detection algorithms and query language: `/app/docs/analysis_rules.md`
- JSON output schemas: `/app/docs/output_schema.md`
