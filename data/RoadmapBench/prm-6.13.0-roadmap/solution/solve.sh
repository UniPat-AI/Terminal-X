#!/bin/bash
cd /app
git apply /solution/changes.patch
pnpm install --no-frozen-lockfile 2>/dev/null || true
pnpm -r build 2>/dev/null || true
