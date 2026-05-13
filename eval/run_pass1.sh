#!/usr/bin/env bash
# Run Pass@1 evaluation for one or more models on a Terminal-X dataset.
#
# Usage:
#   ./eval/run_pass1.sh <dataset_dir> [model_nickname ...]
#
#   dataset_dir: path to a Terminal-X dataset (e.g. data/DeepTerminalBench)
#   model_nickname(s): optional. If omitted, runs every model in MODEL_REGISTRY.
#
# Each task is executed via Harbor inside a Docker container.
# Set HARBOR_REPO to your local Harbor checkout path.
#
# Output:
#   .runs/<timestamp>/<model_nickname>/run.log
#   .runs/<timestamp>/<model_nickname>/summary.json
#   .runs/<timestamp>/leaderboard.tsv
# ============================================================================

set -euo pipefail
export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8

# ───────── Configuration ─────────
HARBOR_REPO="${HARBOR_REPO:-}"
[ -n "${HARBOR_REPO}" ] || { echo "ERROR: Set HARBOR_REPO to your Harbor checkout path." >&2; exit 1; }
HARBOR_REPO="$(cd "${HARBOR_REPO}" && pwd)"
HARBOR_CMD="uv --directory ${HARBOR_REPO} run harbor"

MAX_JOBS="${MAX_JOBS:-20}"
TASK_TIMEOUT="${TASK_TIMEOUT:-5400}"
AGENT_ATTEMPTS="${AGENT_ATTEMPTS:-1}"     # Pass@1 = 1 trial per task
HARBOR_DELETE="${HARBOR_DELETE:-true}"
SKIP_EXISTING="${SKIP_EXISTING:-false}"
HARBOR_N_CONCURRENT="${HARBOR_N_CONCURRENT:-${AGENT_ATTEMPTS}}"

# ───────── Model registry ─────────
# Format: "nickname | API_PROVIDER | AGENT_MODEL | HARBOR_AGENT_KWARGS"
# Edit this list to evaluate different models. Provider must be one of:
#   qiniu, mindra, sufy, openrouter (or leave empty to use OPENAI_* env directly)
declare -a MODEL_REGISTRY=(
  "claude-opus-4-7    | mindra | openai/claude-opus-4-7              | "
  "gpt-5.5-high       | mindra | openai/gpt5.5                       | reasoning_effort=high"
  "deepseek-v4-pro    | qiniu  | openai/deepseek/deepseek-v4-pro     | "
  "kimi-k2.6          | qiniu  | openai/moonshotai/kimi-k2.6         | "
  "qwen-3.6-plus      | qiniu  | openai/qwen/qwen3.6-plus            | "
  "glm-5.1            | qiniu  | openai/z-ai/glm-5.1                 | "
  "qwen-3.5-397b-a17b | qiniu  | openai/qwen/qwen3.5-plus            | "
  "gemini-3.1-pro     | mindra | openai/gemini-3.1-pro-preview       | "
  "minimax-m2.7       | qiniu  | openai/minimax/minimax-m2.7         | "
)

# ───────── Args ─────────
if [ $# -lt 1 ]; then
  echo "Usage: $0 <dataset_dir> [model_nickname ...]"
  echo "  dataset_dir : directory containing task subfolders (each with instruction.md, environment/, tests/)"
  echo "  model_nickname : optional, repeat to select. If omitted, runs every model in MODEL_REGISTRY."
  exit 1
fi
TASKS_DIR="$(cd "$1" && pwd)"; shift
RESULTS_ROOT="${RESULTS_ROOT:-${TASKS_DIR}/.runs}"
mkdir -p "${RESULTS_ROOT}"
GLOBAL_TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
GLOBAL_LOG_DIR="${RESULTS_ROOT}/${GLOBAL_TIMESTAMP}"
mkdir -p "${GLOBAL_LOG_DIR}"

# ───────── Helpers ─────────
trim() { local v="$1"; v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"; echo "$v"; }
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; NC='\033[0m'
log()    { echo -e "${BLUE}[INFO]${NC} $(date '+%H:%M:%S') $*"; }
ok()     { echo -e "${GREEN}[OK]${NC}   $(date '+%H:%M:%S') $*"; }
warn()   { echo -e "${YELLOW}[WARN]${NC} $(date '+%H:%M:%S') $*"; }
err()    { echo -e "${RED}[ERR]${NC}  $(date '+%H:%M:%S') $*"; }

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
      log "Provider '${prov}': assuming OPENAI_API_KEY / OPENAI_API_BASE are pre-set"
      ;;
  esac
}

lookup_model() {
  local needle="$1"
  for line in "${MODEL_REGISTRY[@]}"; do
    local nick prov model kwargs
    IFS='|' read -r nick prov model kwargs <<< "${line}"
    nick="$(trim "${nick}")"
    if [ "${nick}" = "${needle}" ]; then
      echo "$(trim "${prov}")|$(trim "${model}")|$(trim "${kwargs}")"
      return 0
    fi
  done
  return 1
}

agent_jobs_subdir() { echo "${1##*/}"; }

# ───────── Discover tasks ─────────
[ -d "${TASKS_DIR}" ] || { err "TASKS_DIR not found: ${TASKS_DIR}"; exit 1; }

mapfile -t TASK_DIRS < <(find -L "${TASKS_DIR}" -mindepth 1 -maxdepth 1 -type d -exec test -f '{}/instruction.md' \; -print 2>/dev/null | sort)
task_count="${#TASK_DIRS[@]}"
log "TASKS_DIR : ${TASKS_DIR} (${task_count} tasks)"
[ "${task_count}" -ge 1 ] || { err "No valid tasks (missing instruction.md)"; exit 1; }

# ───────── Select models ─────────
declare -a TARGET_NICKS=()
if [ $# -gt 0 ]; then
  TARGET_NICKS=("$@")
else
  for line in "${MODEL_REGISTRY[@]}"; do
    IFS='|' read -r nick _ _ _ <<< "${line}"
    TARGET_NICKS+=("$(trim "${nick}")")
  done
fi

declare -a RESOLVED=()
for nick in "${TARGET_NICKS[@]}"; do
  info="$(lookup_model "${nick}" || true)"
  [ -n "${info}" ] || { err "Model nickname not in MODEL_REGISTRY: ${nick}"; exit 1; }
  RESOLVED+=("${nick}|${info}")
done

log "Will evaluate ${#TARGET_NICKS[@]} model(s):"
for n in "${TARGET_NICKS[@]}"; do echo "  - ${n}"; done
echo ""

# ───────── Run a single task (called in parallel) ─────────
run_single_task() {
  local task_path="$1"
  local model="$2"
  local kwargs="$3"
  local model_short="${model##*/}"
  local jobs_dir="${task_path}/harbor_jobs/${model_short}"

  if [ "${SKIP_EXISTING}" = "true" ] && [ -d "${jobs_dir}" ] && [ -n "$(ls -A "${jobs_dir}" 2>/dev/null)" ]; then
    return 0
  fi

  mkdir -p "${jobs_dir}"

  local -a kwarg_args=()
  if [ -n "${kwargs}" ]; then
    IFS=',' read -ra kv_pairs <<< "${kwargs}"
    for kv in "${kv_pairs[@]}"; do
      kv="$(trim "${kv}")"
      [ -n "${kv}" ] && kwarg_args+=(--agent-kwarg "${kv}")
    done
  fi

  local -a delete_args=()
  [ "${HARBOR_DELETE}" = "true" ] && delete_args=(--delete) || delete_args=(--no-delete)

  timeout "${TASK_TIMEOUT}" \
    ${HARBOR_CMD} run \
      --path "${task_path}" \
      --agent terminus-2 \
      --model "${model}" \
      --n-attempts "${AGENT_ATTEMPTS}" \
      --n-concurrent "${HARBOR_N_CONCURRENT}" \
      "${delete_args[@]}" \
      --jobs-dir "${jobs_dir}" \
      "${kwarg_args[@]}" \
    2>&1 || true
}
export -f run_single_task trim
export HARBOR_CMD TASK_TIMEOUT AGENT_ATTEMPTS HARBOR_N_CONCURRENT HARBOR_DELETE SKIP_EXISTING

# ───────── Main loop ─────────
declare -A MODEL_RC=()
TOTAL_START="$(date +%s)"

for entry in "${RESOLVED[@]}"; do
  IFS='|' read -r nick prov model kwargs <<< "${entry}"
  jobs_subdir="$(agent_jobs_subdir "${model}")"

  echo ""
  echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
  echo -e "${CYAN}  [${nick}]  provider=${prov}  model=${model}  kwargs=${kwargs:-<none>}${NC}"
  echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"

  per_log="${GLOBAL_LOG_DIR}/${nick}"
  mkdir -p "${per_log}"

  setup_provider_env "${prov}"

  start_ts="$(date +%s)"
  set +e
  printf '%s\n' "${TASK_DIRS[@]}" | \
    xargs -n1 -P"${MAX_JOBS}" -I{} \
      bash -c 'run_single_task "$@"' _ {} "${model}" "${kwargs}" \
    2>&1 | tee "${per_log}/run.log"
  rc="${PIPESTATUS[0]}"
  set -e
  end_ts="$(date +%s)"

  MODEL_RC["${nick}"]="${rc}"

  if [ "${rc}" -eq 0 ]; then
    ok "[${nick}] done (elapsed $(( end_ts - start_ts ))s)"
  else
    warn "[${nick}] exit=${rc} (elapsed $(( end_ts - start_ts ))s; log: ${per_log}/run.log)"
  fi

  # Per-model summary
  python3 - <<PY > "${per_log}/summary.json" 2>/dev/null || true
import json, glob, os, statistics
tasks_dir = "${TASKS_DIR}"
sub = "${jobs_subdir}"
rows = []
for tdir in sorted(os.listdir(tasks_dir)):
    full = os.path.join(tasks_dir, tdir)
    if not os.path.isfile(os.path.join(full, "instruction.md")):
        continue
    pattern = os.path.join(full, "harbor_jobs", sub, "*", "result.json")
    files = sorted(glob.glob(pattern), key=os.path.getmtime, reverse=True)
    if not files:
        rows.append({"task": tdir, "status": "missing"}); continue
    try:
        d = json.load(open(files[0]))
        evals = d.get("stats", {}).get("evals", {})
        if not evals:
            rows.append({"task": tdir, "status": "no_evals"}); continue
        ev = next(iter(evals.values()))
        m = ev.get("metrics", [{}])[0].get("mean") if ev.get("metrics") else None
        ar_files = sorted(glob.glob(os.path.join(full, "harbor_jobs", sub, "*", "*", "result.json")),
                          key=os.path.getmtime, reverse=True)
        n_ep = out_tok = None
        if ar_files:
            try:
                td = json.load(open(ar_files[0]))
                ar = td.get("agent_result") or {}
                meta = ar.get("metadata") or {}
                n_ep   = meta.get("n_episodes")
                out_tok = ar.get("n_output_tokens")
            except Exception: pass
        rows.append({"task": tdir, "mean": m, "n_episodes": n_ep, "n_output_tokens": out_tok,
                     "n_errors": ev.get("n_errors", 0)})
    except Exception as e:
        rows.append({"task": tdir, "status": f"parse_error: {e}"})
ok_rows = [r for r in rows if "mean" in r and r["mean"] is not None]
overall = statistics.mean([r["mean"] for r in ok_rows]) if ok_rows else None
print(json.dumps({
    "model_nick": "${nick}",
    "model_id":  "${model}",
    "provider":  "${prov}",
    "attempts":  ${AGENT_ATTEMPTS},
    "n_tasks_total":   len(rows),
    "n_tasks_with_run": len(ok_rows),
    "pass_at_1_mean":  overall,
    "per_task": rows,
}, indent=2, ensure_ascii=False))
PY
done

# ───────── Cross-model leaderboard ─────────
echo ""
echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "${CYAN}  Done — Leaderboard${NC}"
echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"

REPORT="${GLOBAL_LOG_DIR}/leaderboard.tsv"
{
  printf "model_nick\tprovider\tmodel_id\tn_with_run\tpass@1\trc\n"
  for entry in "${RESOLVED[@]}"; do
    IFS='|' read -r nick prov model _ <<< "${entry}"
    sf="${GLOBAL_LOG_DIR}/${nick}/summary.json"
    if [ -f "${sf}" ]; then
      mean=$(python3 -c "import json; d=json.load(open('${sf}')); v=d.get('pass_at_1_mean'); print('NA' if v is None else f'{v:.4f}')" 2>/dev/null || echo NA)
      n=$(python3 -c "import json; d=json.load(open('${sf}')); print(d.get('n_tasks_with_run',0))" 2>/dev/null || echo 0)
    else
      mean="NA"; n="0"
    fi
    printf "%s\t%s\t%s\t%s\t%s\t%s\n" "${nick}" "${prov}" "${model}" "${n}" "${mean}" "${MODEL_RC[${nick}]:-?}"
  done
} > "${REPORT}"

cat "${REPORT}" | column -t -s $'\t'
echo ""
log "Total elapsed: $(( $(date +%s) - TOTAL_START ))s"
log "Logs:          ${GLOBAL_LOG_DIR}"
log "Leaderboard:   ${REPORT}"
