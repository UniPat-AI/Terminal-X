#!/bin/bash
cd /app
git apply /solution/changes.patch
yarn build 2>/dev/null || true
