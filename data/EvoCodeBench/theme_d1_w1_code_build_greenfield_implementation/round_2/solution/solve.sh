#!/bin/bash
set -euo pipefail

# Oracle: apply the incremental implementation for `validate` and `list`.

cd /
patch -p0 < /solution/main.patch

cd /app
go build -o /usr/local/bin/jobforge ./cmd/jobforge
