#!/bin/bash
cd /app
git apply /solution/changes.patch
# Editable install is already in place from Dockerfile; source changes take effect immediately
