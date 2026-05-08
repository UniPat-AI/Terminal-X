#!/bin/bash
set -euo pipefail

# Oracle: install the initial reference implementation of jobforge.

cp /solution/main.go /app/cmd/jobforge/main.go

cd /app
go build -o /usr/local/bin/jobforge ./cmd/jobforge
