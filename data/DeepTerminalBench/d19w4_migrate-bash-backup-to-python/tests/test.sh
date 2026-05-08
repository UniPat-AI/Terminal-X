#!/bin/bash
# terminal-bench-canary DO NOT REMOVE
set -e

cd /app
mkdir -p /logs/verifier /app/output

# NOTE: Harbor has already run the oracle solution
python3 -m pytest /tests/test_outputs.py -v --tb=short 2>&1 | tee /logs/test_output.txt
TEST_EXIT_CODE=${PIPESTATUS[0]}

if [ $TEST_EXIT_CODE -eq 0 ]; then
    echo "1" > /logs/verifier/reward.txt
else
    echo "0" > /logs/verifier/reward.txt
fi

exit 0
