#!/bin/bash
cd /app
git apply /solution/changes.patch
go build -tags no_glfw ./... 2>/dev/null || true
