#!/usr/bin/env bash
# Quick happy-pass check: run one task on each model in MODEL_REGISTRY (parallel).
# Useful for verifying API endpoint reachability before launching a full sweep.
#
# Usage:
#   ./eval/happypass.sh <dataset_dir> [model_nickname ...]
#
# Env vars:
#   HARBOR_REPO        path to Harbor checkout (required for single-turn datasets)
#   HAPPYPASS_TASK     name of a single task in dataset_dir (default: first listed)
#   HAPPYPASS_TIMEOUT  per-model timeout in seconds (default: 1200)
#   PARALLEL           max concurrent models (default: 10)

set -euo pipefail
export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8

if [ $# -lt 1 ]; then
  echo "Usage: $0 <dataset_dir> [model_nickname ...]"
  exit 1
fi

TASKS_DIR="$(cd "$1" && pwd)"; shift
HARBOR_REPO="${HARBOR_REPO:-}"
[ -n "${HARBOR_REPO}" ] || { echo "ERROR: Set HARBOR_REPO to your Harbor checkout path." >&2; exit 1; }
HARBOR_REPO="$(cd "${HARBOR_REPO}" && pwd)"
HARBOR_CMD="uv --directory ${HARBOR_REPO} run harbor"
RUN_SCRIPT="$(cd "$(dirname "$0")" && pwd)/run_pass1.sh"

HAPPYPASS_TIMEOUT="${HAPPYPASS_TIMEOUT:-1200}"
PARALLEL="${PARALLEL:-10}"

# Pick first task if not specified
if [ -z "${HAPPYPASS_TASK:-}" ]; then
  HAPPYPASS_TASK="$(find -L "${TASKS_DIR}" -mindepth 1 -maxdepth 1 -type d -exec test -f '{}/instruction.md' \; -print 2>/dev/null | head -1 | xargs -n1 basename)"
fi

TASK_PATH="${TASKS_DIR}/${HAPPYPASS_TASK}"
[ -d "${TASK_PATH}" ] || { echo "ERR: happy-pass task not found: ${TASK_PATH}"; exit 1; }

# ── Provider → env mapping ──────────────────────────────────────────────────
setup_provider_env() {
  local prov="$1"
  case "${prov}" in
    qiniu)
      export OPENAI_API_KEY="${QINIU_API_KEY:-}"
      export OPENAI_API_BASE="${QINIU_API_BASE:-https://api.qnaigc.com}/v1"
      ;;
    mindra)
      export OPENAI_API_KEY="${MINDRACODE_API_KEY:-}"
      export OPENAI_API_BASE="${MINDRACODE_API_BASE:-https://api.mindracode.com}/v1"
      ;;
    sufy)
      export OPENAI_API_KEY="${SUFY_API_KEY:-}"
      export OPENAI_API_BASE="${SUFY_API_BASE:-https://openai.sufy.com/v1}"
      ;;
    openrouter)
      export OPENAI_API_KEY="${OPENROUTER_API_KEY:-}"
      export OPENAI_API_BASE="${OPENROUTER_API_BASE:-https://openrouter.ai/api/v1}"
      ;;
    *)
      echo "WARN: unknown provider '${prov}', assuming OPENAI_API_KEY/OPENAI_API_BASE are pre-set"
      ;;
  esac
}

# ── Parse MODEL_REGISTRY from run_pass1.sh ──────────────────────────────────
mapfile -t REG_LINES < <(awk '
  /^declare -a MODEL_REGISTRY=\(/ { in_reg=1; next }
  in_reg && /^\)/ { in_reg=0 }
  in_reg && /\|/ { gsub(/^[ \t"]+/, ""); gsub(/[ \t"]+$/, ""); print }
' "${RUN_SCRIPT}")

declare -A MODELS=()
declare -a ORDER=()
trim() { local v="$1"; v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"; echo "$v"; }

for line in "${REG_LINES[@]}"; do
  IFS='|' read -r nick prov model kwargs <<< "${line}"
  nick="$(trim "${nick}")"; prov="$(trim "${prov}")"; model="$(trim "${model}")"; kwargs="$(trim "${kwargs}")"
  [ -z "${nick}" ] && continue
  MODELS["${nick}"]="${prov}|${model}|${kwargs}"
  ORDER+=("${nick}")
done

# Targets
declare -a TARGET=()
if [ $# -gt 0 ]; then
  for n in "$@"; do
    [ -z "${MODELS[$n]+x}" ] && { echo "ERR: ${n} not in MODEL_REGISTRY"; exit 1; }
    TARGET+=("${n}")
  done
else
  TARGET=("${ORDER[@]}")
fi

TS="$(date +%Y%m%d_%H%M%S)"
HAPPYPASS_DIR="${TASKS_DIR}/.happypass/${TS}"
mkdir -p "${HAPPYPASS_DIR}"

echo "Happy-pass task: ${HAPPYPASS_TASK}"
echo "Models:     ${#TARGET[@]}  Parallel: ${PARALLEL}  Timeout: ${HAPPYPASS_TIMEOUT}s"
echo "Logs root:  ${HAPPYPASS_DIR}"
echo ""

run_one() {
  local nick="$1"
  IFS='|' read -r prov model kwargs <<< "${MODELS[$nick]}"
  local sub="${model##*/}"
  local out="${HAPPYPASS_DIR}/${nick}"
  mkdir -p "${out}"
  local jobs_dir="${out}/harbor_jobs/${sub}"
  mkdir -p "${jobs_dir}"

  setup_provider_env "${prov}"

  # Parse kwargs into --agent-kwarg flags
  local -a kwarg_args=()
  if [ -n "${kwargs}" ]; then
    IFS=',' read -ra kv_pairs <<< "${kwargs}"
    for kv in "${kv_pairs[@]}"; do
      kv="$(trim "${kv}")"
      [ -n "${kv}" ] && kwarg_args+=(--agent-kwarg "${kv}")
    done
  fi

  local start; start=$(date +%s)
  set +e
  timeout "${HAPPYPASS_TIMEOUT}" \
    ${HARBOR_CMD} run \
      --path "${TASK_PATH}" \
      --agent terminus-2 \
      --model "${model}" \
      --n-attempts 1 \
      --n-concurrent 1 \
      --delete \
      --jobs-dir "${jobs_dir}" \
      "${kwarg_args[@]}" \
    >"${out}/stdout.log" 2>"${out}/stderr.log"
  local rc=$?
  set -e
  local dur=$(( $(date +%s) - start ))

  local reward="N/A"
  local rj
  rj="$(find "${jobs_dir}" -mindepth 1 -maxdepth 2 -name result.json 2>/dev/null | head -1)"
  if [ -n "${rj}" ]; then
    reward="$(python3 -c "
import json
try:
  d=json.load(open('${rj}'))
  evals=d.get('stats',{}).get('evals',{})
  m=next(iter(evals.values())).get('metrics',[{}])[0].get('mean') if evals else None
  print('N/A' if m is None else m)
except: print('parse_err')
" 2>/dev/null)"
  fi

  printf '%s\t%s\t%s\t%s\t%s\n' "${nick}" "${rc}" "${dur}" "${reward}" "${model}" \
    > "${out}/status.tsv"
}

export -f run_one setup_provider_env trim
export HARBOR_CMD TASK_PATH HAPPYPASS_DIR HAPPYPASS_TIMEOUT
export QINIU_API_KEY QINIU_API_BASE MINDRACODE_API_KEY MINDRACODE_API_BASE
export SUFY_API_KEY SUFY_API_BASE OPENROUTER_API_KEY OPENROUTER_API_BASE
MODELS_SERIALIZED=""
for k in "${!MODELS[@]}"; do MODELS_SERIALIZED+="${k}=${MODELS[$k]}"$'\n'; done
export MODELS_SERIALIZED

run_one_wrapper() {
  declare -A MODELS
  while IFS= read -r line; do
    [ -z "${line}" ] && continue
    local k="${line%%=*}" v="${line#*=}"
    MODELS["${k}"]="${v}"
  done <<< "${MODELS_SERIALIZED}"
  run_one "$1"
}
export -f run_one_wrapper

printf '%s\n' "${TARGET[@]}" | xargs -n1 -P"${PARALLEL}" -I{} bash -c 'run_one_wrapper "$@"' _ {}

echo ""
printf "model\trc\tdur\treward\tmodel_id\n"
for nick in "${TARGET[@]}"; do
  sf="${HAPPYPASS_DIR}/${nick}/status.tsv"
  [ -f "${sf}" ] && cat "${sf}" || printf "%s\t-\t-\t-\t-\n" "${nick}"
done | column -t -s $'\t'
