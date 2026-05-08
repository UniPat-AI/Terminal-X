#!/bin/bash
set -euo pipefail

cp /solution/fixes/internal/schema/compatibility.go /app/internal/schema/compatibility.go
cp /solution/fixes/internal/schema/normalize.go /app/internal/schema/normalize.go
cp /solution/fixes/internal/registry/registry.go /app/internal/registry/registry.go
cp /solution/fixes/internal/server/negotiation.go /app/internal/server/negotiation.go
cp /solution/fixes/schemas/user_v1.json /app/schemas/user_v1.json
cp /solution/fixes/schemas/user_v2.json /app/schemas/user_v2.json
cp /solution/fixes/schemas/user_v3.json /app/schemas/user_v3.json

cd /app
go test ./... > /logs/agent/go-test.txt
cp /app/internal/schema/compatibility.go /logs/agent/compatibility.go
cp /app/internal/schema/normalize.go /logs/agent/normalize.go
cp /app/internal/registry/registry.go /logs/agent/registry.go
