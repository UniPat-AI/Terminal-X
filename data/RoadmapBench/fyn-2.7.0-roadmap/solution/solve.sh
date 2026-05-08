#!/bin/bash
cd /app
git apply /solution/changes.patch
go mod vendor
go build -tags "ci,no_glfw,migrated_fynedo" ./... 2>/dev/null || true
