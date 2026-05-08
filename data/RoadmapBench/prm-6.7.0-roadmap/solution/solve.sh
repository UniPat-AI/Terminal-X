#!/bin/bash
cd /app
git apply /solution/changes.patch
pnpm install --no-frozen-lockfile 2>/dev/null || true
pnpm --filter @prisma/debug run dev 2>/dev/null || true
pnpm --filter @prisma/driver-adapter-utils run dev 2>/dev/null || true
pnpm --filter @prisma/client-engine-runtime run dev 2>/dev/null || true
if [ -d "packages/adapter-better-sqlite3" ]; then
  pnpm --filter @prisma/adapter-better-sqlite3 run dev 2>/dev/null || true
fi
