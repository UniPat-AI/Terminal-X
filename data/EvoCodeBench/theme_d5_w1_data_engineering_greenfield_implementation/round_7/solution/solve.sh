#!/bin/bash
# Round 7 — corrections + extensions to the audit log AND a state-file
# schema correction for `pending_purchases` entries.
#
#   1. `late`-bucket audit records carry `cutoff` as a STRUCTURED JSON object
#      {"value": "<RFC3339-UTC-Z>", "epoch_seconds": <int>} instead of a bare
#      string. This is a breaking change vs. Round 3-6.
#   2. Optional `--strict-late-audit` flag (requires `--audit-log`) that
#      appends `watermark_lag_seconds` + `late_by_seconds` to every `late`
#      audit record.
#   3. `--audit-log-digest` gains a new top-level `late_cutoff_stats` block
#      containing `count`, `min_cutoff_epoch`, `max_cutoff_epoch`. Placed
#      after `duplicate_reasons` and before `resolved_against`.
#   4. Optional `--audit-log-rotate-bytes <int>` flag (requires `--audit-log`,
#      >= 4096) that rotates the NDJSON audit log.
#   5. STATE SCHEMA CORRECTION: every `pending_purchases` entry emitted to
#      state-out MUST carry an integer key `first_seen_epoch` positioned
#      immediately AFTER `ts` and BEFORE `user`. Value = unix seconds
#      parsed from `ts`. Legacy state files missing the key continue to
#      load (back-compat); the emitted state-out always gains the key.
#   6. Optional `--state-strict` lint: refuses to load a state file whose
#      pending_purchases entries lack `first_seen_epoch` with exit code 2
#      and stderr line:
#         `ingest: --state-strict: state pending entry missing first_seen_epoch`
#
# Strategy: ensure prior rounds' Go source is in place, then patch
# /app/internal/pipeline/ingest.go AND /app/internal/pipeline/state.go.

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
   ! grep -q 'dedup-policy' /app/internal/pipeline/ingest.go; then
    NEED_CHAIN=1
fi
if [ "$NEED_CHAIN" = "1" ]; then
    ensure_round 1 || { echo "round_7: cannot locate round_1/solution/solve.sh" >&2; exit 1; }
    ensure_round 5 || { echo "round_7: cannot locate round_5/solution/solve.sh" >&2; exit 1; }
    ensure_round 6 || { echo "round_7: cannot locate round_6/solution/solve.sh" >&2; exit 1; }
fi

python3 - <<'PYEOF'
import sys

path = "/app/internal/pipeline/ingest.go"
with open(path, "r") as f:
    src = f.read()
orig = src

# 1. Register --strict-late-audit boolean flag alongside the dedup-policy flag,
#    plus --audit-log-rotate-bytes int flag AND --state-strict boolean flag.
flag_anchor = '\tdedupPolicy := fs.String("dedup-policy", "lex-largest-ts", "")\n'
if flag_anchor not in src:
    sys.exit("round_7 patch: dedup-policy flag anchor missing (need round_6 applied first)")
src = src.replace(
    flag_anchor,
    flag_anchor
    + '\tstrictLateAudit := fs.Bool("strict-late-audit", false, "")\n'
    + '\tauditLogRotateBytes := fs.Int("audit-log-rotate-bytes", 0, "")\n'
    + '\tstateStrict := fs.Bool("state-strict", false, "")\n',
    1,
)

# 2. After the dedup-policy validation switch, require --audit-log when
#    --strict-late-audit is set and validate --audit-log-rotate-bytes.
policy_default_anchor = (
    '\tcase "first-arrival", "lex-largest-ts":\n'
    '\tdefault:\n'
    '\t\treturn newUsageError("ingest: --dedup-policy: must be one of {first-arrival, lex-largest-ts}")\n'
    '\t}\n'
)
if policy_default_anchor not in src:
    sys.exit("round_7 patch: dedup-policy switch anchor missing")
src = src.replace(
    policy_default_anchor,
    policy_default_anchor
    + '\tif *strictLateAudit && *auditLog == "" {\n'
    '\t\treturn newUsageError("ingest: --strict-late-audit requires --audit-log")\n'
    '\t}\n'
    '\tif *auditLogRotateBytes != 0 {\n'
    '\t\tif *auditLogRotateBytes < 4096 {\n'
    '\t\t\treturn newUsageError("ingest: --audit-log-rotate-bytes: must be a positive integer >= 4096")\n'
    '\t\t}\n'
    '\t\tif *auditLog == "" {\n'
    '\t\t\treturn newUsageError("ingest: --audit-log-rotate-bytes requires --audit-log")\n'
    '\t\t}\n'
    '\t}\n',
    1,
)

# 3. Extend auditRec with the late-sibling fields we stash at late-decision
#    time, AND a lateCutoffEpoch int64 used for the structured cutoff object
#    and the digest min/max stats.
struct_anchor = (
    '\twinnerHasArr   bool\n'
    '\twinnerArrShard string\n'
    '\twinnerArrLine  int\n'
    '}\n'
)
if struct_anchor not in src:
    sys.exit("round_7 patch: auditRec winnerArr anchor missing")
src = src.replace(
    struct_anchor,
    (
        '\twinnerHasArr   bool\n'
        '\twinnerArrShard string\n'
        '\twinnerArrLine  int\n'
        '\tlateLagSec      int64\n'
        '\tlateBySec       int64\n'
        '\tlateCutoffEpoch int64\n'
        '}\n'
    ),
    1,
)

# 4. At the late-decision site, capture the lag-seconds, late-by, and
#    cutoff-epoch values. Anchor on the existing `cutoff` assignment.
late_anchor = (
    '\t\t\t\tar.bucket = "late"\n'
    '\t\t\t\tar.cutoff = time.Unix(maxTSEpoch-lagSec, 0).UTC().Format("2006-01-02T15:04:05Z")\n'
)
if late_anchor not in src:
    sys.exit("round_7 patch: late cutoff anchor missing")
src = src.replace(
    late_anchor,
    late_anchor
    + '\t\t\t\tar.lateLagSec = lagSec\n'
    '\t\t\t\tar.lateBySec = (maxTSEpoch - lagSec) - evEpoch\n'
    '\t\t\t\tcutoffEpoch_r7 := maxTSEpoch - lagSec\n'
    '\t\t\t\tif cutoffEpoch_r7 < 0 {\n'
    '\t\t\t\t\tcutoffEpoch_r7 = 0\n'
    '\t\t\t\t\tar.cutoff = "1970-01-01T00:00:00Z"\n'
    '\t\t\t\t}\n'
    '\t\t\t\tar.lateCutoffEpoch = cutoffEpoch_r7\n',
    1,
)

# 5. Package-level vars for the strict flag and rotate-bytes plumbing.
pkg_var = (
    'var r7StrictLateAudit bool\n'
    'var r7RotateBytes int64\n'
    'var r7RotateSegments []string\n'
)
r6_vars_anchor = 'var r6DupLineTiebreak int\n'
if r6_vars_anchor not in src:
    sys.exit("round_7 patch: r6 pkg vars anchor missing")
src = src.replace(
    r6_vars_anchor,
    r6_vars_anchor + pkg_var,
    1,
)

# 6. Plumb the flag into the package-level var right after we validate it.
plumb_anchor = (
    '\tif *strictLateAudit && *auditLog == "" {\n'
    '\t\treturn newUsageError("ingest: --strict-late-audit requires --audit-log")\n'
    '\t}\n'
)
if plumb_anchor not in src:
    sys.exit("round_7 patch: plumb anchor missing")
src = src.replace(
    plumb_anchor,
    plumb_anchor + '\tr7StrictLateAudit = *strictLateAudit\n'
                 + '\tr7RotateBytes = int64(*auditLogRotateBytes)\n'
                 + '\tr7RotateSegments = nil\n',
    1,
)

# 6b. After loading prior state, enforce --state-strict by re-parsing the raw
#    JSON and verifying each pending_purchases entry carries first_seen_epoch.
load_state_anchor = (
    '\tvar priorState *stateFile\n'
    '\tif *stateIn != "" {\n'
    '\t\ts, err := loadState(*stateIn)\n'
    '\t\tif err != nil {\n'
    '\t\t\treturn err\n'
    '\t\t}\n'
    '\t\tpriorState = s\n'
    '\t}\n'
)
if load_state_anchor not in src:
    sys.exit("round_7 patch: loadState call anchor missing")
src = src.replace(
    load_state_anchor,
    load_state_anchor
    + '\tif *stateStrict && *stateIn != "" {\n'
    '\t\tif err := enforceStateStrictFirstSeenEpoch_r7(*stateIn); err != nil {\n'
    '\t\t\treturn err\n'
    '\t\t}\n'
    '\t}\n',
    1,
)

# 6c. Emit the strict-helper function. Append as a tail func; anchor on the
#    existing parseTSEpoch helper which lives near the end.
parse_ts_anchor = 'func parseTSEpoch(ts string) int64 {\n'
if parse_ts_anchor not in src:
    sys.exit("round_7 patch: parseTSEpoch anchor missing")
helper = (
    '// enforceStateStrictFirstSeenEpoch_r7 verifies every pending_purchases\n'
    '// entry in the raw state JSON carries a first_seen_epoch key. Missing\n'
    '// key -> usage error (exit 2). Legacy back-compat is handled upstream\n'
    '// in loadState; this check only fires under --state-strict.\n'
    'func enforceStateStrictFirstSeenEpoch_r7(path string) error {\n'
    '\tdata, err := os.ReadFile(path)\n'
    '\tif err != nil {\n'
    '\t\treturn err\n'
    '\t}\n'
    '\tvar raw struct {\n'
    '\t\tPendingPurchases []map[string]json.RawMessage `json:"pending_purchases"`\n'
    '\t}\n'
    '\tif err := json.Unmarshal(data, &raw); err != nil {\n'
    '\t\treturn err\n'
    '\t}\n'
    '\tfor _, p := range raw.PendingPurchases {\n'
    '\t\tif _, ok := p["first_seen_epoch"]; !ok {\n'
    '\t\t\treturn newUsageError("ingest: --state-strict: state pending entry missing first_seen_epoch")\n'
    '\t\t}\n'
    '\t}\n'
    '\treturn nil\n'
    '}\n\n'
)
src = src.replace(parse_ts_anchor, helper + parse_ts_anchor, 1)

# 6d. Make sure `encoding/json` is imported in ingest.go (parseTSEpoch site
#    already has it from prior rounds).
# (Left as-is; all prior rounds import encoding/json.)

# 6e. Populate FirstSeenEpoch on every pending entry right before writeState.
#    Anchor on the state build just before writeState.
write_state_anchor = (
    '\t\ts := &stateFile{\n'
    '\t\t\tVersion:          1,\n'
    '\t\t\tWatermark:        wm,\n'
    '\t\t\tSeenIDs:          ids,\n'
    '\t\t\tPendingPurchases: newPending,\n'
    '\t\t\tOpenSessions:     newOpenSessions,\n'
    '\t\t\tRunIndex:         nextRunIndex,\n'
    '\t\t}\n'
)
if write_state_anchor not in src:
    sys.exit("round_7 patch: stateFile build anchor missing")
src = src.replace(
    write_state_anchor,
    (
        '\t\tfor i_r7 := range newPending {\n'
        '\t\t\tif newPending[i_r7].FirstSeenEpoch == 0 {\n'
        '\t\t\t\tnewPending[i_r7].FirstSeenEpoch = parseTSEpoch(newPending[i_r7].TS)\n'
        '\t\t\t}\n'
        '\t\t}\n'
    ) + write_state_anchor,
    1,
)

# 7. Replace the `late` case in writeAuditLog so cutoff is now a structured
#    JSON object {"value": "...", "epoch_seconds": N}, and (under strict)
#    the two sibling integer keys are appended.
late_case_anchor = (
    '\t\tcase "late":\n'
    '\t\t\tfmt.Fprintf(buf, ", \\"cutoff\\": \\"%s\\"", ar.cutoff)\n'
)
if late_case_anchor not in src:
    sys.exit("round_7 patch: writeAuditLog late case anchor missing")
src = src.replace(
    late_case_anchor,
    (
        '\t\tcase "late":\n'
        '\t\t\tfmt.Fprintf(buf, ", \\"cutoff\\": {\\"value\\": \\"%s\\", \\"epoch_seconds\\": %d}", ar.cutoff, ar.lateCutoffEpoch)\n'
        '\t\t\tif r7StrictLateAudit {\n'
        '\t\t\t\tfmt.Fprintf(buf, ", \\"watermark_lag_seconds\\": %d", ar.lateLagSec)\n'
        '\t\t\t\tfmt.Fprintf(buf, ", \\"late_by_seconds\\": %d", ar.lateBySec)\n'
        '\t\t\t}\n'
    ),
    1,
)

# 8. Replace writeAuditLog's tail with rotation-aware flush.
old_tail = (
    '\t\tbuf.WriteString("}\\n")\n'
    '\t}\n'
    '\tdata := []byte(buf.String())\n'
    '\tif len(records) == 0 {\n'
    '\t\tdata = nil\n'
    '\t}\n'
    '\ttmp := path + ".tmp"\n'
    '\tif err := os.WriteFile(tmp, data, 0644); err != nil {\n'
    '\t\treturn err\n'
    '\t}\n'
    '\treturn os.Rename(tmp, path)\n'
    '}\n'
)
if old_tail not in src:
    sys.exit("round_7 patch: writeAuditLog tail anchor missing")

new_tail = (
    '\t\tbuf.WriteString("}\\n")\n'
    '\t}\n'
    '\tdata := []byte(buf.String())\n'
    '\tif len(records) == 0 {\n'
    '\t\tdata = nil\n'
    '\t}\n'
    '\tif r7RotateBytes > 0 && len(data) > 0 {\n'
    '\t\treturn writeAuditLogRotated_r7(path, data)\n'
    '\t}\n'
    '\tr7RotateSegments = []string{path}\n'
    '\ttmp := path + ".tmp"\n'
    '\tif err := os.WriteFile(tmp, data, 0644); err != nil {\n'
    '\t\treturn err\n'
    '\t}\n'
    '\treturn os.Rename(tmp, path)\n'
    '}\n'
    '\n'
    'func writeAuditLogRotated_r7(path string, data []byte) error {\n'
    '\ttype rec struct{ b []byte }\n'
    '\tvar recs []rec\n'
    '\tstart := 0\n'
    '\tfor i := 0; i < len(data); i++ {\n'
    '\t\tif data[i] == \'\\n\' {\n'
    '\t\t\trecs = append(recs, rec{b: data[start : i+1]})\n'
    '\t\t\tstart = i + 1\n'
    '\t\t}\n'
    '\t}\n'
    '\tif start < len(data) {\n'
    '\t\trecs = append(recs, rec{b: data[start:]})\n'
    '\t}\n'
    '\tvar segs [][]byte\n'
    '\tvar cur []byte\n'
    '\tfor _, r := range recs {\n'
    '\t\tif int64(len(cur))+int64(len(r.b)) > r7RotateBytes && len(cur) > 0 {\n'
    '\t\t\tsegs = append(segs, cur)\n'
    '\t\t\tcur = nil\n'
    '\t\t}\n'
    '\t\tcur = append(cur, r.b...)\n'
    '\t}\n'
    '\tif len(cur) > 0 {\n'
    '\t\tsegs = append(segs, cur)\n'
    '\t}\n'
    '\tif len(segs) == 0 {\n'
    '\t\tr7RotateSegments = []string{path}\n'
    '\t\ttmp := path + ".tmp"\n'
    '\t\tif err := os.WriteFile(tmp, nil, 0644); err != nil {\n'
    '\t\t\treturn err\n'
    '\t\t}\n'
    '\t\treturn os.Rename(tmp, path)\n'
    '\t}\n'
    '\tpaths := make([]string, len(segs))\n'
    '\tfor i := 0; i < len(segs)-1; i++ {\n'
    '\t\tpaths[i] = fmt.Sprintf("%s.%d", path, i+1)\n'
    '\t}\n'
    '\tpaths[len(segs)-1] = path\n'
    '\tfor i, seg := range segs {\n'
    '\t\ttmp := paths[i] + ".tmp"\n'
    '\t\tif err := os.WriteFile(tmp, seg, 0644); err != nil {\n'
    '\t\t\treturn err\n'
    '\t\t}\n'
    '\t\tif err := os.Rename(tmp, paths[i]); err != nil {\n'
    '\t\t\treturn err\n'
    '\t\t}\n'
    '\t}\n'
    '\tordered := make([]string, 0, len(paths))\n'
    '\tordered = append(ordered, path)\n'
    '\tfor i := 0; i < len(segs)-1; i++ {\n'
    '\t\tordered = append(ordered, fmt.Sprintf("%s.%d", path, i+1))\n'
    '\t}\n'
    '\tr7RotateSegments = ordered\n'
    '\treturn nil\n'
    '}\n'
)
src = src.replace(old_tail, new_tail, 1)

# 9. Insert `late_cutoff_stats` block into writeAuditDigest between
#    `duplicate_reasons` and `resolved_against`.
digest_anchor = (
    '\tbuf.WriteString("  \\"duplicate_reasons\\": {\\n")\n'
    '\tfmt.Fprintf(buf, "    \\"same_run\\": %d,\\n", dupSame)\n'
    '\tfmt.Fprintf(buf, "    \\"cross_run\\": %d\\n", dupCross)\n'
    '\tbuf.WriteString("  },\\n")\n'
)
if digest_anchor not in src:
    sys.exit("round_7 patch: digest duplicate_reasons anchor missing")
digest_addition = (
    '\t{\n'
    '\t\tlateCount_r7 := 0\n'
    '\t\tvar minEp_r7 int64 = 0\n'
    '\t\tvar maxEp_r7 int64 = 0\n'
    '\t\tfor _, ar := range records {\n'
    '\t\t\tif ar.bucket == "late" {\n'
    '\t\t\t\tif lateCount_r7 == 0 {\n'
    '\t\t\t\t\tminEp_r7 = ar.lateCutoffEpoch\n'
    '\t\t\t\t\tmaxEp_r7 = ar.lateCutoffEpoch\n'
    '\t\t\t\t} else {\n'
    '\t\t\t\t\tif ar.lateCutoffEpoch < minEp_r7 { minEp_r7 = ar.lateCutoffEpoch }\n'
    '\t\t\t\t\tif ar.lateCutoffEpoch > maxEp_r7 { maxEp_r7 = ar.lateCutoffEpoch }\n'
    '\t\t\t\t}\n'
    '\t\t\t\tlateCount_r7++\n'
    '\t\t\t}\n'
    '\t\t}\n'
    '\t\tbuf.WriteString("  \\"late_cutoff_stats\\": {\\n")\n'
    '\t\tfmt.Fprintf(buf, "    \\"count\\": %d,\\n", lateCount_r7)\n'
    '\t\tfmt.Fprintf(buf, "    \\"min_cutoff_epoch\\": %d,\\n", minEp_r7)\n'
    '\t\tfmt.Fprintf(buf, "    \\"max_cutoff_epoch\\": %d\\n", maxEp_r7)\n'
    '\t\tbuf.WriteString("  },\\n")\n'
    '\t}\n'
)
src = src.replace(digest_anchor, digest_anchor + digest_addition, 1)

# 10. Rotation-aware `audit_log` + `sha256` emission in writeAuditDigest.
audit_log_anchor = '\tfmt.Fprintf(buf, "  \\"audit_log\\": \\"%s\\",\\n", jsonEscape(filepath.Base(auditPath)))\n'
if audit_log_anchor not in src:
    sys.exit("round_7 patch: writeAuditDigest audit_log anchor missing")
audit_log_replacement = (
    '\tif len(r7RotateSegments) > 1 {\n'
    '\t\tbuf.WriteString("  \\"audit_log\\": [")\n'
    '\t\tfor i, sp := range r7RotateSegments {\n'
    '\t\t\tif i > 0 { buf.WriteString(", ") }\n'
    '\t\t\tfmt.Fprintf(buf, "\\"%s\\"", jsonEscape(filepath.Base(sp)))\n'
    '\t\t}\n'
    '\t\tbuf.WriteString("],\\n")\n'
    '\t} else {\n'
    '\t\tfmt.Fprintf(buf, "  \\"audit_log\\": \\"%s\\",\\n", jsonEscape(filepath.Base(auditPath)))\n'
    '\t}\n'
)
src = src.replace(audit_log_anchor, audit_log_replacement, 1)

sha_anchor = '\tfmt.Fprintf(buf, "  \\"sha256\\": \\"%s\\"\\n", shaHex)\n'
if sha_anchor not in src:
    sys.exit("round_7 patch: writeAuditDigest sha256 anchor missing")
sha_replacement = (
    '\tif len(r7RotateSegments) > 1 {\n'
    '\t\tbuf.WriteString("  \\"sha256_segments\\": [")\n'
    '\t\tfor i, sp := range r7RotateSegments {\n'
    '\t\t\tif i > 0 { buf.WriteString(", ") }\n'
    '\t\t\tb, err := os.ReadFile(sp)\n'
    '\t\t\tif err != nil { return err }\n'
    '\t\t\tsumSeg := sha256.Sum256(b)\n'
    '\t\t\tfmt.Fprintf(buf, "\\"%s\\"", hex.EncodeToString(sumSeg[:]))\n'
    '\t\t}\n'
    '\t\tbuf.WriteString("]\\n")\n'
    '\t} else {\n'
    '\t\tfmt.Fprintf(buf, "  \\"sha256\\": \\"%s\\"\\n", shaHex)\n'
    '\t}\n'
)
src = src.replace(sha_anchor, sha_replacement, 1)

if src == orig:
    sys.exit("round_7 patch: no substitutions applied to ingest.go")

with open(path, "w") as f:
    f.write(src)
print("[round_7] ingest.go patched")
PYEOF

# --- Patch state.go: add FirstSeenEpoch field and emit it. ---
python3 - <<'PYEOF'
import sys
path = "/app/internal/pipeline/state.go"
with open(path, "r") as f:
    src = f.read()
orig = src

# 1. Add FirstSeenEpoch to statePendingPurchase struct.
struct_anchor = (
    'type statePendingPurchase struct {\n'
    '\tID        string  `json:"id"`\n'
    '\tTS        string  `json:"ts"`\n'
    '\tUser      string  `json:"user"`\n'
    '\tUSD       float64 `json:"usd"`\n'
    '\tOriginRun int     `json:"origin_run"`\n'
    '}\n'
)
if struct_anchor not in src:
    sys.exit("round_7 state.go patch: statePendingPurchase anchor missing")
new_struct = (
    'type statePendingPurchase struct {\n'
    '\tID             string  `json:"id"`\n'
    '\tTS             string  `json:"ts"`\n'
    '\tFirstSeenEpoch int64   `json:"first_seen_epoch"`\n'
    '\tUser           string  `json:"user"`\n'
    '\tUSD            float64 `json:"usd"`\n'
    '\tOriginRun      int     `json:"origin_run"`\n'
    '}\n'
)
src = src.replace(struct_anchor, new_struct, 1)

# 2. Emit first_seen_epoch in writeState between ts and user.
emit_anchor = (
    '\t\t\tfmt.Fprintf(buf, "      \\"id\\": \\"%s\\",\\n", p.ID)\n'
    '\t\t\tfmt.Fprintf(buf, "      \\"ts\\": \\"%s\\",\\n", p.TS)\n'
    '\t\t\tfmt.Fprintf(buf, "      \\"user\\": \\"%s\\",\\n", p.User)\n'
)
if emit_anchor not in src:
    sys.exit("round_7 state.go patch: writeState emit anchor missing")
new_emit = (
    '\t\t\tfmt.Fprintf(buf, "      \\"id\\": \\"%s\\",\\n", p.ID)\n'
    '\t\t\tfmt.Fprintf(buf, "      \\"ts\\": \\"%s\\",\\n", p.TS)\n'
    '\t\t\tfmt.Fprintf(buf, "      \\"first_seen_epoch\\": %d,\\n", p.FirstSeenEpoch)\n'
    '\t\t\tfmt.Fprintf(buf, "      \\"user\\": \\"%s\\",\\n", p.User)\n'
)
src = src.replace(emit_anchor, new_emit, 1)

if src == orig:
    sys.exit("round_7 state.go patch: no substitutions applied")

with open(path, "w") as f:
    f.write(src)
print("[round_7] state.go patched")
PYEOF

# Rebuild.
/usr/local/go/bin/go build -o /app/eventq ./cmd/eventq
echo "[round_7] build OK"
