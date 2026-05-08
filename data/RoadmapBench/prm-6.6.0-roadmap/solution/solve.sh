#!/bin/bash
cd /app
git apply /solution/changes.patch
pnpm install --no-frozen-lockfile > /dev/null 2>&1 || true
pnpm --filter @prisma/debug run dev > /dev/null 2>&1 || true
pnpm --filter @prisma/driver-adapter-utils run dev > /dev/null 2>&1 || true
pnpm --filter @prisma/adapter-libsql run dev > /dev/null 2>&1 || true
