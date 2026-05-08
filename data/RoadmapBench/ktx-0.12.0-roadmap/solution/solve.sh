#!/bin/bash
cd /app
git apply /solution/changes.patch
go mod download 2>/dev/null || true
go build ./... 2>/dev/null || true
