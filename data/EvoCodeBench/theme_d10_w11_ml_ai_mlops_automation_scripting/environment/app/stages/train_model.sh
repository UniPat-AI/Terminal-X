#!/bin/bash
# Trains a model with given hyperparameters
LR=${LEARNING_RATE:-0.01}
OPT=${OPTIMIZER:-adam}
BS=${BATCH_SIZE:-32}
DROP=${DROPOUT:-0}
mkdir -p models

if [ "$OPT" = "adam" ]; then OPT_VAL=1; else OPT_VAL=0; fi

LOSS=$(awk "BEGIN {printf \"%.4f\", 0.5 - ($OPT_VAL * 0.05) + ($BS / 1000.0) + ($LR * 10) + ($DROP * 0.1)}")
ACC=$(awk "BEGIN {printf \"%.4f\", 0.8 + ($OPT_VAL * 0.03) - ($BS / 2000.0) - ($LR * 5) - ($DROP * 0.05)}")

echo "model_${LR}_${OPT}_${BS}" > models/checkpoint.bin
echo "{\"metric\": \"train_loss\", \"value\": ${LOSS}}"
echo "{\"metric\": \"train_accuracy\", \"value\": ${ACC}}"
