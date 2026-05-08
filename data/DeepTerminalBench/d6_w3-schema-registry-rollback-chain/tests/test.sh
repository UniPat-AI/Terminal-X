#!/bin/bash
set -euo pipefail

PASS=true

cp /tests/schema_behavior_test.go /app/internal/schema/schema_behavior_test.go
cp /tests/registry_behavior_test.go /app/internal/registry/registry_behavior_test.go
cp /tests/cli_behavior_test.go /app/cmd/registryctl/cli_behavior_test.go

cd /app
if ! go test ./... -count=1; then
  PASS=false
fi

if [ "$PASS" = true ]; then
  echo 1 > /logs/verifier/reward.txt
else
  echo 0 > /logs/verifier/reward.txt
fi
