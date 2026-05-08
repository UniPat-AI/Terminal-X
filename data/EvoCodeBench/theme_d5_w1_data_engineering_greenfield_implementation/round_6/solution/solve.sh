#!/bin/bash
# Round 6 — conflict: --dedup-policy <first-arrival|lex-largest-ts>
#
# Strategy: ensure Round 5's Go source is in place (running round_1 and round_5
# solves if needed), then patch /app/internal/pipeline/ingest.go in place to:
#   1. Parse --dedup-policy with closed-set validation + exact error message.
#   2. Extend auditRec with winner-arrival fields.
#   3. Replace winner-selection loop with a policy-aware choice:
#        lex-largest-ts (default) → unchanged Round 1 rule.
#        first-arrival            → smallest (shard, lineIdx) wins.
#   4. Emit "winner_arrival": {"shard": "...", "line": N} in audit-log
#      duplicate records when policy=first-arrival and reason=same_run.
#
# Everything else (state, digest, manifest, signature, rates, etc.) inherits
# from Round 5 unchanged.

set -euo pipefail

cd /app

# --- Ensure Round 5 source is present ---
# Terminal-bench mounts prior-round solves under a predictable path; when that
# mount is absent we look in a couple of fallback locations.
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
if [ ! -f /app/internal/pipeline/ingest.go ] || ! grep -q "eventq.manifest/v1" /app/internal/pipeline/ingest.go; then
    NEED_CHAIN=1
fi
if [ "$NEED_CHAIN" = "1" ]; then
    # Round 1 sets up go.mod, main.go, errors.go, money.go, query.go that later
    # rounds rely on without rewriting. Round 5 rewrites fx.go, state.go,
    # ingest.go to the final pre-Round-6 canonical source.
    ensure_round 1 || { echo "round_6: cannot locate round_1/solution/solve.sh" >&2; exit 1; }
    ensure_round 5 || { echo "round_6: cannot locate round_5/solution/solve.sh" >&2; exit 1; }
fi

# --- Patch ingest.go ---
python3 - <<'PYEOF'
import sys

path = "/app/internal/pipeline/ingest.go"
with open(path, "r") as f:
    src = f.read()
orig = src

# 1. Add --dedup-policy flag to the flag set.
flag_anchor = 'manifestSignature := fs.String("manifest-signature", "", "")\n'
if flag_anchor not in src:
    sys.exit("round_6 patch: flag anchor missing")
src = src.replace(
    flag_anchor,
    flag_anchor + '\tdedupPolicy := fs.String("dedup-policy", "lex-largest-ts", "")\n',
    1,
)

# 2. Validate --dedup-policy after Parse.
parse_block = (
    '\tif err := fs.Parse(args); err != nil {\n'
    '\t\treturn newUsageError(err.Error())\n'
    '\t}\n'
)
if parse_block not in src:
    sys.exit("round_6 patch: parse block anchor missing")
src = src.replace(
    parse_block,
    parse_block
    + '\tswitch *dedupPolicy {\n'
    '\tcase "first-arrival", "lex-largest-ts":\n'
    '\tdefault:\n'
    '\t\treturn newUsageError("ingest: --dedup-policy: must be one of {first-arrival, lex-largest-ts}")\n'
    '\t}\n'
    '\tdedupPolicyExplicit := false\n'
    '\tfs.Visit(func(f *flag.Flag) { if f.Name == "dedup-policy" { dedupPolicyExplicit = true } })\n',
    1,
)

# 3. Extend auditRec struct with winnerArrival fields.
struct_anchor = (
    '\tdupReason      string\n'
    '\trefID          string\n'
    '}\n'
)
if struct_anchor not in src:
    sys.exit("round_6 patch: auditRec anchor missing")
src = src.replace(
    struct_anchor,
    (
        '\tdupReason      string\n'
        '\trefID          string\n'
        '\twinnerHasArr   bool\n'
        '\twinnerArrShard string\n'
        '\twinnerArrLine  int\n'
        '}\n'
    ),
    1,
)

# 4. Replace the winner-selection + loser-marking block.
start_anchor = "\tbestIdx := map[string]int{}\n"
idx_start = src.find(start_anchor)
if idx_start < 0:
    sys.exit("round_6 patch: bestIdx start anchor missing")
end_anchor = (
    "\tvar dedupLosers []rejectItem\n"
    "\tvar survivors []event\n"
    "\tfor i, ev := range validated {\n"
    "\t\tif kept[i] {\n"
    "\t\t\tsurvivors = append(survivors, ev)\n"
    "\t\t} else {\n"
    "\t\t\tdedupLosers = append(dedupLosers, rejectItem{raw: ev.raw, mergedIdx: ev.mergedIdx, bucket: 3})\n"
    "\t\t\tif ar := auditByMerged[ev.mergedIdx]; ar != nil {\n"
    "\t\t\t\tar.bucket = \"duplicate\"\n"
    "\t\t\t\tar.dupReason = \"same_run\"\n"
    "\t\t\t}\n"
    "\t\t}\n"
    "\t}\n"
)
idx_end = src.find(end_anchor, idx_start)
if idx_end < 0:
    sys.exit("round_6 patch: end anchor missing")
block_end = idx_end + len(end_anchor)

new_block = (
    "\t// Round 6: winner selection is policy-driven.\n"
    "\t//   lex-largest-ts (default) — Round 1 rule preserved verbatim.\n"
    "\t//   first-arrival            — ts ignored; earliest (shard, lineIdx) wins.\n"
    "\tbestIdx := map[string]int{}\n"
    "\tfor i, ev := range validated {\n"
    "\t\tcur, ok := bestIdx[ev.ID]\n"
    "\t\tif !ok {\n"
    "\t\t\tbestIdx[ev.ID] = i\n"
    "\t\t\tcontinue\n"
    "\t\t}\n"
    "\t\tif *dedupPolicy == \"first-arrival\" {\n"
    "\t\t\tcs := validated[cur].shard\n"
    "\t\t\tcl := validated[cur].lineIdx\n"
    "\t\t\tif ev.shard < cs || (ev.shard == cs && ev.lineIdx < cl) {\n"
    "\t\t\t\tbestIdx[ev.ID] = i\n"
    "\t\t\t}\n"
    "\t\t} else {\n"
    "\t\t\tif ev.TS > validated[cur].TS {\n"
    "\t\t\t\tbestIdx[ev.ID] = i\n"
    "\t\t\t} else if ev.TS == validated[cur].TS && ev.mergedIdx < validated[cur].mergedIdx {\n"
    "\t\t\t\tbestIdx[ev.ID] = i\n"
    "\t\t\t}\n"
    "\t\t}\n"
    "\t}\n"
    "\tkept := make([]bool, len(validated))\n"
    "\twinnerByID := map[string]int{}\n"
    "\tfor id, i := range bestIdx {\n"
    "\t\tkept[i] = true\n"
    "\t\twinnerByID[id] = i\n"
    "\t}\n"
    "\tvar dedupLosers []rejectItem\n"
    "\tvar survivors []event\n"
    "\tfor i, ev := range validated {\n"
    "\t\tif kept[i] {\n"
    "\t\t\tsurvivors = append(survivors, ev)\n"
    "\t\t} else {\n"
    "\t\t\tloser := rejectItem{raw: ev.raw, mergedIdx: ev.mergedIdx, bucket: 3}\n"
    "\t\t\tif *dedupPolicy == \"first-arrival\" {\n"
    "\t\t\t\twi := winnerByID[ev.ID]\n"
    "\t\t\t\tloser.hasWinner = true\n"
    "\t\t\t\tloser.winnerShard = validated[wi].shard\n"
    "\t\t\t\tloser.winnerLine = validated[wi].lineIdx + 1\n"
    "\t\t\t}\n"
    "\t\t\tdedupLosers = append(dedupLosers, loser)\n"
    "\t\t\tif ar := auditByMerged[ev.mergedIdx]; ar != nil {\n"
    "\t\t\t\tar.bucket = \"duplicate\"\n"
    "\t\t\t\tar.dupReason = \"same_run\"\n"
    "\t\t\t\tif *dedupPolicy == \"first-arrival\" {\n"
    "\t\t\t\t\twi := winnerByID[ev.ID]\n"
    "\t\t\t\t\tar.winnerHasArr = true\n"
    "\t\t\t\t\tar.winnerArrShard = validated[wi].shard\n"
    "\t\t\t\t\tar.winnerArrLine = validated[wi].lineIdx + 1\n"
    "\t\t\t\t}\n"
    "\t\t\t}\n"
    "\t\t}\n"
    "\t}\n"
)
src = src[:idx_start] + new_block + src[block_end:]

# 5. Extend audit-log writer to emit winner_arrival for duplicate records
#    whose winnerHasArr flag is set.
dup_case_anchor = (
    '\t\tcase "duplicate":\n'
    '\t\t\tfmt.Fprintf(buf, ", \\"reason\\": \\"%s\\"", ar.dupReason)\n'
)
if dup_case_anchor not in src:
    sys.exit("round_6 patch: audit duplicate-case anchor missing")
src = src.replace(
    dup_case_anchor,
    (
        '\t\tcase "duplicate":\n'
        '\t\t\tfmt.Fprintf(buf, ", \\"reason\\": \\"%s\\"", ar.dupReason)\n'
        '\t\t\tif ar.winnerHasArr {\n'
        '\t\t\t\tfmt.Fprintf(buf, ", \\"winner_arrival\\": {\\"shard\\": \\"%s\\", \\"line\\": %d}", jsonEscape(ar.winnerArrShard), ar.winnerArrLine)\n'
        '\t\t\t}\n'
    ),
    1,
)

# 6. Extend rejectItem struct with winner-shard/line fields used by
#    the policy-aware writeRejects (first-arrival only).
rej_struct_anchor = (
    'type rejectItem struct {\n'
    '\traw       string\n'
    '\tmergedIdx int\n'
    '\tbucket    int\n'
    '}\n'
)
if rej_struct_anchor not in src:
    sys.exit("round_6 patch: rejectItem struct anchor missing")
src = src.replace(
    rej_struct_anchor,
    (
        'type rejectItem struct {\n'
        '\traw         string\n'
        '\tmergedIdx   int\n'
        '\tbucket      int\n'
        '\thasWinner   bool\n'
        '\twinnerShard string\n'
        '\twinnerLine  int\n'
        '}\n'
    ),
    1,
)

# 7. Replace writeRejects with a policy-aware variant that appends two
#    tab-separated trailing columns when first-arrival is active. Default
#    behavior (backwards-compat) is unchanged.
old_write_rejects = (
    'func writeRejects(path string, items []rejectItem) error {\n'
    '\tvar data []byte\n'
    '\tfor _, it := range items {\n'
    '\t\tdata = append(data, it.raw...)\n'
    '\t\tdata = append(data, \'\\n\')\n'
    '\t}\n'
    '\treturn os.WriteFile(path, data, 0644)\n'
    '}\n'
)
if old_write_rejects not in src:
    sys.exit("round_6 patch: writeRejects anchor missing")
new_write_rejects = (
    'func writeRejects(path string, items []rejectItem, firstArrival bool) error {\n'
    '\tvar data []byte\n'
    '\tfor _, it := range items {\n'
    '\t\tdata = append(data, it.raw...)\n'
    '\t\tif firstArrival {\n'
    '\t\t\tdata = append(data, \'\\t\')\n'
    '\t\t\tif it.hasWinner {\n'
    '\t\t\t\tdata = append(data, it.winnerShard...)\n'
    '\t\t\t\tdata = append(data, \'\\t\')\n'
    '\t\t\t\tdata = append(data, []byte(fmt.Sprintf(\"%d\", it.winnerLine))...)\n'
    '\t\t\t} else {\n'
    '\t\t\t\tdata = append(data, \'-\')\n'
    '\t\t\t\tdata = append(data, \'\\t\')\n'
    '\t\t\t\tdata = append(data, \'-\')\n'
    '\t\t\t}\n'
    '\t\t}\n'
    '\t\tdata = append(data, \'\\n\')\n'
    '\t}\n'
    '\treturn os.WriteFile(path, data, 0644)\n'
    '}\n'
)
src = src.replace(old_write_rejects, new_write_rejects, 1)

# 8. Update the call site to pass the first-arrival boolean.
old_call = '\tif err := writeRejects(*rejects, allRejects); err != nil {\n'
new_call = '\tif err := writeRejects(*rejects, allRejects, *dedupPolicy == "first-arrival"); err != nil {\n'
if old_call not in src:
    sys.exit("round_6 patch: writeRejects call anchor missing")
src = src.replace(old_call, new_call, 1)

# 9. Compute duplicate-group policy stats (Round 6 final bump). Insert a block
#    right after the winner selection that scans each duplicate group and
#    classifies it by same_shard / cross_shard / line_tiebreak. Stored in
#    package-level vars read later by writeAuditDigest.
pkg_vars = (
    'var r6DedupPolicyActive bool\n'
    'var r6DedupPolicyName string\n'
    'var r6DupSameShard int\n'
    'var r6DupCrossShard int\n'
    'var r6DupLineTiebreak int\n'
    '\n'
)
# Place the package-level vars right after the package statement block; use the
# first occurrence of "import (" as an anchor and prepend just after its closing.
import_anchor = 'import (\n'
i_import = src.find(import_anchor)
if i_import < 0:
    sys.exit("round_6 patch: import anchor missing")
i_import_close = src.find('\n)\n', i_import)
if i_import_close < 0:
    sys.exit("round_6 patch: import close anchor missing")
inject_at = i_import_close + len('\n)\n')
src = src[:inject_at] + '\n' + pkg_vars + src[inject_at:]

# After winner selection, compute the stats. Anchor immediately after the
# kept/winnerByID population loop emitted in step 4.
stats_anchor = (
    "\tkept := make([]bool, len(validated))\n"
    "\twinnerByID := map[string]int{}\n"
    "\tfor id, i := range bestIdx {\n"
    "\t\tkept[i] = true\n"
    "\t\twinnerByID[id] = i\n"
    "\t}\n"
)
if stats_anchor not in src:
    sys.exit("round_6 patch: stats anchor missing")
stats_block = (
    "\t// Round 6 final: duplicate-group policy stats.\n"
    "\tgroupShards := map[string]map[string]bool{}\n"
    "\tgroupSize := map[string]int{}\n"
    "\tfor _, ev := range validated {\n"
    "\t\tgroupSize[ev.ID]++\n"
    "\t\tif groupShards[ev.ID] == nil {\n"
    "\t\t\tgroupShards[ev.ID] = map[string]bool{}\n"
    "\t\t}\n"
    "\t\tgroupShards[ev.ID][ev.shard] = true\n"
    "\t}\n"
    "\tr6DedupPolicyActive = dedupPolicyExplicit\n"
    "\tr6DedupPolicyName = *dedupPolicy\n"
    "\tr6DupSameShard = 0\n"
    "\tr6DupCrossShard = 0\n"
    "\tr6DupLineTiebreak = 0\n"
    "\tfor id, sz := range groupSize {\n"
    "\t\tif sz < 2 {\n"
    "\t\t\tcontinue\n"
    "\t\t}\n"
    "\t\tif len(groupShards[id]) > 1 {\n"
    "\t\t\tr6DupCrossShard++\n"
    "\t\t} else {\n"
    "\t\t\tr6DupSameShard++\n"
    "\t\t\tif *dedupPolicy == \"first-arrival\" {\n"
    "\t\t\t\tr6DupLineTiebreak++\n"
    "\t\t\t} else {\n"
    "\t\t\t\twinner := validated[bestIdx[id]]\n"
    "\t\t\t\ttiedAtWinningTS := 0\n"
    "\t\t\t\tfor _, ev := range validated {\n"
    "\t\t\t\t\tif ev.ID == id && ev.TS == winner.TS {\n"
    "\t\t\t\t\t\ttiedAtWinningTS++\n"
    "\t\t\t\t\t}\n"
    "\t\t\t\t}\n"
    "\t\t\t\tif tiedAtWinningTS >= 2 {\n"
    "\t\t\t\t\tr6DupLineTiebreak++\n"
    "\t\t\t\t}\n"
    "\t\t\t}\n"
    "\t\t}\n"
    "\t}\n"
)
src = src.replace(stats_anchor, stats_anchor + stats_block, 1)

# 10. Emit dedup_policy_stats block in writeAuditDigest when policy is active.
#     Place after the existing resolved_against ... closing brace and before
#     the "fx_fallback_stats" block, so the final digest key order remains
#     ..., resolved_against, dedup_policy_stats, fx_fallback_stats, rates_digest, sha256.
digest_anchor = (
    '\tbuf.WriteString("  \\"resolved_against\\": {\\n")\n'
    '\tfmt.Fprintf(buf, "    \\"current_run\\": %d,\\n", raCurrent)\n'
    '\tfmt.Fprintf(buf, "    \\"carry_over\\": %d,\\n", raCarry)\n'
    '\tfmt.Fprintf(buf, "    \\"null\\": %d\\n", raNull)\n'
    '\tbuf.WriteString("  },\\n")\n'
)
if digest_anchor not in src:
    sys.exit("round_6 patch: digest resolved_against anchor missing")
digest_addition = (
    '\tif r6DedupPolicyActive {\n'
    '\t\tbuf.WriteString("  \\"dedup_policy_stats\\": {\\n")\n'
    '\t\tfmt.Fprintf(buf, "    \\"policy\\": \\"%s\\",\\n", r6DedupPolicyName)\n'
    '\t\tfmt.Fprintf(buf, "    \\"duplicate_winners_same_shard\\": %d,\\n", r6DupSameShard)\n'
    '\t\tfmt.Fprintf(buf, "    \\"duplicate_winners_cross_shard\\": %d,\\n", r6DupCrossShard)\n'
    '\t\tfmt.Fprintf(buf, "    \\"duplicate_winners_line_tiebreak\\": %d\\n", r6DupLineTiebreak)\n'
    '\t\tbuf.WriteString("  },\\n")\n'
    '\t}\n'
)
src = src.replace(digest_anchor, digest_anchor + digest_addition, 1)

if src == orig:
    sys.exit("round_6 patch: no substitutions applied")

with open(path, "w") as f:
    f.write(src)
print("[round_6] ingest.go patched")
PYEOF

# Rebuild.
/usr/local/go/bin/go build -o /app/eventq ./cmd/eventq
echo "[round_6] build OK"
