#!/bin/bash
# Terminal-Bench Canary String, DO NOT REMOVE:
# terminal-bench-canary-9f2a3c7e

set -e
cd /app

# ─── Copy solution Java files (avoids heredoc issues and Gson dependency) ─────

SOLUTION_DIR="$(dirname "$0")"
SRC_DIR=/app/src/main/java/approval

cp "${SOLUTION_DIR}/java/Types.java" "${SRC_DIR}/Types.java"
cp "${SOLUTION_DIR}/java/ChainRunner.java" "${SRC_DIR}/ChainRunner.java"
cp "${SOLUTION_DIR}/java/ChainLoader.java" "${SRC_DIR}/ChainLoader.java"
cp "${SOLUTION_DIR}/java/Main.java" "${SRC_DIR}/Main.java"
cp "${SOLUTION_DIR}/java/JsonParser.java" "${SRC_DIR}/JsonParser.java"

# ─── Build (no external dependencies needed) ─────────────────────────────────

cd /app/src
rm -rf ../classes
mkdir -p ../classes
javac -d ../classes main/java/approval/*.java

# ─── Run ─────────────────────────────────────────────────────────────────────

mkdir -p /app/output
java -cp "../classes" approval.Main /app/config/expense_chain.json /app/testdata/expense_requests.json /app/output/expense_result.json
java -cp "../classes" approval.Main /app/config/access_chain.json /app/testdata/access_requests.json /app/output/access_result.json

echo "Solution applied successfully."
