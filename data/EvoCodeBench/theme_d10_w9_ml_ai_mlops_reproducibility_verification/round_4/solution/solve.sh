#!/bin/bash
set -e
cd /app
python3 /solution/patch.py
go build -o repro-verify .
echo "Round 4 solution applied successfully"
