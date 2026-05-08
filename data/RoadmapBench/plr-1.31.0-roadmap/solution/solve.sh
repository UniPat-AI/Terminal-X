#!/bin/bash
cd /app
git apply /solution/changes.patch
# Sync patched Python source to the installed polars location
POLARS_DIR=$(python3 -c "import polars; import os; print(os.path.dirname(polars.__file__))")
cp -r /app/py-polars/polars/* "$POLARS_DIR/"
