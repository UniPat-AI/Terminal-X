#!/bin/bash
cd /app
git apply /solution/changes.patch
pnpm -r build 2>/dev/null || true
