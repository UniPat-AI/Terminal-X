#!/bin/bash
cd /app
git apply /solution/changes.patch
yarn install 2>/dev/null || true
