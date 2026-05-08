#!/usr/bin/env bash
# Quick happy-pass check: run one task on each model in MODEL_REGISTRY (parallel).
# Useful for verifying API endpoint reachability before launching a full sweep.
#
# Usage:
#   ./eval/happypass.sh <dataset_dir> [model_nickname ...]
#
# Env vars:
#   HAPPYPASS_TASK     name of a single task in dataset_dir (default: first listed)
#   HAPPYPASS_TIMEOUT  per-model timeout in seconds (default: 1200)
#   PARALLEL       max concurrent models (default: 10)

set -euo pipefail
export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8

if [ $# -lt 1 ]; then
  echo "Usage: $0 <dataset_dir> [model_nickname ...]"
  exit 1
fi

TASKS_DIR="$(cd "$1" && pwd)"; shift
HARBOR_REPO="${HARBOR_REPO:-}"
[ -n "${HARBOR_REPO}" ] || { echo "ERROR: Set HARBOR_REPO to your Harbor checkout path." >&2; exit 1; }
SINGLE_SCRIPT="${HARBOR_REPO}/run_harbor_test_single.sh"
RUN_SCRIPT="$(cd "$(dirname "$0")" && pwd)/run_pass1.sh"

HAPPYPASS_TIMEOUT="${HAPPYPASS_TIMEOUT:-1200}"
PARALLEL="${PARALLEL:-10}"

# Pick first task if not specified
if [ -z "${HAPPYPASS_TASK:-}" ]; then
  HAPPYPASS_TASK="$(find -L "${TASKS_DIR}" -mindepth 1 -maxdepth 1 -type d -exec test -f '{}/instruction.md' \; -print 2>/dev/null | head -1 | xargs -n1 basename)"
fi

TASK_PATH="${TASKS_DIR}/${HAPPYPASS_TASK}"
[ -d "${TASK_PATH}" ]    || { echo "ERR: happy-pass task not found: ${TASK_PATH}"; exit 1; }
[ -x "${SINGLE_SCRIPT}" ] || { echo "ERR: ${SINGLE_SCRIPT} not found"; exit 1; }

# Parse MODEL_REGISTRY out of run_pass1.sh
mapfile -t REG_LINES < <(awk '
  /^declare -a MODEL_REGISTRY=\(/ { in_reg=1; next }
  in_reg && /^\)/ { in_reg=0 }
  in_reg && /\|/ { gsub(/^[ \t"]+/, ""); gsub(/[ \t"]+$/, ""); print }
' "${RUN_SCRIPT}")

declare -A MODELS=()
declare -a ORDER=()
for line in "${REG_LINES[@]}"; do
  IFS='|' read -r nick prov model kwargs <<< "${line}"
  nick="$(echo "${nick}" | sed 's/^[ \t]*//;s/[ \t]*$//')"
  prov="$(echo "${prov}" | sed 's/^[ \t]*//;s/[ \t]*$//')"
  model="$(echo "${model}" | sed 's/^[ \t]*//;s/[ \t]*$//')"
  kwargs="$(echo "${kwargs}" | sed 's/^[ \t]*//;s/[ \t]*$//')"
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
  local jobs_dir="${out}/harbor_jobs"
  mkdir -p "${jobs_dir}"

  local start; start=$(date +%s)
  set +e
  timeout "${HAPPYPASS_TIMEOUT}" env \
    API_PROVIDER="${prov}" \
    AGENT_MODEL="${model}" \
    HARBOR_AGENT_KWARGS="${kwargs}" \
    AGENT_ATTEMPTS=1 \
    HARBOR_N_CONCURRENT=1 \
    HARBOR_DELETE=true \
    SKIP_EXISTING=false \
    JOBS_DIR="${jobs_dir}" \
    "${SINGLE_SCRIPT}" "${TASK_PATH}" agent \
    >"${out}/stdout.log" 2>"${out}/stderr.log"
  local rc=$?
  set -e
  local dur=$(( $(date +%s) - start ))

  local reward="N/A"
  local rj
  rj="$(find "${jobs_dir}/${sub}" -mindepth 2 -maxdepth 2 -name result.json 2>/dev/null | head -1)"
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

export -f run_one
export SINGLE_SCRIPT TASK_PATH HAPPYPASS_DIR HAPPYPASS_TIMEOUT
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
