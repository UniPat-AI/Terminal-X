#!/bin/bash
cd /app
git apply /solution/changes.patch
# Re-install to pick up changed workspace dependencies
pnpm install --no-frozen-lockfile 2>/dev/null || true
# Rebuild workspace packages
pnpm -r run dev 2>/dev/null || true
