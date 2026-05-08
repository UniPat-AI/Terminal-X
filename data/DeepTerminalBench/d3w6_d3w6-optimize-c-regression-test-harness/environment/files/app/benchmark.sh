#!/bin/bash
# benchmark.sh - Validation script for the test harness optimization.
# Checks: time < 15s, memory < 64 MB, all 500 tests pass, results.json valid.

echo "=== Building project ==="
make -C /app clean all || { echo "FAIL: build failed"; exit 1; }

echo ""
echo "=== Running test harness ==="
/app/build/test_harness
RC=$?

if [ $RC -ne 0 ]; then
    echo "FAIL: test_harness exited with code $RC"
    exit 1
fi

RESULTS="/app/build/results.json"
if [ ! -f "$RESULTS" ]; then
    echo "FAIL: $RESULTS not found"
    exit 1
fi

# Parse results with python3 (always available)
python3 -c "
import json, sys

with open('$RESULTS') as f:
    r = json.load(f)

required_keys = ['total', 'passed', 'failed', 'skipped', 'time_seconds',
                 'peak_memory_mb', 'cache_hits', 'cache_misses',
                 'groups_parallel', 'workers_used']
for k in required_keys:
    if k not in r:
        print(f'FAIL: missing key {k} in results.json')
        sys.exit(1)

errors = []
if r['passed'] != 500:
    errors.append(f'passed={r[\"passed\"]} (expected 500)')
if r['failed'] != 0:
    errors.append(f'failed={r[\"failed\"]} (expected 0)')
if r['time_seconds'] >= 15:
    errors.append(f'time_seconds={r[\"time_seconds\"]} (must be < 15)')
if r['peak_memory_mb'] >= 64:
    errors.append(f'peak_memory_mb={r[\"peak_memory_mb\"]} (must be < 64)')

if errors:
    for e in errors:
        print(f'FAIL: {e}')
    sys.exit(1)

print(f'PASS: {r[\"passed\"]}/{r[\"total\"]} tests, {r[\"time_seconds\"]:.1f}s, {r[\"peak_memory_mb\"]:.1f} MB')
print(f'  cache_hits={r[\"cache_hits\"]}, cache_misses={r[\"cache_misses\"]}, workers={r[\"workers_used\"]}')
"

echo ""
echo "=== Benchmark PASSED ==="
exit 0
