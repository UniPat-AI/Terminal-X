#!/bin/bash
set -e

# Copy Go source files to /app/
cp /solution/src/go.mod /app/go.mod
cp /solution/src/main.go /app/main.go
cp /solution/src/types.go /app/types.go
cp /solution/src/config.go /app/config.go
cp /solution/src/auth.go /app/auth.go
cp /solution/src/registry.go /app/registry.go
cp /solution/src/inference.go /app/inference.go
cp /solution/src/handlers.go /app/handlers.go
cp /solution/src/middleware.go /app/middleware.go
cp /solution/src/metrics.go /app/metrics.go
cp /solution/src/webhook.go /app/webhook.go

# Create data directory and default config
mkdir -p /app/data/models
cp /solution/data/config.json /app/data/config.json

# Build
cd /app
go build -o mlops-gateway .
