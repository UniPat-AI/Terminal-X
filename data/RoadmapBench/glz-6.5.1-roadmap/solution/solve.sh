#!/bin/bash
cd /app
git apply /solution/changes.patch
cmake -S . -B build -DCMAKE_BUILD_TYPE=Debug -Dglaze_DEVELOPER_MODE=ON -DCMAKE_CXX_STANDARD=23 2>&1 | tail -5
