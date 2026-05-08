#!/bin/bash
cd /app
git apply /solution/changes.patch
pip install "thinc>=8.1.0,<8.2.0" -q
pip install --no-build-isolation -e . -q
