#!/bin/bash
set -e
echo "=== Oracle Run ==="
mkdir -p /logs/agent
cd /app
echo "Applying patch..."
git apply /mnt_solution/changes.patch
echo "Installing..."
pip install -e . -q 2>&1
echo "Running tests..."
cp /mnt_tests/test.sh /tmp/run_test.sh
cp /mnt_tests/test_*.py /tmp/
# Fix test.sh to use /tmp paths
sed -i 's|/tests/|/tmp/|g' /tmp/run_test.sh
bash /tmp/run_test.sh
