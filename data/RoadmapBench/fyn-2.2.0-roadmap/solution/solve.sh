#!/bin/bash
cd /app
git apply /solution/changes.patch
go build -tags ci ./... 2>/dev/null || true
