#!/bin/bash
cd /app
git apply /solution/changes.patch
pip install --no-deps -e /app/py-polars/ -q
