#!/bin/bash
# Evaluates the trained model
mkdir -p reports
if [ ! -f "models/checkpoint.bin" ]; then
    echo "ERROR: No model checkpoint found" >&2
    exit 1
fi

MODEL_INFO=$(cat models/checkpoint.bin)
LR=$(echo "$MODEL_INFO" | cut -d_ -f2)
OPT=$(echo "$MODEL_INFO" | cut -d_ -f3)
BS=$(echo "$MODEL_INFO" | cut -d_ -f4)
if [ "$OPT" = "adam" ]; then OPT_VAL=1; else OPT_VAL=0; fi

EVAL_ACC=$(awk "BEGIN {printf \"%.4f\", 0.82 + ($OPT_VAL * 0.06) - ($BS / 5000.0) - ($LR * 2)}")
EVAL_F1=$(awk "BEGIN {printf \"%.4f\", 0.78 + ($OPT_VAL * 0.05) - ($BS / 6000.0) - ($LR * 1.5)}")
EVAL_LOSS=$(awk "BEGIN {printf \"%.4f\", 0.3 - ($OPT_VAL * 0.04) + ($BS / 3000.0) + ($LR * 5)}")

echo "{\"eval_accuracy\": ${EVAL_ACC}, \"eval_f1\": ${EVAL_F1}}" > reports/evaluation.json
echo "{\"metric\": \"eval_accuracy\", \"value\": ${EVAL_ACC}}"
echo "{\"metric\": \"eval_f1\", \"value\": ${EVAL_F1}}"
echo "{\"metric\": \"eval_loss\", \"value\": ${EVAL_LOSS}}"
