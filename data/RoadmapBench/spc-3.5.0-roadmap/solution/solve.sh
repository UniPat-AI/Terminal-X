#!/bin/bash
cd /app
git apply /solution/changes.patch
pip install --no-build-isolation -e . -q
