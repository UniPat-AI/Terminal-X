#!/bin/bash
cd /app
git apply /solution/changes.patch
pip install -e . --no-build-isolation -q
