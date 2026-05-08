#!/bin/bash
set -euo pipefail

# Oracle: apply the incremental implementation for `ancestors`
# and the `plan --format text` output change.

cd /
patch -p0 < /solution/main.patch

cd /app
go build -o /usr/local/bin/jobforge ./cmd/jobforge
