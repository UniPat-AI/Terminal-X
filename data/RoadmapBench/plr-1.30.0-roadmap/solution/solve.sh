#!/bin/bash
cd /app
git apply /solution/changes.patch
# Copy patched Python files to the installed polars package
POLARS_PATH=$(python3 -c "import polars; import os; print(os.path.dirname(polars.__file__))")
cp -r /app/py-polars/polars/* "$POLARS_PATH/"
