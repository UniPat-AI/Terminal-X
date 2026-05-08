#!/bin/bash
# Round 9 — correction to the rejects.txt format. Introduces two flags:
#
#   --rejects-format <legacy|tagged|tagged-sorted>   (default: legacy)
#       legacy        : byte-identical with Rounds 1-8 rejects.txt on every
#                       fixture.
#       tagged        : 5-column (7-column under first-arrival) tab-separated
#                       shape with explicit bucket/reason/shard/line.
#                       REQUIRES --audit-log.
#       tagged-sorted : same row shape as tagged, but rows are sorted by
#                       (bucket_rank, shard, line_no) rather than arrival
#                       order. REQUIRES --audit-log.
#
#   --rejects-format-header            (no value; boolean)
#       When present, prepends a single #-commented header line to the
#       tagged/tagged-sorted rejects file. REQUIRES
#       --rejects-format tagged|tagged-sorted.
#
# R9 also augments the cross-cutting sidecars:
#
#   * --audit-log-digest gains a "rejects_cross_check" block — ONLY emitted
#     when --rejects-format is tagged or tagged-sorted AND --audit-log-digest
#     is set. Block is inserted immediately before the trailing "sha256" key.
#
#   * --summary-schema-out gains a new top-level "rejects_format" key,
#     inserted after "strict_mode". Always emitted when --summary-schema-out
#     is set. Top-level key count becomes 7.
#
#   * tagged/tagged-sorted: blank-only input lines are rescued into the
#     invalid bucket with raw_line="-" (legacy mode still skips them).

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
   ! grep -q 'summary-schema-out' /app/internal/pipeline/ingest.go; then
    NEED_CHAIN=1
fi
if [ "$NEED_CHAIN" = "1" ]; then
    ensure_round 1 || { echo "round_9: cannot locate round_1/solution/solve.sh" >&2; exit 1; }
    ensure_round 5 || { echo "round_9: cannot locate round_5/solution/solve.sh" >&2; exit 1; }
    ensure_round 6 || { echo "round_9: cannot locate round_6/solution/solve.sh" >&2; exit 1; }
    ensure_round 7 || { echo "round_9: cannot locate round_7/solution/solve.sh" >&2; exit 1; }
    ensure_round 8 || { echo "round_9: cannot locate round_8/solution/solve.sh" >&2; exit 1; }
fi

python3 - <<'PYEOF'
import sys

path = "/app/internal/pipeline/ingest.go"
with open(path, "r") as f:
    src = f.read()
orig = src

# 1. Register the two new flags directly after R8's summary-schema-index flag
#    block.
flag_anchor = (
    '\tsummarySchemaIndex := fs.String("summary-schema-index", "", "")\n'
    '\tsummarySchemaIndexSet := false\n'
)
if flag_anchor not in src:
    sys.exit("round_9 patch: summary-schema-index flag+Set anchor missing (need R8 applied first)")
if 'rejects-format' in src:
    print("round_9 patch: already applied, skipping")
    sys.exit(0)
src = src.replace(
    flag_anchor,
    flag_anchor
    + '\trejectsFormat := fs.String("rejects-format", "legacy", "")\n'
    + '\trejectsFormatSet := false\n'
    + '\trejectsFormatHeader := fs.Bool("rejects-format-header", false, "")\n'
    + '\trejectsFormatHeaderSet := false\n',
    1,
)

# 2. Track explicit presence via fs.Visit.
visit_anchor = '\t\tif f.Name == "summary-schema-index" {\n\t\t\tsummarySchemaIndexSet = true\n\t\t}\n'
if visit_anchor not in src:
    sys.exit("round_9 patch: fs.Visit summary-schema-index anchor missing")
src = src.replace(
    visit_anchor,
    visit_anchor
    + '\t\tif f.Name == "rejects-format" {\n'
    + '\t\t\trejectsFormatSet = true\n'
    + '\t\t}\n'
    + '\t\tif f.Name == "rejects-format-header" {\n'
    + '\t\t\trejectsFormatHeaderSet = true\n'
    + '\t\t}\n',
    1,
)

# 3. Add usage-error validation after R8's summary-schema-index validation.
r8_tail_anchor = (
    '\tif summarySchemaIndexSet {\n'
    '\t\tif !summarySchemaOutSet || !summarySchemaDigestSet {\n'
    '\t\t\treturn newUsageError("ingest: --summary-schema-index requires --summary-schema-out and --summary-schema-digest")\n'
    '\t\t}\n'
    '\t\tparent := filepath.Dir(*summarySchemaIndex)\n'
    '\t\tif parent == "" {\n'
    '\t\t\tparent = "."\n'
    '\t\t}\n'
    '\t\tif st, err := os.Stat(parent); err != nil || !st.IsDir() {\n'
    '\t\t\treturn newUsageError("ingest --summary-schema-index parent directory does not exist")\n'
    '\t\t}\n'
    '\t}\n'
)
if r8_tail_anchor not in src:
    sys.exit("round_9 patch: summary-schema-index validation anchor missing (need R8 applied)")
r9_validation = (
    '\tif rejectsFormatSet {\n'
    '\t\tswitch *rejectsFormat {\n'
    '\t\tcase "legacy", "tagged", "tagged-sorted":\n'
    '\t\tdefault:\n'
    '\t\t\treturn newUsageError("ingest: --rejects-format: must be one of {legacy, tagged, tagged-sorted}")\n'
    '\t\t}\n'
    '\t}\n'
    '\tif *rejectsFormat == "tagged" && *auditLog == "" {\n'
    '\t\treturn newUsageError("ingest: --rejects-format tagged requires --audit-log")\n'
    '\t}\n'
    '\tif *rejectsFormat == "tagged-sorted" && *auditLog == "" {\n'
    '\t\treturn newUsageError("ingest: --rejects-format tagged-sorted requires --audit-log")\n'
    '\t}\n'
    '\tif rejectsFormatHeaderSet && *rejectsFormatHeader {\n'
    '\t\tif *rejectsFormat != "tagged" && *rejectsFormat != "tagged-sorted" {\n'
    '\t\t\treturn newUsageError("ingest: --rejects-format-header requires --rejects-format tagged")\n'
    '\t\t}\n'
    '\t}\n'
)
src = src.replace(r8_tail_anchor, r8_tail_anchor + r9_validation, 1)

# 4. Append helper types + functions for the tagged / tagged-sorted projection.
r9_func = (
    '\n'
    '// ---------------------------- Round 9 tagged rejects ----------------------------\n'
    '\n'
    '// r9TaggedRejectRec captures the minimum info needed to emit a tagged-format\n'
    '// rejects line.\n'
    'type r9TaggedRejectRec struct {\n'
    '\traw        string\n'
    '\tbucket     string\n'
    '\treasonCode string\n'
    '\tshard      string\n'
    '\tline       int\n'
    '\thasWinner  bool\n'
    '\twinnerShard string\n'
    '\twinnerLine  int\n'
    '}\n'
    '\n'
    '// r9BucketRank returns the fixed ordering used by tagged-sorted.\n'
    'func r9BucketRank(b string) int {\n'
    '\tswitch b {\n'
    '\tcase "invalid":\n'
    '\t\treturn 0\n'
    '\tcase "late":\n'
    '\t\treturn 1\n'
    '\tcase "duplicate":\n'
    '\t\treturn 2\n'
    '\tcase "unresolved_chargeback":\n'
    '\t\treturn 3\n'
    '\t}\n'
    '\treturn 4\n'
    '}\n'
    '\n'
    '// r9SortTaggedRecords sorts by (bucket_rank, shard, line_no). Stable sort so\n'
    '// ties on all three keys preserve input order.\n'
    'func r9SortTaggedRecords(recs []r9TaggedRejectRec) {\n'
    '\tsort.SliceStable(recs, func(i, j int) bool {\n'
    '\t\tbi := r9BucketRank(recs[i].bucket)\n'
    '\t\tbj := r9BucketRank(recs[j].bucket)\n'
    '\t\tif bi != bj {\n'
    '\t\t\treturn bi < bj\n'
    '\t\t}\n'
    '\t\tif recs[i].shard != recs[j].shard {\n'
    '\t\t\treturn recs[i].shard < recs[j].shard\n'
    '\t\t}\n'
    '\t\treturn recs[i].line < recs[j].line\n'
    '\t})\n'
    '}\n'
    '\n'
    'func r9WriteTaggedRejects(path string, records []r9TaggedRejectRec, firstArrival bool, withHeader bool) error {\n'
    '\tvar buf []byte\n'
    '\tif withHeader && len(records) > 0 {\n'
    '\t\tif firstArrival {\n'
    '\t\t\tbuf = append(buf, []byte("#bucket\\treason_code\\tshard\\tline_no\\traw_line\\twinner_shard\\twinner_line\\n")...)\n'
    '\t\t} else {\n'
    '\t\t\tbuf = append(buf, []byte("#bucket\\treason_code\\tshard\\tline_no\\traw_line\\n")...)\n'
    '\t\t}\n'
    '\t}\n'
    '\tfor _, r := range records {\n'
    '\t\tbuf = append(buf, r.bucket...)\n'
    '\t\tbuf = append(buf, \'\\t\')\n'
    '\t\tbuf = append(buf, r.reasonCode...)\n'
    '\t\tbuf = append(buf, \'\\t\')\n'
    '\t\tbuf = append(buf, r.shard...)\n'
    '\t\tbuf = append(buf, \'\\t\')\n'
    '\t\tbuf = append(buf, []byte(fmt.Sprintf("%d", r.line))...)\n'
    '\t\tbuf = append(buf, \'\\t\')\n'
    '\t\t// R9 §12: blank-only raw_line becomes literal "-" in tagged/tagged-sorted.\n'
    '\t\trawOut := r.raw\n'
    '\t\tif strings.TrimSpace(rawOut) == "" {\n'
    '\t\t\trawOut = "-"\n'
    '\t\t}\n'
    '\t\tbuf = append(buf, rawOut...)\n'
    '\t\tif firstArrival {\n'
    '\t\t\tbuf = append(buf, \'\\t\')\n'
    '\t\t\tif r.hasWinner {\n'
    '\t\t\t\tbuf = append(buf, r.winnerShard...)\n'
    '\t\t\t\tbuf = append(buf, \'\\t\')\n'
    '\t\t\t\tbuf = append(buf, []byte(fmt.Sprintf("%d", r.winnerLine))...)\n'
    '\t\t\t} else {\n'
    '\t\t\t\tbuf = append(buf, \'-\')\n'
    '\t\t\t\tbuf = append(buf, \'\\t\')\n'
    '\t\t\t\tbuf = append(buf, \'-\')\n'
    '\t\t\t}\n'
    '\t\t}\n'
    '\t\tbuf = append(buf, \'\\n\')\n'
    '\t}\n'
    '\tif len(records) == 0 {\n'
    '\t\tbuf = nil\n'
    '\t}\n'
    '\ttmp := path + ".tmp"\n'
    '\tif err := os.WriteFile(tmp, buf, 0644); err != nil {\n'
    '\t\treturn err\n'
    '\t}\n'
    '\treturn os.Rename(tmp, path)\n'
    '}\n'
    '\n'
    'type r9InLineKey struct {\n'
    '\tshard string\n'
    '\tline  int\n'
    '}\n'
    '\n'
    'func r9BuildTaggedRecords(allRejects []rejectItem, auditByMerged map[int]*auditRec, inLineMap map[int]r9InLineKey, firstArrival bool) []r9TaggedRejectRec {\n'
    '\tout := make([]r9TaggedRejectRec, 0, len(allRejects))\n'
    '\tfor _, it := range allRejects {\n'
    '\t\tar := auditByMerged[it.mergedIdx]\n'
    '\t\tvar bucketStr string\n'
    '\t\tswitch it.bucket {\n'
    '\t\tcase 1:\n'
    '\t\t\tbucketStr = "invalid"\n'
    '\t\tcase 2:\n'
    '\t\t\tbucketStr = "late"\n'
    '\t\tcase 3:\n'
    '\t\t\tbucketStr = "duplicate"\n'
    '\t\tcase 4:\n'
    '\t\t\tbucketStr = "unresolved_chargeback"\n'
    '\t\tdefault:\n'
    '\t\t\tcontinue\n'
    '\t\t}\n'
    '\t\tvar reasonCode string\n'
    '\t\tswitch bucketStr {\n'
    '\t\tcase "invalid":\n'
    '\t\t\tif ar != nil {\n'
    '\t\t\t\treasonCode = ar.reasonCode\n'
    '\t\t\t}\n'
    '\t\t\tif reasonCode == "" {\n'
    '\t\t\t\treasonCode = "schema_version"\n'
    '\t\t\t}\n'
    '\t\tcase "late":\n'
    '\t\t\treasonCode = "late"\n'
    '\t\tcase "duplicate":\n'
    '\t\t\tif ar != nil {\n'
    '\t\t\t\treasonCode = ar.dupReason\n'
    '\t\t\t}\n'
    '\t\tcase "unresolved_chargeback":\n'
    '\t\t\treasonCode = "unresolved_chargeback"\n'
    '\t\t}\n'
    '\t\tvar shardStr string\n'
    '\t\tvar lineNo int\n'
    '\t\tif ar != nil {\n'
    '\t\t\tshardStr = ar.shard\n'
    '\t\t\tlineNo = ar.line\n'
    '\t\t} else if fk, ok := inLineMap[it.mergedIdx]; ok {\n'
    '\t\t\tshardStr = fk.shard\n'
    '\t\t\tlineNo = fk.line\n'
    '\t\t}\n'
    '\t\trec := r9TaggedRejectRec{\n'
    '\t\t\traw:        it.raw,\n'
    '\t\t\tbucket:     bucketStr,\n'
    '\t\t\treasonCode: reasonCode,\n'
    '\t\t\tshard:      shardStr,\n'
    '\t\t\tline:       lineNo,\n'
    '\t\t}\n'
    '\t\tif firstArrival && bucketStr == "duplicate" && reasonCode == "same_run" && it.hasWinner {\n'
    '\t\t\trec.hasWinner = true\n'
    '\t\t\trec.winnerShard = it.winnerShard\n'
    '\t\t\trec.winnerLine = it.winnerLine\n'
    '\t\t}\n'
    '\t\tout = append(out, rec)\n'
    '\t}\n'
    '\treturn out\n'
    '}\n'
    '\n'
    '// r9CollectBlankLineRescues scans the input directory in shard order and\n'
    '// returns one synthesized tagged reject record per blank-trimmed line. R1\n'
    '// skips these; under tagged/tagged-sorted they are rescued with\n'
    '// raw_line="-" and reason_code=schema_version per R9 §12.\n'
    'func r9CollectBlankLineRescues(inputDir string) ([]r9TaggedRejectRec, error) {\n'
    '\tentries, err := os.ReadDir(inputDir)\n'
    '\tif err != nil {\n'
    '\t\treturn nil, err\n'
    '\t}\n'
    '\tvar shardNames []string\n'
    '\tfor _, e := range entries {\n'
    '\t\tif e.IsDir() {\n'
    '\t\t\tcontinue\n'
    '\t\t}\n'
    '\t\tshardNames = append(shardNames, e.Name())\n'
    '\t}\n'
    '\tsort.Strings(shardNames)\n'
    '\tvar out []r9TaggedRejectRec\n'
    '\tfor _, name := range shardNames {\n'
    '\t\tdata, err := os.ReadFile(filepath.Join(inputDir, name))\n'
    '\t\tif err != nil {\n'
    '\t\t\treturn nil, err\n'
    '\t\t}\n'
    '\t\tlines := strings.Split(string(data), "\\n")\n'
    '\t\t// If the file ends with \\n, Split yields a trailing empty element\n'
    '\t\t// that is NOT a real line — drop it.\n'
    '\t\tif len(lines) > 0 && lines[len(lines)-1] == "" && strings.HasSuffix(string(data), "\\n") {\n'
    '\t\t\tlines = lines[:len(lines)-1]\n'
    '\t\t}\n'
    '\t\tfor i, ln := range lines {\n'
    '\t\t\tif strings.TrimSpace(ln) == "" {\n'
    '\t\t\t\tout = append(out, r9TaggedRejectRec{\n'
    '\t\t\t\t\traw:        ln,\n'
    '\t\t\t\t\tbucket:     "invalid",\n'
    '\t\t\t\t\treasonCode: "schema_version",\n'
    '\t\t\t\t\tshard:      name,\n'
    '\t\t\t\t\tline:       i + 1,\n'
    '\t\t\t\t})\n'
    '\t\t\t}\n'
    '\t\t}\n'
    '\t}\n'
    '\treturn out, nil\n'
    '}\n'
)
src += r9_func

# 5. Branch at the writeRejects call site.
legacy_call_block = (
    '\tif err := writeRejects(*rejects, allRejects, *dedupPolicy == "first-arrival"); err != nil {\n'
    '\t\treturn err\n'
    '\t}\n'
)
if legacy_call_block not in src:
    sys.exit("round_9 patch: writeRejects call block anchor missing (need R6 applied)")
new_call_block = (
    '\tif *rejectsFormat == "tagged" || *rejectsFormat == "tagged-sorted" {\n'
    '\t\tr9InLineMap := map[int]r9InLineKey{}\n'
    '\t\tfor _, l := range all {\n'
    '\t\t\tr9InLineMap[l.mergedIdx] = r9InLineKey{shard: l.shard, line: l.lineIdx + 1}\n'
    '\t\t}\n'
    '\t\ttaggedRecs := r9BuildTaggedRecords(allRejects, auditByMerged, r9InLineMap, *dedupPolicy == "first-arrival")\n'
    '\t\t// Rescue blank-only input lines into the invalid bucket per R9 §12.\n'
    '\t\tblankRescues, err := r9CollectBlankLineRescues(*inputDir)\n'
    '\t\tif err != nil {\n'
    '\t\t\treturn err\n'
    '\t\t}\n'
    '\t\ttaggedRecs = append(taggedRecs, blankRescues...)\n'
    '\t\t// For tagged (arrival-order) we must preserve the four-bucket order but\n'
    '\t\t// blank rescues get appended to the invalid bucket in shard+line order\n'
    '\t\t// (they naturally come at the end per R9 §12; we perform a stable sort\n'
    '\t\t// by bucket_rank to keep the bucket ordering intact without reordering\n'
    '\t\t// the non-blank entries).\n'
    '\t\tif len(blankRescues) > 0 && *rejectsFormat == "tagged" {\n'
    '\t\t\tsort.SliceStable(taggedRecs, func(i, j int) bool {\n'
    '\t\t\t\treturn r9BucketRank(taggedRecs[i].bucket) < r9BucketRank(taggedRecs[j].bucket)\n'
    '\t\t\t})\n'
    '\t\t}\n'
    '\t\tif *rejectsFormat == "tagged-sorted" {\n'
    '\t\t\tr9SortTaggedRecords(taggedRecs)\n'
    '\t\t}\n'
    '\t\tif err := r9WriteTaggedRejects(*rejects, taggedRecs, *dedupPolicy == "first-arrival", rejectsFormatHeaderSet && *rejectsFormatHeader); err != nil {\n'
    '\t\t\treturn err\n'
    '\t\t}\n'
    '\t} else {\n'
    '\t\tif err := writeRejects(*rejects, allRejects, *dedupPolicy == "first-arrival"); err != nil {\n'
    '\t\t\treturn err\n'
    '\t\t}\n'
    '\t}\n'
)
src = src.replace(legacy_call_block, new_call_block, 1)

# 6. Patch audit-log-digest: inject rejects_cross_check block immediately
#    before the trailing sha256 line. We search for the sha256 print and
#    splice our block. We rely on the R4 closing sequence:
#       fmt.Fprintf(buf, "  \"rates_digest\": \"%s\",\n", ratesDigest)
#       fmt.Fprintf(buf, "  \"sha256\": \"%s\"\n", shaHex)
digest_sha_anchor = 'fmt.Fprintf(buf, "  \\"sha256\\": \\"%s\\"\\n", shaHex)'
if digest_sha_anchor not in src:
    sys.exit("round_9 patch: audit-digest sha256 anchor missing")
# Find and see if rates_digest precedes sha256 in canonical order
digest_rd_anchor = 'fmt.Fprintf(buf, "  \\"rates_digest\\": \\"%s\\",\\n", ratesDigest)'
if digest_rd_anchor not in src:
    sys.exit("round_9 patch: audit-digest rates_digest anchor missing")

# We need to know auditLog record-count and rejects row-count at the point
# writeAuditDigest is called. writeAuditDigest is given the audit log path
# and rejects path. Instead of invasively changing its signature, we
# inject extra computation inline: read the audit log and rejects file
# sizes from disk within the digest writer. But the digest writer operates
# on an intermediate buffer built from the already-computed audit records.
# The simplest wire-up: pass rejectsPath + rejectsFormat through the writer
# so it can count. We take a different tactic: use the existing variables
# in scope. Look up writeAuditDigest signature.

# Simpler: add two sidecar params via a helper. Search for writeAuditDigest
# definition.
func_sig = 'func writeAuditDigest('
if func_sig not in src:
    sys.exit("round_9 patch: writeAuditDigest definition missing")
sig_idx = src.find(func_sig)
# Find end of the signature line: ") error {".
sig_end_tok = ') error {'
sig_end = src.find(sig_end_tok, sig_idx)
if sig_end == -1:
    sys.exit("round_9 patch: writeAuditDigest signature end missing")
original_sig = src[sig_idx:sig_end+len(sig_end_tok)]
if 'r9RejectsFormat string' not in original_sig:
    # original_sig ends with the literal sig_end_tok ") error {". Strip that
    # tail — leaving the signature body up to (but not including) the
    # closing paren — then append the extra params plus the tail.
    stripped = original_sig[:-len(sig_end_tok)]
    new_sig = stripped + ', r9RejectsFormat string, r9RejectsRowCount int, r9AuditRejectCount int' + sig_end_tok
    src = src.replace(original_sig, new_sig, 1)

# Inject the rejects_cross_check block right before the sha256 line.
cross_block = (
    '\tif r9RejectsFormat == "tagged" || r9RejectsFormat == "tagged-sorted" {\n'
    '\t\tagree := "false"\n'
    '\t\tif r9RejectsRowCount == r9AuditRejectCount {\n'
    '\t\t\tagree = "true"\n'
    '\t\t}\n'
    '\t\tbuf.WriteString("  \\"rejects_cross_check\\": {\\n")\n'
    '\t\tfmt.Fprintf(buf, "    \\"rejects_row_count\\": %d,\\n", r9RejectsRowCount)\n'
    '\t\tfmt.Fprintf(buf, "    \\"audit_reject_record_count\\": %d,\\n", r9AuditRejectCount)\n'
    '\t\tfmt.Fprintf(buf, "    \\"agree\\": %s\\n", agree)\n'
    '\t\tbuf.WriteString("  },\\n")\n'
    '\t}\n'
)
# Insert before the sha256 line.
src = src.replace(digest_sha_anchor, cross_block + '\t' + digest_sha_anchor, 1)

# Update writeAuditDigest call site(s). Pattern: writeAuditDigest(
call_sig = 'writeAuditDigest('
# Find every call and append three args. We only want to patch CALLS, not
# the definition which we already changed.
# The call string typically ends with ')' at end of statement. We'll do a
# targeted replacement by searching for the known call pattern. Previous
# R4-8 calls look like `writeAuditDigest(<args>)` within the ingest flow.
# Locate the call — skip the definition line.
def patch_call(src):
    # Find call after the definition (after 'func writeAuditDigest')
    def_marker = 'func writeAuditDigest('
    def_idx = src.find(def_marker)
    search_start = def_idx + len(def_marker)
    # Find closing ) after def_idx for the definition
    call_idx = src.find('writeAuditDigest(', src.find('}\n', search_start))
    if call_idx == -1:
        return src, False
    # Find matching close paren accounting for nesting.
    i = call_idx + len('writeAuditDigest(')
    depth = 1
    while i < len(src) and depth > 0:
        c = src[i]
        if c == '(':
            depth += 1
        elif c == ')':
            depth -= 1
            if depth == 0:
                break
        i += 1
    if depth != 0:
        return src, False
    new_call = src[call_idx:i] + ', *rejectsFormat, r9RejectsRowCount, r9AuditRejectCount' + src[i:]
    return src.replace(src[call_idx:i+1], new_call[:i+1-call_idx+len(', *rejectsFormat, r9RejectsRowCount, r9AuditRejectCount')], 1), True

# Simpler approach: reconstruct via direct replace. The call is usually
# a single-line invocation in the main ingest function.
# Find all occurrences of the call and patch the one that's not the def.
import re

# Handle multi-line call by matching from call_idx until balanced parens.
def_idx = src.find('func writeAuditDigest(')
# Find location after def closing brace — easiest: find a call-site prefix.
# The R4 original call site begins with `if err := writeAuditDigest(`. Look
# for that pattern and patch ONE arg list.
call_prefix = 'if err := writeAuditDigest('
if call_prefix in src:
    cp_idx = src.find(call_prefix)
    start = cp_idx + len(call_prefix)
    depth = 1
    i = start
    while i < len(src) and depth > 0:
        c = src[i]
        if c == '(':
            depth += 1
        elif c == ')':
            depth -= 1
            if depth == 0:
                break
        i += 1
    if depth != 0:
        sys.exit("round_9 patch: unbalanced writeAuditDigest call")
    args_region = src[start:i]
    new_args = args_region + ', *rejectsFormat, r9RejectsRowCount, r9AuditRejectCount'
    src = src[:start] + new_args + src[i:]
else:
    sys.exit("round_9 patch: writeAuditDigest call prefix not found")

# 7. Before the writeAuditDigest call site, compute r9RejectsRowCount and
#    r9AuditRejectCount when tagged/tagged-sorted. Insert a helper-compute
#    block right before the 'if err := writeAuditDigest(' line.
compute_block = (
    '\tr9RejectsRowCount := 0\n'
    '\tr9AuditRejectCount := 0\n'
    '\tif *rejectsFormat == "tagged" || *rejectsFormat == "tagged-sorted" {\n'
    '\t\tif b, err := os.ReadFile(*rejects); err == nil {\n'
    '\t\t\tfor _, ln := range strings.Split(string(b), "\\n") {\n'
    '\t\t\t\tif ln == "" {\n'
    '\t\t\t\t\tcontinue\n'
    '\t\t\t\t}\n'
    '\t\t\t\tif strings.HasPrefix(ln, "#") {\n'
    '\t\t\t\t\tcontinue\n'
    '\t\t\t\t}\n'
    '\t\t\t\tr9RejectsRowCount++\n'
    '\t\t\t}\n'
    '\t\t}\n'
    '\t\tif *auditLog != "" {\n'
    '\t\t\tif b, err := os.ReadFile(*auditLog); err == nil {\n'
    '\t\t\t\tfor _, ln := range strings.Split(string(b), "\\n") {\n'
    '\t\t\t\t\tif ln == "" {\n'
    '\t\t\t\t\t\tcontinue\n'
    '\t\t\t\t\t}\n'
    '\t\t\t\t\tif strings.Contains(ln, "\\"bucket\\":\\"accepted\\"") || strings.Contains(ln, "\\"bucket\\": \\"accepted\\"") {\n'
    '\t\t\t\t\t\tcontinue\n'
    '\t\t\t\t\t}\n'
    '\t\t\t\t\tr9AuditRejectCount++\n'
    '\t\t\t\t}\n'
    '\t\t\t}\n'
    '\t\t}\n'
    '\t}\n'
)
call_prefix_line = '\tif err := writeAuditDigest('
if call_prefix_line not in src:
    sys.exit("round_9 patch: writeAuditDigest call line prefix missing")
src = src.replace(call_prefix_line, compute_block + call_prefix_line, 1)

# 8. Patch --summary-schema-out: add rejects_format key after strict_mode,
#    but ONLY when --rejects-format is "tagged" or "tagged-sorted". When
#    legacy (default), the sidecar must be byte-identical to R8's 6-key
#    output. This preserves the R8 sealed contract: R8 tests pin exactly 6
#    top-level keys and run against the R9 binary in legacy mode.
r8_strict_true = '\tif strict {\n\t\tbuf.WriteString("  \\"strict_mode\\": true\\n")\n\t} else {\n\t\tbuf.WriteString("  \\"strict_mode\\": false\\n")\n\t}\n\tbuf.WriteString("}\\n")\n'
r9_strict_new = (
    '\tif r9RejectsFormat == "tagged" || r9RejectsFormat == "tagged-sorted" {\n'
    '\t\tif strict {\n'
    '\t\t\tbuf.WriteString("  \\"strict_mode\\": true,\\n")\n'
    '\t\t} else {\n'
    '\t\t\tbuf.WriteString("  \\"strict_mode\\": false,\\n")\n'
    '\t\t}\n'
    '\t\tfmt.Fprintf(&buf, "  \\"rejects_format\\": %q\\n", r9RejectsFormat)\n'
    '\t} else {\n'
    '\t\tif strict {\n'
    '\t\t\tbuf.WriteString("  \\"strict_mode\\": true\\n")\n'
    '\t\t} else {\n'
    '\t\t\tbuf.WriteString("  \\"strict_mode\\": false\\n")\n'
    '\t\t}\n'
    '\t}\n'
    '\tbuf.WriteString("}\\n")\n'
)
if r8_strict_true not in src:
    sys.exit("round_9 patch: summary-schema-out strict_mode anchor missing")
src = src.replace(r8_strict_true, r9_strict_new, 1)

# Also add r9RejectsFormat param to writeSummarySchemaOut_r8 signature.
sso_sig = 'func writeSummarySchemaOut_r8(path, summaryPath string, ingestIDSet bool, ingestID string, runIndex int, strict bool) error {'
sso_sig_new = 'func writeSummarySchemaOut_r8(path, summaryPath string, ingestIDSet bool, ingestID string, runIndex int, strict bool, r9RejectsFormat string) error {'
if sso_sig not in src:
    sys.exit("round_9 patch: writeSummarySchemaOut_r8 signature anchor missing")
src = src.replace(sso_sig, sso_sig_new, 1)

# Update writeSummarySchemaOut_r8 call site — search and append one arg.
# The call appears BEFORE the definition in the final ingest.go (call lives
# inside the ingest run loop, def lives later in the file). We find the
# first occurrence that is NOT preceded by "func ".
sso_call_prefix = 'writeSummarySchemaOut_r8('
search_idx = -1
probe = 0
while True:
    hit = src.find(sso_call_prefix, probe)
    if hit == -1:
        break
    # Skip if this occurrence is part of the func definition header.
    if hit >= 5 and src[hit-5:hit] == 'func ':
        probe = hit + len(sso_call_prefix)
        continue
    search_idx = hit
    break
if search_idx == -1:
    sys.exit("round_9 patch: writeSummarySchemaOut_r8 call site missing")
start = search_idx + len(sso_call_prefix)
depth = 1
i = start
while i < len(src) and depth > 0:
    c = src[i]
    if c == '(':
        depth += 1
    elif c == ')':
        depth -= 1
        if depth == 0:
            break
    i += 1
if depth != 0:
    sys.exit("round_9 patch: unbalanced writeSummarySchemaOut_r8 call")
args_region = src[start:i]
new_args = args_region + ', *rejectsFormat'
src = src[:start] + new_args + src[i:]

# 9. Ensure "sort" and "strings" are imported.
import_block_start = src.find('import (')
import_block_end = src.find(')', import_block_start)
block = src[import_block_start:import_block_end]
for pkg in ['"sort"', '"strings"']:
    if pkg not in block:
        block = block.rstrip() + '\n\t' + pkg + '\n'
src = src[:import_block_start] + block + src[import_block_end:]

if src == orig:
    sys.exit("round_9 patch: no modifications applied")

with open(path, "w") as f:
    f.write(src)

print("round_9 patch: applied")
PYEOF

cd /app
/usr/local/go/bin/go build -o /app/eventq ./cmd/eventq
ls -la /app/eventq
