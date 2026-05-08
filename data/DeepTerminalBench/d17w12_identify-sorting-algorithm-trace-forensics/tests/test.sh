#!/bin/bash
# Terminal-Bench Canary String, DO NOT REMOVE: terminal-bench-canary
set -e

mkdir -p /logs/verifier

cd /app
if python3 -m pytest /tests/test_outputs.py -v --tb=short 2>&1; then
    echo "1" > /logs/verifier/reward.txt
else
    echo "0" > /logs/verifier/reward.txt
fi

exit 0
