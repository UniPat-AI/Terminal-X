#!/bin/bash

PASS=true

# --- Unit & functional tests ---
echo "Running forensic analyzer tests..."
python3 /tests/test_analyzer.py
if [ $? -ne 0 ]; then
    echo "FAIL: Analyzer tests failed"
    PASS=false
fi

# --- Final verdict ---
if [ "$PASS" = true ]; then
    echo "All tests passed."
    echo 1 > /logs/verifier/reward.txt
else
    echo "Some tests failed."
    echo 0 > /logs/verifier/reward.txt
fi
