#!/bin/bash
set -e

# Copy Go source files to /app
for f in main.go pipeline.go data.go models.go eval.go registry.go lineage.go; do
  cp /solution/$f /app/
done

cd /app
go mod init mlpipe 2>/dev/null || true
go build -o mlpipe ./...
