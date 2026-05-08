#!/bin/bash
cd /app
git apply /solution/changes.patch
go build ./... 2>/dev/null || true
