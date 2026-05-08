#!/bin/bash

PASS=true

# --- Verify the pipeline file exists ---
if [ ! -f /app/repo/pipeline.py ]; then
    echo "FAIL: Required file /app/repo/pipeline.py not found"
    echo 0 > /logs/verifier/reward.txt
    exit 0
fi

# --- Run the comprehensive test suite ---
echo "Running pipeline tests..."
if ! python3 -m pytest /tests/test_pipeline.py -v 2>&1; then
    echo "FAIL: Pipeline tests failed"
    PASS=false
fi

# --- Final verdict ---
if [ "$PASS" = true ]; then
    echo "All tests passed!"
    echo 1 > /logs/verifier/reward.txt
else
    echo "Some tests failed."
    echo 0 > /logs/verifier/reward.txt
fi
