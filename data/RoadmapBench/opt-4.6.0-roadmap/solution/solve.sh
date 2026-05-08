#!/bin/bash
cd /app
git apply /solution/changes.patch
PIP_INDEX_URL=https://pypi.tuna.tsinghua.edu.cn/simple PIP_TRUSTED_HOST=pypi.tuna.tsinghua.edu.cn pip install --no-build-isolation -e . -q
