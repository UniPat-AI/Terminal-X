#!/bin/bash
cd /app
git apply /solution/changes.patch
cmake -B build -DCMAKE_BUILD_TYPE=Release -DCMAKE_CXX_STANDARD=23 2>/dev/null || true
