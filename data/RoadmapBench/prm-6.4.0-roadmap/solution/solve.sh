#!/bin/bash
cd /app
git apply /solution/changes.patch
pnpm install 2>/dev/null || true
pnpm -r run dev 2>/dev/null || true
