#!/bin/bash
set -euo pipefail

cd /app

# Round 4: Batch audit + environment mismatch warnings
# Copy modified source files from solution directory
cp /solution/engine_engine.go    engine/engine.go
cp /solution/engine_montecarlo.go engine/montecarlo.go
cp /solution/engine_matrix.go    engine/matrix.go
cp /solution/engine_ode.go       engine/ode.go
cp /solution/engine_stats.go     engine/stats.go
cp /solution/storage_storage.go  storage/storage.go
cp /solution/compare_compare.go  compare/compare.go
cp /solution/main_updated.go     main.go

# Rebuild
go build -o numeriforge .

echo "NumeriForge batch audit and environment mismatch migration complete."
