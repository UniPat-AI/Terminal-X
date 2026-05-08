#!/bin/bash
set -e
cp /solution/src/*.go /app/
cp /solution/docs/*.md /app/docs/ 2>/dev/null || true
cd /app
go build -o mlreport .
