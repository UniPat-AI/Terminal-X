# mlforge Project

ML Model Artifact Forensics Engine — a Go CLI tool for forensic analysis of machine learning model artifacts.

## Quick Start

```bash
cd /app && go build -o mlforge ./cmd/mlforge
./mlforge report /path/to/evidence --format json
```

## Documentation

- [System Specification](docs/spec.md) — CLI commands and behavior
- [File Formats](docs/formats.md) — MLCK binary format, log shard format, config format
- [Analysis Rules](docs/analysis_rules.md) — Anomaly detection algorithms and query language
- [Output Schemas](docs/output_schema.md) — JSON output structure for each command

## Development Guidelines

- Follow standard Go project layout
- Use `go vet` and `go build` to verify code
- All exported functions should have meaningful names
- Error messages should be descriptive
