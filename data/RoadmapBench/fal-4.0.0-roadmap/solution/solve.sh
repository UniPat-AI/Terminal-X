#!/bin/bash
cd /app
git apply /solution/changes.patch
pip install -i https://pypi.tuna.tsinghua.edu.cn/simple -e . -q
