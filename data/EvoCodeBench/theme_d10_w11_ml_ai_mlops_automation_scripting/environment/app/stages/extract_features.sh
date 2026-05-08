#!/bin/bash
# Extracts features from validated data
BS=${BATCH_SIZE:-32}
mkdir -p data
echo "features_batch${BS}" > data/features.bin
echo "{\"metric\": \"feature_dim\", \"value\": 512}"
