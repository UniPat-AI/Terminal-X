#!/bin/bash
set -e
cp /solution/src/*.go /app/
cd /app
go build -o mlreport .
