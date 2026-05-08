#!/bin/bash
cd /app
git apply /solution/changes.patch
cd library && pnpm build 2>/dev/null || true
