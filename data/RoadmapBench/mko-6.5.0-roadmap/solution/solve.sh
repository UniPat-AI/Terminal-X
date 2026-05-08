#!/bin/bash
cd /app
git apply /solution/changes.patch
# Rebuild after applying patch
yarn build 2>/dev/null || true
