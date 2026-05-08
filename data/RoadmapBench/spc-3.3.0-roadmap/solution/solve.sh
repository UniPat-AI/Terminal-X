#!/bin/bash
cd /app
git apply /solution/changes.patch
pip install --no-build-isolation -e . -q -i https://pypi.tuna.tsinghua.edu.cn/simple --trusted-host pypi.tuna.tsinghua.edu.cn
