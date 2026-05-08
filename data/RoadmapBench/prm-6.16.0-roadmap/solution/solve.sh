#!/bin/bash
cd /app
git apply /solution/changes.patch
# Anonymize span prefix to match instruction
sed -i 's/prisma:engine:/runtime:engine:/g' /app/packages/query-plan-executor/src/tracing/span.ts
