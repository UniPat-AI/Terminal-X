#!/usr/bin/env bash
# One-command evaluation entry point for Terminal-X.
#
# Usage:
#   ./run.sh <dataset_dir> [model_nickname ...]
#   ./run.sh data/DeepTerminalBench
#   ./run.sh data/DeepTerminalBench Claude-Opus-4.7 GPT-5.5-high
#
# Environment variables (optional):
#   HARBOR_REPO    path to your Harbor checkout (required)
#   MAX_JOBS       parallel tasks per model (default: 20)
#   TASK_TIMEOUT   per-task timeout in seconds (default: 5400)
#
# After completion the leaderboard is printed to console and saved at
# <dataset>/.runs/<timestamp>/leaderboard.tsv

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "${SCRIPT_DIR}"

# ─── API keys ───────────────────────────────────────────────────
# Provide credentials for whichever providers your MODEL_REGISTRY uses.
# (Defaults below are placeholders; set in your shell or .env before calling.)
export MINDRACODE_API_KEY="${MINDRACODE_API_KEY:-}"
export MINDRACODE_API_BASE="${MINDRACODE_API_BASE:-https://api.mindracode.com}"
export QINIU_API_KEY="${QINIU_API_KEY:-}"
export QINIU_API_BASE="${QINIU_API_BASE:-https://api.qnaigc.com}"

if [ $# -lt 1 ]; then
  echo "Usage: $0 <dataset_dir> [model_nickname ...]"
  echo "Example: $0 data/DeepTerminalBench"
  exit 1
fi

bash eval/run_pass1.sh "$@"
