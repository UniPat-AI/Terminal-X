#!/bin/bash
# Round 10 — session-policy CONFLICT. Introduces exactly two new flags:
#
#   --session-policy <gap|fixed-window|hybrid>   (default: gap)
#       gap           : Round 1 sole-gap sessionization. Byte-identical
#                       with Rounds 1-9 on every fixture, whether the
#                       flag is omitted or explicitly set to "gap".
#       fixed-window  : Bucket each user's surviving events into fixed
#                       W-second windows anchored at floor(first_ts/W)*W;
#                       each new window starts a new session. Requires
#                       --fixed-window-seconds <int>.
#       hybrid        : A new session starts on EITHER gap > --session-gap
#                       OR a fixed-window boundary crossing. Requires
#                       --fixed-window-seconds <int>.
#
#   --fixed-window-seconds <int>   positive integer; required with
#                                   fixed-window or hybrid; rejected
#                                   under gap.
#
# Under --session-policy gap (default or explicit), every Round 1-9
# output is byte-identical to the Round 9 binary. Under fixed-window /
# hybrid, the ONLY field whose value may change is
# summary.sessions.total (and the manifest/signature bytes that
# content-address --output). No new keys are added to any output or
# sidecar under any policy.

set -euo pipefail

cd /app

ensure_round() {
    local r="$1"
    local candidates=(
        "/app/round_${r}/solution/solve.sh"
        "/tasks/round_${r}/solution/solve.sh"
        "/task/round_${r}/solution/solve.sh"
        "/work/round_${r}/solution/solve.sh"
        "/mnt/task/round_${r}/solution/solve.sh"
    )
    for c in "${candidates[@]}"; do
        if [ -f "$c" ]; then
            bash "$c"
            return 0
        fi
    done
    return 1
}

NEED_CHAIN=0
if [ ! -f /app/internal/pipeline/ingest.go ] || \
   ! grep -q "eventq.manifest/v1" /app/internal/pipeline/ingest.go || \
   ! grep -q 'dedup-policy' /app/internal/pipeline/ingest.go || \
   ! grep -q 'strict-late-audit' /app/internal/pipeline/ingest.go || \
   ! grep -q 'summary-schema-out' /app/internal/pipeline/ingest.go || \
   ! grep -q 'rejects-format' /app/internal/pipeline/ingest.go; then
    NEED_CHAIN=1
fi
if [ "$NEED_CHAIN" = "1" ]; then
    ensure_round 1 || { echo "round_10: cannot locate round_1/solution/solve.sh" >&2; exit 1; }
    ensure_round 5 || { echo "round_10: cannot locate round_5/solution/solve.sh" >&2; exit 1; }
    ensure_round 6 || { echo "round_10: cannot locate round_6/solution/solve.sh" >&2; exit 1; }
    ensure_round 7 || { echo "round_10: cannot locate round_7/solution/solve.sh" >&2; exit 1; }
    ensure_round 8 || { echo "round_10: cannot locate round_8/solution/solve.sh" >&2; exit 1; }
    ensure_round 9 || { echo "round_10: cannot locate round_9/solution/solve.sh" >&2; exit 1; }
fi

python3 - <<'PYEOF'
import sys

path = "/app/internal/pipeline/ingest.go"
with open(path, "r") as f:
    src = f.read()
orig = src

if 'session-policy' in src:
    print("round_10 patch: already applied, skipping")
    sys.exit(0)

# 1. Register the two new flags right after R9's --rejects-format-header.
flag_anchor = (
    '\trejectsFormat := fs.String("rejects-format", "legacy", "")\n'
    '\trejectsFormatSet := false\n'
    '\trejectsFormatHeader := fs.Bool("rejects-format-header", false, "")\n'
    '\trejectsFormatHeaderSet := false\n'
)
if flag_anchor not in src:
    sys.exit("round_10 patch: R9 flag anchor missing (need R9 applied)")
src = src.replace(
    flag_anchor,
    flag_anchor
    + '\tsessionPolicy := fs.String("session-policy", "gap", "")\n'
    + '\tsessionPolicySet := false\n'
    + '\tfixedWindowSeconds := fs.Int("fixed-window-seconds", 0, "")\n'
    + '\tfixedWindowSecondsSet := false\n',
    1,
)

# 2. Track explicit presence via fs.Visit (extend the R9 visit block).
visit_anchor = (
    '\t\tif f.Name == "rejects-format" {\n'
    '\t\t\trejectsFormatSet = true\n'
    '\t\t}\n'
    '\t\tif f.Name == "rejects-format-header" {\n'
    '\t\t\trejectsFormatHeaderSet = true\n'
    '\t\t}\n'
)
if visit_anchor not in src:
    sys.exit("round_10 patch: fs.Visit rejects-format anchor missing")
src = src.replace(
    visit_anchor,
    visit_anchor
    + '\t\tif f.Name == "session-policy" {\n'
    + '\t\t\tsessionPolicySet = true\n'
    + '\t\t}\n'
    + '\t\tif f.Name == "fixed-window-seconds" {\n'
    + '\t\t\tfixedWindowSecondsSet = true\n'
    + '\t\t}\n',
    1,
)

# 3. Append usage-error validation after R9's header-requires-tagged block.
r9_tail_anchor = (
    '\tif rejectsFormatHeaderSet && *rejectsFormatHeader {\n'
    '\t\tif *rejectsFormat != "tagged" && *rejectsFormat != "tagged-sorted" {\n'
    '\t\t\treturn newUsageError("ingest: --rejects-format-header requires --rejects-format tagged")\n'
    '\t\t}\n'
    '\t}\n'
)
if r9_tail_anchor not in src:
    sys.exit("round_10 patch: R9 validation tail anchor missing")
r10_validation = (
    '\tif sessionPolicySet {\n'
    '\t\tswitch *sessionPolicy {\n'
    '\t\tcase "gap", "fixed-window", "hybrid":\n'
    '\t\tdefault:\n'
    '\t\t\treturn newUsageError("ingest: --session-policy: must be one of {gap, fixed-window, hybrid}")\n'
    '\t\t}\n'
    '\t}\n'
    '\tif *sessionPolicy == "fixed-window" && !fixedWindowSecondsSet {\n'
    '\t\treturn newUsageError("ingest: --session-policy fixed-window requires --fixed-window-seconds")\n'
    '\t}\n'
    '\tif *sessionPolicy == "hybrid" && !fixedWindowSecondsSet {\n'
    '\t\treturn newUsageError("ingest: --session-policy hybrid requires --fixed-window-seconds")\n'
    '\t}\n'
    '\tif fixedWindowSecondsSet {\n'
    '\t\tif *sessionPolicy != "fixed-window" && *sessionPolicy != "hybrid" {\n'
    '\t\t\treturn newUsageError("ingest: --fixed-window-seconds requires --session-policy fixed-window or hybrid")\n'
    '\t\t}\n'
    '\t\tif *fixedWindowSeconds <= 0 {\n'
    '\t\t\treturn newUsageError("ingest: --fixed-window-seconds: must be a positive integer")\n'
    '\t\t}\n'
    '\t}\n'
    '\t// R10: stash resolved values into package globals so writeSummary\n'
    '\t// can consult them at emission time without a signature change.\n'
    '\tr10SessionPolicy = *sessionPolicy\n'
    '\tr10FixedWindowSeconds = *fixedWindowSeconds\n'
    '\tr10NonDefaultPolicy = sessionPolicySet && (*sessionPolicy == "fixed-window" || *sessionPolicy == "hybrid")\n'
)
src = src.replace(r9_tail_anchor, r9_tail_anchor + r10_validation, 1)

# 4. Append package-level globals + helpers near the end of the file.
r10_globals = (
    '\n'
    '// ---------------------------- Round 10 session policy ----------------------------\n'
    '\n'
    '// r10SessionPolicy is the resolved --session-policy value for the current\n'
    '// ingest invocation. Default "gap" preserves Round 1-9 byte-identity.\n'
    'var r10SessionPolicy = "gap"\n'
    '\n'
    '// r10FixedWindowSeconds is the resolved --fixed-window-seconds value\n'
    '// for the current ingest invocation. Only consulted when r10SessionPolicy\n'
    '// is "fixed-window" or "hybrid".\n'
    'var r10FixedWindowSeconds = 0\n'
    '\n'
    '// r10NonDefaultPolicy is true when --session-policy was explicitly set\n'
    '// to "fixed-window" or "hybrid". Gates the policy-aware session count\n'
    '// in writeSummary.\n'
    'var r10NonDefaultPolicy = false\n'
    '\n'
    '// r10ComputeAnchor returns floor(firstTS / W) * W using floor semantics.\n'
    'func r10ComputeAnchor(firstTS int64, W int64) int64 {\n'
    '\tanchor := (firstTS / W) * W\n'
    '\tif firstTS < 0 && firstTS%W != 0 {\n'
    '\t\tanchor -= W\n'
    '\t}\n'
    '\treturn anchor\n'
    '}\n'
    '\n'
    '// r10WindowK returns the fixed-window index of tsEpoch under anchor W.\n'
    'func r10WindowK(tsEpoch, anchor, W int64) int64 {\n'
    '\tk := (tsEpoch - anchor) / W\n'
    '\tif tsEpoch < anchor && (tsEpoch-anchor)%W != 0 {\n'
    '\t\tk -= 1\n'
    '\t}\n'
    '\treturn k\n'
    '}\n'
    '\n'
    '// r10CountSessionsPolicy returns the per-user session count under the\n'
    '// resolved session policy. Under gap policy, the gapFallback count is\n'
    '// returned unchanged (preserving R1-9 bytes).\n'
    'func r10CountSessionsPolicy(gapFallback int, evsTS []string, sessionGapSeconds int) int {\n'
    '\tif r10SessionPolicy == "gap" {\n'
    '\t\treturn gapFallback\n'
    '\t}\n'
    '\tif len(evsTS) == 0 {\n'
    '\t\treturn 0\n'
    '\t}\n'
    '\tW := int64(r10FixedWindowSeconds)\n'
    '\tif W <= 0 {\n'
    '\t\treturn gapFallback\n'
    '\t}\n'
    '\tfirst := parseTSEpoch(evsTS[0])\n'
    '\tanchor := r10ComputeAnchor(first, W)\n'
    '\tprevK := r10WindowK(first, anchor, W)\n'
    '\tsessions := 1\n'
    '\tfor i := 1; i < len(evsTS); i++ {\n'
    '\t\tprevEpoch := parseTSEpoch(evsTS[i-1])\n'
    '\t\tcurEpoch := parseTSEpoch(evsTS[i])\n'
    '\t\tcurK := r10WindowK(curEpoch, anchor, W)\n'
    '\t\twindowBoundary := curK != prevK\n'
    '\t\tgapBoundary := (curEpoch - prevEpoch) > int64(sessionGapSeconds)\n'
    '\t\tvar boundary bool\n'
    '\t\tswitch r10SessionPolicy {\n'
    '\t\tcase "fixed-window":\n'
    '\t\t\tboundary = windowBoundary\n'
    '\t\tcase "hybrid":\n'
    '\t\t\tboundary = windowBoundary || gapBoundary\n'
    '\t\tdefault:\n'
    '\t\t\tboundary = gapBoundary\n'
    '\t\t}\n'
    '\t\tif boundary {\n'
    '\t\t\tsessions++\n'
    '\t\t}\n'
    '\t\tprevK = curK\n'
    '\t}\n'
    '\treturn sessions\n'
    '}\n'
)
src += r10_globals

# 5. Patch the per-user session-count site inside writeSummary. The site is
#    the single line "sessions := len(info.indices)" in the sessions loop.
#    Under non-default policy we recompute sessions via r10CountSessionsPolicy.
count_anchor = '\t\tsessions := len(info.indices)\n'
if count_anchor not in src:
    sys.exit("round_10 patch: writeSummary session-count anchor missing (need R2 applied)")
new_count = (
    '\t\tsessions := len(info.indices)\n'
    '\t\tif r10NonDefaultPolicy {\n'
    '\t\t\tvar tsList []string\n'
    '\t\t\tfor _, ev := range evs {\n'
    '\t\t\t\ttsList = append(tsList, ev.TS)\n'
    '\t\t\t}\n'
    '\t\t\tsessions = r10CountSessionsPolicy(sessions, tsList, sessionGap)\n'
    '\t\t}\n'
)
src = src.replace(count_anchor, new_count, 1)

if src == orig:
    sys.exit("round_10 patch: no modifications applied")

with open(path, "w") as f:
    f.write(src)

print("round_10 patch: applied")
PYEOF

cd /app
/usr/local/go/bin/go build -o /app/eventq ./cmd/eventq
ls -la /app/eventq
