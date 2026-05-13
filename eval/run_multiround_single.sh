#!/usr/bin/env bash
# ==============================================================================
# Harbor multi-round single-task runner
# ==============================================================================
#
# Two operating modes:
#
#   1) Multi-round (default)
#      Runs every round 1 → N. The agent carries its solution forward and
#      must adapt to each round's new requirements.
#
#   2) Single-round fast-forward  (--start-round N --max-round N)
#      Rounds 1..(N-1) are fast-forwarded by applying the oracle solution,
#      then the agent runs only round N.  Use --start-round M --max-round N
#      (M < N) to fast-forward 1..(M-1) and let the agent run rounds M → N.
#
# Usage:
#   ./eval/run_multiround_single.sh <task_path> [oracle|agent|all] [options]
#
# Examples:
#   # All rounds, oracle + agent
#   ./eval/run_multiround_single.sh data/EvoCodeBench/theme_d1_w1_code_build_greenfield_implementation
#
#   # Agent only, fast-forward rounds 1-4, run round 5 only
#   ./eval/run_multiround_single.sh data/EvoCodeBench/theme_d1_w1_code_build_greenfield_implementation \
#       agent --start-round 5 --max-round 5
#
#   # Agent only, fast-forward rounds 1-2, run rounds 3-7
#   ./eval/run_multiround_single.sh data/EvoCodeBench/theme_d1_w1_code_build_greenfield_implementation \
#       agent --start-round 3 --max-round 7
#
#   # Resume agent from a previous trial at round 4
#   ./eval/run_multiround_single.sh data/EvoCodeBench/theme_d1_w1_code_build_greenfield_implementation \
#       agent --resume-trial /path/to/trial --resume-round 4
#
# Required environment:
#   HARBOR_MULTITURN_REPO  path to harbor_multiturn checkout
#                          (https://github.com/UniPat-AI/harbor_multiturn)
#
# Optional environment:
#   AGENT_TYPE      terminus-2 (default) | claude
#   AGENT_MODEL     LiteLLM model ID  (default: openai/claude-sonnet-4-6)
#   AGENT_ATTEMPTS  parallel attempts  (default: 4)
#   AGENT_KWARGS    JSON object of extra --agent-kwarg pairs
#   HARBOR_DELETE   true (default) | false — delete containers after run
#
# The script expects the standard Harbor API env vars to be set:
#   OPENAI_API_KEY / OPENAI_API_BASE   (for terminus-2)
#   ANTHROPIC_API_KEY / ANTHROPIC_BASE_URL  (for claude)
# ==============================================================================

set -euo pipefail

# ── Harbor (multi-turn) ──────────────────────────────────────────────────────
HARBOR_REPO="${HARBOR_MULTITURN_REPO:-}"
[ -n "${HARBOR_REPO}" ] || { echo "ERROR: Set HARBOR_MULTITURN_REPO to your harbor_multiturn checkout." >&2; exit 1; }
HARBOR_REPO="$(cd "${HARBOR_REPO}" && pwd)"
HARBOR_CMD=(uv --directory "${HARBOR_REPO}" run harbor)

# ── Defaults ─────────────────────────────────────────────────────────────────
AGENT_TYPE="${AGENT_TYPE:-terminus-2}"
AGENT_MODEL="${AGENT_MODEL:-openai/claude-sonnet-4-6}"
AGENT_ATTEMPTS="${AGENT_ATTEMPTS:-4}"
AGENT_KWARGS="${AGENT_KWARGS:-}"
HARBOR_N_CONCURRENT="${HARBOR_N_CONCURRENT:-${AGENT_ATTEMPTS}}"
HARBOR_DELETE="${HARBOR_DELETE:-true}"

# ── Colours ──────────────────────────────────────────────────────────────────
if [ -t 1 ]; then
    B=$'\033[34m'; G=$'\033[32m'; Y=$'\033[33m'; R=$'\033[31m'; C=$'\033[36m'; N=$'\033[0m'
else B=''; G=''; Y=''; R=''; C=''; N=''; fi
info() { printf '%b\n' "${B}[INFO]${N} $*"; }
ok()   { printf '%b\n' "${G}[OK]${N}   $*"; }
warn() { printf '%b\n' "${Y}[WARN]${N} $*"; }
err()  { printf '%b\n' "${R}[ERR]${N}  $*"; }

# ── Help ─────────────────────────────────────────────────────────────────────
show_help() { sed -n '2,/^# ====/{/^#/!d; s/^# \{0,1\}//p}' "$0"; }

# ── Helpers ──────────────────────────────────────────────────────────────────
is_posint() { [[ "$1" =~ ^[0-9]+$ ]] && [ "$1" -gt 0 ]; }

parse_agent_kwargs() {
    local -n out="$1"
    [ -z "${AGENT_KWARGS}" ] && return 0
    local rendered
    if ! rendered="$(python3 -c '
import json, os, sys
raw = os.environ.get("AGENT_KWARGS","").strip()
if not raw: sys.exit(0)
d = json.loads(raw)
assert isinstance(d, dict)
for k,v in d.items():
    print(f"{k}={json.dumps(v, ensure_ascii=False, separators=(\",\",\":\"))}")
' 2>&1)"; then
        err "AGENT_KWARGS is not valid JSON: ${rendered}"; exit 1
    fi
    local line
    while IFS= read -r line; do
        [ -n "${line}" ] && out+=(--agent-kwarg "${line}")
    done <<< "${rendered}"
}

# ── Core runner ──────────────────────────────────────────────────────────────
run_harbor() {
    local type="$1"   # oracle | agent
    local agent model attempts
    if [ "${type}" = "oracle" ]; then
        agent="oracle"; model="oracle"; attempts=1
    else
        agent="${AGENT_TYPE}"; model="${AGENT_MODEL}"; attempts="${AGENT_ATTEMPTS}"
    fi

    local jobs_dir
    if [ -n "${RESUME_TRIAL}" ]; then
        jobs_dir="$(cd "$(dirname "$(dirname "${RESUME_TRIAL}")")" && pwd)"
    elif [ -n "${JOBS_DIR_OVERRIDE}" ]; then
        jobs_dir="${JOBS_DIR_OVERRIDE}"
        mkdir -p "${jobs_dir}"
    else
        local sub="${model##*/}"; [ "${type}" = "oracle" ] && sub="oracle"
        jobs_dir="${TASK_PATH}/harbor_jobs/${sub}"
        mkdir -p "${jobs_dir}"
    fi

    local -a kwargs_args=()
    [ "${type}" = "agent" ] && parse_agent_kwargs kwargs_args

    local -a delete_args=()
    [ "${HARBOR_DELETE}" = "false" ] && delete_args=(--no-delete)

    local -a cmd=(
        "${HARBOR_CMD[@]}" run
        --path "${TASK_PATH}"
        --agent "${agent}" --model "${model}"
        --n-attempts "${attempts}" --n-concurrent "${HARBOR_N_CONCURRENT}"
        "${delete_args[@]}" "${kwargs_args[@]}"
        --jobs-dir "${jobs_dir}"
    )
    [ -n "${START_ROUND}" ]        && cmd+=(--start-round "${START_ROUND}")
    [ -n "${MAX_ROUND}" ]          && cmd+=(--max-round "${MAX_ROUND}")
    [ -n "${RESUME_TRIAL}" ]       && cmd+=(--resume-trial "${RESUME_TRIAL}" --resume-round "${RESUME_ROUND}")
    [ -n "${CONTINUE_SUCCESSES}" ] && cmd+=(--multiround-continue-successes-per-round "${CONTINUE_SUCCESSES}")

    info "[${type}] ${cmd[*]}"
    set +e; "${cmd[@]}"; local rc=$?; set -e
    [ ${rc} -eq 0 ] && ok "[${type}] done" || warn "[${type}] exit code ${rc}"
    return ${rc}
}

# ── Argument parsing ─────────────────────────────────────────────────────────
[ $# -ge 1 ] || { show_help; exit 1; }
[[ "$1" =~ ^(-h|--help|help)$ ]] && { show_help; exit 0; }

TASK_PATH="$1"; shift
[ -d "${TASK_PATH}" ]              || { err "not a directory: ${TASK_PATH}"; exit 1; }
TASK_PATH="$(cd "${TASK_PATH}" && pwd)"
[ -f "${TASK_PATH}/task.toml" ]    || { err "missing task.toml in ${TASK_PATH}"; exit 1; }

COMMAND="all"
if [ $# -gt 0 ] && [[ ! "$1" =~ ^- ]]; then COMMAND="$1"; shift; fi
case "${COMMAND}" in oracle|agent|all) ;; *) err "unknown command: ${COMMAND}"; exit 1 ;; esac

START_ROUND="" MAX_ROUND="" RESUME_TRIAL="" RESUME_ROUND="" CONTINUE_SUCCESSES="1" JOBS_DIR_OVERRIDE=""

while [ $# -gt 0 ]; do
    case "$1" in
        --start-round)                  START_ROUND="$2";        shift 2 ;;
        --max-round)                    MAX_ROUND="$2";          shift 2 ;;
        --resume-trial)                 RESUME_TRIAL="$2";       shift 2 ;;
        --resume-round)                 RESUME_ROUND="$2";       shift 2 ;;
        --continue-successes-per-round) CONTINUE_SUCCESSES="$2"; shift 2 ;;
        --jobs-dir)                     JOBS_DIR_OVERRIDE="$2"; shift 2 ;;
        -h|--help)                      show_help; exit 0 ;;
        *)                              err "unknown option: $1"; exit 1 ;;
    esac
done

# Validate
[ -n "${START_ROUND}" ] && { is_posint "${START_ROUND}" || { err "--start-round must be >= 1"; exit 1; }; }
[ -n "${MAX_ROUND}" ]   && { is_posint "${MAX_ROUND}"   || { err "--max-round must be >= 1";   exit 1; }; }
if [ -n "${START_ROUND}" ] && [ -n "${MAX_ROUND}" ] && [ "${START_ROUND}" -gt "${MAX_ROUND}" ]; then
    err "--start-round (${START_ROUND}) > --max-round (${MAX_ROUND})"; exit 1
fi
if [ -n "${RESUME_TRIAL}" ]; then
    [[ "${RESUME_TRIAL}" = /* ]] || RESUME_TRIAL="${TASK_PATH}/${RESUME_TRIAL}"
    [ -d "${RESUME_TRIAL}" ]     || { err "resume-trial not found: ${RESUME_TRIAL}"; exit 1; }
    [ -n "${RESUME_ROUND}" ]     || { err "--resume-trial requires --resume-round"; exit 1; }
    is_posint "${RESUME_ROUND}" && [ "${RESUME_ROUND}" -ge 2 ] || { err "--resume-round must be >= 2"; exit 1; }
    [ -z "${START_ROUND}" ]      || { err "--start-round and --resume-trial are mutually exclusive"; exit 1; }
fi

# ── Run ──────────────────────────────────────────────────────────────────────
info "Task:    $(basename "${TASK_PATH}")"
info "Command: ${COMMAND}"
info "Agent:   ${AGENT_TYPE} | model=${AGENT_MODEL} | attempts=${AGENT_ATTEMPTS}"

rc=0
case "${COMMAND}" in
    oracle) run_harbor oracle || rc=1 ;;
    agent)  run_harbor agent  || rc=1 ;;
    all)    run_harbor oracle || rc=1; run_harbor agent || rc=1 ;;
esac
exit ${rc}
