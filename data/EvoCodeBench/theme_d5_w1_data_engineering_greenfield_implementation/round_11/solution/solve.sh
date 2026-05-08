#!/bin/bash
# Round 11 — EXTENSION: --sharding-report standalone per-shard stats sidecar
# + --sharding-report-digest companion + --sharding-report-index companion
# + --sharding-report-histogram + --sharding-report-sort + --sharding-report-strict.
#
# When all six flags are omitted (the default), every Round 1-10 output
# is byte-identical to the Round 10 baseline on every fixture and every
# flag combination. When --sharding-report <path> is supplied, the binary
# writes a deterministic pretty-printed JSON file listing per-shard byte/
# sha256/event-bucket stats plus aggregate totals. When
# --sharding-report-digest <path> is also supplied, a small content-
# addressed companion sidecar binds the report file's bytes to a sha256
# digest. When --sharding-report-index <path> is also supplied (requires
# both), an index sidecar enumerates every per-shard scalar field with
# a JSONPath locator. --sharding-report-histogram emits power-of-two
# histograms over the per-shard scalar metrics. --sharding-report-sort
# selects the shard ordering (basename|bytes|sha256; default basename
# preserves byte-identity with the 39-phase baseline). --sharding-report-strict
# adds `sort_key` + `shards_sorted_invariant` fields to the digest sidecar.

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
   ! grep -q 'rejects-format' /app/internal/pipeline/ingest.go || \
   ! grep -q 'session-policy' /app/internal/pipeline/ingest.go; then
    NEED_CHAIN=1
fi
if [ "$NEED_CHAIN" = "1" ]; then
    ensure_round 1  || { echo "round_11: cannot locate round_1/solution/solve.sh"  >&2; exit 1; }
    ensure_round 5  || { echo "round_11: cannot locate round_5/solution/solve.sh"  >&2; exit 1; }
    ensure_round 6  || { echo "round_11: cannot locate round_6/solution/solve.sh"  >&2; exit 1; }
    ensure_round 7  || { echo "round_11: cannot locate round_7/solution/solve.sh"  >&2; exit 1; }
    ensure_round 8  || { echo "round_11: cannot locate round_8/solution/solve.sh"  >&2; exit 1; }
    ensure_round 9  || { echo "round_11: cannot locate round_9/solution/solve.sh"  >&2; exit 1; }
    ensure_round 10 || { echo "round_11: cannot locate round_10/solution/solve.sh" >&2; exit 1; }
fi

python3 - <<'PYEOF'
import sys

path = "/app/internal/pipeline/ingest.go"
with open(path, "r") as f:
    src = f.read()
orig = src

if 'sharding-report' in src:
    print("round_11 patch: already applied, skipping")
    sys.exit(0)

# 1. Register the new flags right after R10's --fixed-window-seconds.
flag_anchor = (
    '\tsessionPolicy := fs.String("session-policy", "gap", "")\n'
    '\tsessionPolicySet := false\n'
    '\tfixedWindowSeconds := fs.Int("fixed-window-seconds", 0, "")\n'
    '\tfixedWindowSecondsSet := false\n'
)
if flag_anchor not in src:
    sys.exit("round_11 patch: R10 flag anchor missing (need R10 applied)")
src = src.replace(
    flag_anchor,
    flag_anchor
    + '\tshardingReport := fs.String("sharding-report", "", "")\n'
    + '\tshardingReportSet := false\n'
    + '\tshardingReportDigest := fs.String("sharding-report-digest", "", "")\n'
    + '\tshardingReportDigestSet := false\n'
    + '\tshardingReportIndex := fs.String("sharding-report-index", "", "")\n'
    + '\tshardingReportIndexSet := false\n'
    + '\tshardingReportHistogram := fs.String("sharding-report-histogram", "", "")\n'
    + '\tshardingReportHistogramSet := false\n'
    + '\tshardingReportSort := fs.String("sharding-report-sort", "basename", "")\n'
    + '\tshardingReportSortSet := false\n'
    + '\tshardingReportStrict := fs.Bool("sharding-report-strict", false, "")\n'
    + '\tshardingReportStrictSet := false\n',
    1,
)

# 2. Track explicit presence via fs.Visit.
visit_anchor = (
    '\t\tif f.Name == "session-policy" {\n'
    '\t\t\tsessionPolicySet = true\n'
    '\t\t}\n'
    '\t\tif f.Name == "fixed-window-seconds" {\n'
    '\t\t\tfixedWindowSecondsSet = true\n'
    '\t\t}\n'
)
if visit_anchor not in src:
    sys.exit("round_11 patch: fs.Visit R10 anchor missing")
src = src.replace(
    visit_anchor,
    visit_anchor
    + '\t\tif f.Name == "sharding-report" {\n'
    + '\t\t\tshardingReportSet = true\n'
    + '\t\t}\n'
    + '\t\tif f.Name == "sharding-report-digest" {\n'
    + '\t\t\tshardingReportDigestSet = true\n'
    + '\t\t}\n'
    + '\t\tif f.Name == "sharding-report-index" {\n'
    + '\t\t\tshardingReportIndexSet = true\n'
    + '\t\t}\n'
    + '\t\tif f.Name == "sharding-report-histogram" {\n'
    + '\t\t\tshardingReportHistogramSet = true\n'
    + '\t\t}\n'
    + '\t\tif f.Name == "sharding-report-sort" {\n'
    + '\t\t\tshardingReportSortSet = true\n'
    + '\t\t}\n'
    + '\t\tif f.Name == "sharding-report-strict" {\n'
    + '\t\t\tshardingReportStrictSet = true\n'
    + '\t\t}\n',
    1,
)

# 3. Usage-error validation. Runs BEFORE any output file is written. Order:
#    sharding-report (empty, parent-dir) ->
#    sharding-report-digest (empty, requires-report, parent-dir) ->
#    sharding-report-index (empty, requires-report+digest, parent-dir).
r10_tail_anchor = (
    '\tr10NonDefaultPolicy = sessionPolicySet && (*sessionPolicy == "fixed-window" || *sessionPolicy == "hybrid")\n'
)
if r10_tail_anchor not in src:
    sys.exit("round_11 patch: R10 validation-tail anchor missing")
r11_validation = (
    '\tif shardingReportSet {\n'
    '\t\tif *shardingReport == "" {\n'
    '\t\t\treturn newUsageError("ingest: --sharding-report: value must be non-empty")\n'
    '\t\t}\n'
    '\t\tparent := filepath.Dir(*shardingReport)\n'
    '\t\tif parent == "" {\n'
    '\t\t\tparent = "."\n'
    '\t\t}\n'
    '\t\tif st, err := os.Stat(parent); err != nil || !st.IsDir() {\n'
    '\t\t\treturn newUsageError("ingest --sharding-report parent directory does not exist")\n'
    '\t\t}\n'
    '\t\tr11ShardingReportPath = *shardingReport\n'
    '\t\tr11ShardingReportEnabled = true\n'
    '\t}\n'
    '\tif shardingReportDigestSet {\n'
    '\t\tif *shardingReportDigest == "" {\n'
    '\t\t\treturn newUsageError("ingest: --sharding-report-digest: value must be non-empty")\n'
    '\t\t}\n'
    '\t\tif !shardingReportSet {\n'
    '\t\t\treturn newUsageError("ingest: --sharding-report-digest requires --sharding-report")\n'
    '\t\t}\n'
    '\t\tparent := filepath.Dir(*shardingReportDigest)\n'
    '\t\tif parent == "" {\n'
    '\t\t\tparent = "."\n'
    '\t\t}\n'
    '\t\tif st, err := os.Stat(parent); err != nil || !st.IsDir() {\n'
    '\t\t\treturn newUsageError("ingest --sharding-report-digest parent directory does not exist")\n'
    '\t\t}\n'
    '\t\tr11ShardingReportDigestPath = *shardingReportDigest\n'
    '\t\tr11ShardingReportDigestEnabled = true\n'
    '\t}\n'
    '\tif shardingReportIndexSet {\n'
    '\t\tif *shardingReportIndex == "" {\n'
    '\t\t\treturn newUsageError("ingest: --sharding-report-index: value must be non-empty")\n'
    '\t\t}\n'
    '\t\tif !shardingReportSet || !shardingReportDigestSet {\n'
    '\t\t\treturn newUsageError("ingest: --sharding-report-index requires --sharding-report and --sharding-report-digest")\n'
    '\t\t}\n'
    '\t\tparent := filepath.Dir(*shardingReportIndex)\n'
    '\t\tif parent == "" {\n'
    '\t\t\tparent = "."\n'
    '\t\t}\n'
    '\t\tif st, err := os.Stat(parent); err != nil || !st.IsDir() {\n'
    '\t\t\treturn newUsageError("ingest --sharding-report-index parent directory does not exist")\n'
    '\t\t}\n'
    '\t\tr11ShardingReportIndexPath = *shardingReportIndex\n'
    '\t\tr11ShardingReportIndexEnabled = true\n'
    '\t}\n'
    '\tif shardingReportHistogramSet {\n'
    '\t\tif *shardingReportHistogram == "" {\n'
    '\t\t\treturn newUsageError("ingest: --sharding-report-histogram: value must be non-empty")\n'
    '\t\t}\n'
    '\t\tif !shardingReportSet {\n'
    '\t\t\treturn newUsageError("ingest: --sharding-report-histogram requires --sharding-report")\n'
    '\t\t}\n'
    '\t\tparent := filepath.Dir(*shardingReportHistogram)\n'
    '\t\tif parent == "" {\n'
    '\t\t\tparent = "."\n'
    '\t\t}\n'
    '\t\tif st, err := os.Stat(parent); err != nil || !st.IsDir() {\n'
    '\t\t\treturn newUsageError("ingest --sharding-report-histogram parent directory does not exist")\n'
    '\t\t}\n'
    '\t\tr11ShardingReportHistogramPath = *shardingReportHistogram\n'
    '\t\tr11ShardingReportHistogramEnabled = true\n'
    '\t}\n'
    '\tif shardingReportSortSet {\n'
    '\t\tif *shardingReportSort == "" {\n'
    '\t\t\treturn newUsageError("ingest: --sharding-report-sort: value must be non-empty")\n'
    '\t\t}\n'
    '\t\tif !shardingReportSet {\n'
    '\t\t\treturn newUsageError("ingest: --sharding-report-sort requires --sharding-report")\n'
    '\t\t}\n'
    '\t\tswitch *shardingReportSort {\n'
    '\t\tcase "basename", "bytes", "sha256":\n'
    '\t\tdefault:\n'
    '\t\t\treturn newUsageError("ingest: --sharding-report-sort: value must be one of basename|bytes|sha256")\n'
    '\t\t}\n'
    '\t\tr11ShardingReportSortKey = *shardingReportSort\n'
    '\t}\n'
    '\tif shardingReportStrictSet && *shardingReportStrict {\n'
    '\t\tif !shardingReportSet {\n'
    '\t\t\treturn newUsageError("ingest: --sharding-report-strict requires --sharding-report")\n'
    '\t\t}\n'
    '\t\tr11ShardingReportStrictEnabled = true\n'
    '\t}\n'
)
src = src.replace(r10_tail_anchor, r10_tail_anchor + r11_validation, 1)

# 4. Emit the sidecar(s) AFTER manifest+signature finalization.
signature_anchor = (
    '\t\tif *manifestSignature != "" {\n'
    '\t\t\tif err := writeManifestSignature(*manifestSignature, *outManifest, m.maxAcceptedTS); err != nil {\n'
    '\t\t\t\treturn err\n'
    '\t\t\t}\n'
    '\t\t}\n'
    '\t}\n'
)
if signature_anchor not in src:
    sys.exit("round_11 patch: manifest-signature anchor missing")

r11_emission = (
    '\tif r11ShardingReportEnabled {\n'
    '\t\tif err := r11WriteShardingReport(r11ShardingReportPath, *inputDir,\n'
    '\t\t\tshardNames, shardStats, auditByMerged, shardByMergedIdx,\n'
    '\t\t\tingestIDSet, *ingestID); err != nil {\n'
    '\t\t\treturn fmt.Errorf("sharding-report: %w", err)\n'
    '\t\t}\n'
    '\t\tif r11ShardingReportDigestEnabled {\n'
    '\t\t\tif err := r11WriteShardingReportDigest(r11ShardingReportDigestPath, r11ShardingReportPath, r11ShardingReportStrictEnabled, r11ShardingReportSortKey); err != nil {\n'
    '\t\t\t\treturn fmt.Errorf("sharding-report-digest: %w", err)\n'
    '\t\t\t}\n'
    '\t\t\tif r11ShardingReportIndexEnabled {\n'
    '\t\t\t\tif err := r11WriteShardingReportIndex(r11ShardingReportIndexPath, r11ShardingReportPath); err != nil {\n'
    '\t\t\t\t\treturn fmt.Errorf("sharding-report-index: %w", err)\n'
    '\t\t\t\t}\n'
    '\t\t\t}\n'
    '\t\t}\n'
    '\t\tif r11ShardingReportHistogramEnabled {\n'
    '\t\t\tif err := r11WriteShardingReportHistogram(r11ShardingReportHistogramPath, r11ShardingReportPath); err != nil {\n'
    '\t\t\t\treturn fmt.Errorf("sharding-report-histogram: %w", err)\n'
    '\t\t\t}\n'
    '\t\t}\n'
    '\t}\n'
)
src = src.replace(signature_anchor, signature_anchor + r11_emission, 1)

# 5. Append package-level globals + writer helpers near end of file.
r11_helpers = r'''

// ---------------------------- Round 11 sharding report ----------------------------

// r11ShardingReportPath is the resolved --sharding-report value for the
// current ingest invocation. Empty when the flag is absent.
var r11ShardingReportPath = ""

// r11ShardingReportEnabled is true when --sharding-report was explicitly set.
// Gates the emission; when false, no sidecar is produced.
var r11ShardingReportEnabled = false

// r11ShardingReportDigestPath is the resolved --sharding-report-digest value.
var r11ShardingReportDigestPath = ""

// r11ShardingReportDigestEnabled is true when --sharding-report-digest is set.
var r11ShardingReportDigestEnabled = false

// r11ShardingReportIndexPath is the resolved --sharding-report-index value.
var r11ShardingReportIndexPath = ""

// r11ShardingReportIndexEnabled is true when --sharding-report-index is set.
var r11ShardingReportIndexEnabled = false

// r11ShardingReportHistogramPath is the resolved --sharding-report-histogram value.
var r11ShardingReportHistogramPath = ""

// r11ShardingReportHistogramEnabled is true when --sharding-report-histogram is set.
var r11ShardingReportHistogramEnabled = false

// r11ShardingReportSortKey is the resolved --sharding-report-sort value
// (one of "basename", "bytes", "sha256"). Defaults to "basename" which
// preserves byte-identity with the R11 bump-2 state.
var r11ShardingReportSortKey = "basename"

// r11ShardingReportStrictEnabled is true when --sharding-report-strict is set.
// Strict mode augments the digest sidecar with two extra fields
// ("sort_key" and "shards_sorted_invariant") after "shard_count" and
// before "tool_version". Strict does NOT change report, index, or
// histogram bytes.
var r11ShardingReportStrictEnabled = false

// r11WriteShardingReport writes the standalone per-shard stats sidecar.
// The emission is a proper superset of R5's manifest.input_shards per-shard
// projection, but is independent of the manifest flag and carries the full
// five-bucket breakdown plus first_ts/last_ts.
func r11WriteShardingReport(
	path, inputDir string,
	shardNames []string,
	shardStats map[string]*shardStat,
	auditByMerged map[int]*auditRec,
	shardByMergedIdx map[int]string,
	ingestIDSet bool,
	ingestID string,
) error {
	// Re-sort shardNames per --sharding-report-sort key. Under default
	// "basename", preserve the input order (already basename-sorted).
	// Under "bytes" / "sha256", sort ascending by the requested scalar,
	// with "basename" as a deterministic tiebreaker. Per-shard fileStat
	// results are memoized so the same sha256 is used by both the sort
	// and the per-record writer.
	type shardMeta struct {
		name   string
		bytes  int64
		sha256 string
	}
	shardMetaByName := map[string]shardMeta{}
	for _, n := range shardNames {
		sh, sz, err := fileStat(filepath.Join(inputDir, n))
		if err != nil {
			return err
		}
		shardMetaByName[n] = shardMeta{name: n, bytes: sz, sha256: sh}
	}
	orderedNames := make([]string, len(shardNames))
	copy(orderedNames, shardNames)
	switch r11ShardingReportSortKey {
	case "bytes":
		sort.SliceStable(orderedNames, func(i, j int) bool {
			a := shardMetaByName[orderedNames[i]]
			b := shardMetaByName[orderedNames[j]]
			if a.bytes != b.bytes {
				return a.bytes < b.bytes
			}
			return a.name < b.name
		})
	case "sha256":
		sort.SliceStable(orderedNames, func(i, j int) bool {
			a := shardMetaByName[orderedNames[i]]
			b := shardMetaByName[orderedNames[j]]
			if a.sha256 != b.sha256 {
				return a.sha256 < b.sha256
			}
			return a.name < b.name
		})
	default:
		// "basename" — already sorted that way by the caller.
	}
	shardNames = orderedNames

	// For each shard, tally per-bucket counts and first_ts/last_ts.
	type shardCounts struct {
		accepted, invalid, late, duplicate, unresolvedChargeback int
		firstTS, lastTS                                          string
		hasTSRange                                               bool
	}
	counts := map[string]*shardCounts{}
	for _, name := range shardNames {
		counts[name] = &shardCounts{}
	}

	for mergedIdx, ar := range auditByMerged {
		if ar == nil {
			continue
		}
		sn, ok := shardByMergedIdx[mergedIdx]
		if !ok {
			continue
		}
		c := counts[sn]
		if c == nil {
			continue
		}
		switch ar.bucket {
		case "accepted":
			c.accepted++
		case "invalid":
			c.invalid++
		case "late":
			c.late++
		case "duplicate":
			c.duplicate++
		case "unresolved_chargeback":
			c.unresolvedChargeback++
		default:
			c.invalid++
		}
		if ar.hasTS && tsRe.MatchString(ar.ts) {
			if !c.hasTSRange {
				c.firstTS = ar.ts
				c.lastTS = ar.ts
				c.hasTSRange = true
			} else {
				if ar.ts < c.firstTS {
					c.firstTS = ar.ts
				}
				if ar.ts > c.lastTS {
					c.lastTS = ar.ts
				}
			}
		}
	}
	for _, name := range shardNames {
		st := shardStats[name]
		c := counts[name]
		if st == nil || c == nil {
			continue
		}
		classified := c.accepted + c.invalid + c.late + c.duplicate + c.unresolvedChargeback
		if st.eventsTotal > classified {
			c.invalid += st.eventsTotal - classified
		}
	}

	// Build JSON output. Pretty-printed, 2-space indent, trailing newline.
	buf := &strings.Builder{}
	buf.WriteString("{\n")
	buf.WriteString("  \"schema_version\": \"eventq.sharding-report/v1\",\n")
	if ingestIDSet {
		fmt.Fprintf(buf, "  \"ingest_id\": \"%s\",\n", jsonEscape(ingestID))
	} else {
		buf.WriteString("  \"ingest_id\": null,\n")
	}

	if len(shardNames) == 0 {
		buf.WriteString("  \"shards\": [],\n")
	} else {
		buf.WriteString("  \"shards\": [\n")
		for i, name := range shardNames {
			shardPath := filepath.Join(inputDir, name)
			sh, sz, err := fileStat(shardPath)
			if err != nil {
				return err
			}
			st := shardStats[name]
			et := 0
			if st != nil {
				et = st.eventsTotal
			}
			c := counts[name]
			if c == nil {
				c = &shardCounts{}
			}
			buf.WriteString("    {\n")
			fmt.Fprintf(buf, "      \"shard\": \"%s\",\n", jsonEscape(name))
			fmt.Fprintf(buf, "      \"bytes\": %d,\n", sz)
			fmt.Fprintf(buf, "      \"sha256\": \"%s\",\n", sh)
			fmt.Fprintf(buf, "      \"events_total\": %d,\n", et)
			fmt.Fprintf(buf, "      \"events_accepted\": %d,\n", c.accepted)
			fmt.Fprintf(buf, "      \"events_invalid\": %d,\n", c.invalid)
			fmt.Fprintf(buf, "      \"events_late\": %d,\n", c.late)
			fmt.Fprintf(buf, "      \"events_duplicate\": %d,\n", c.duplicate)
			fmt.Fprintf(buf, "      \"events_unresolved_chargeback\": %d,\n", c.unresolvedChargeback)
			if c.hasTSRange {
				fmt.Fprintf(buf, "      \"first_ts\": \"%s\",\n", c.firstTS)
				fmt.Fprintf(buf, "      \"last_ts\": \"%s\"\n", c.lastTS)
			} else {
				buf.WriteString("      \"first_ts\": null,\n")
				buf.WriteString("      \"last_ts\": null\n")
			}
			if i == len(shardNames)-1 {
				buf.WriteString("    }\n")
			} else {
				buf.WriteString("    },\n")
			}
		}
		buf.WriteString("  ],\n")
	}

	// totals object.
	var tShards int = len(shardNames)
	var tBytes int64 = 0
	var tTotal, tAccepted, tInvalid, tLate, tDuplicate, tUnresolved int
	for _, name := range shardNames {
		shardPath := filepath.Join(inputDir, name)
		_, sz, err := fileStat(shardPath)
		if err != nil {
			return err
		}
		tBytes += sz
		st := shardStats[name]
		if st != nil {
			tTotal += st.eventsTotal
		}
		c := counts[name]
		if c != nil {
			tAccepted += c.accepted
			tInvalid += c.invalid
			tLate += c.late
			tDuplicate += c.duplicate
			tUnresolved += c.unresolvedChargeback
		}
	}
	buf.WriteString("  \"totals\": {\n")
	fmt.Fprintf(buf, "    \"shards\": %d,\n", tShards)
	fmt.Fprintf(buf, "    \"bytes_total\": %d,\n", tBytes)
	fmt.Fprintf(buf, "    \"events_total\": %d,\n", tTotal)
	fmt.Fprintf(buf, "    \"events_accepted\": %d,\n", tAccepted)
	fmt.Fprintf(buf, "    \"events_invalid\": %d,\n", tInvalid)
	fmt.Fprintf(buf, "    \"events_late\": %d,\n", tLate)
	fmt.Fprintf(buf, "    \"events_duplicate\": %d,\n", tDuplicate)
	fmt.Fprintf(buf, "    \"events_unresolved_chargeback\": %d\n", tUnresolved)
	buf.WriteString("  }\n")
	buf.WriteString("}\n")

	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, []byte(buf.String()), 0644); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}

// r11WriteShardingReportDigest writes the digest sidecar. Computes the
// sha256 and byte size of the freshly-renamed report file, and reads the
// shard count from the report's totals.shards field. When strict is true,
// inserts two extra fields ("sort_key" and "shards_sorted_invariant")
// between "shard_count" and "tool_version"; strict does NOT affect any
// other sidecar bytes. When strict is false, the digest is byte-identical
// to the R11 bump-2 (39-phase) state, regardless of sort_key.
func r11WriteShardingReportDigest(digestPath, reportPath string, strict bool, sortKey string) error {
	data, err := os.ReadFile(reportPath)
	if err != nil {
		return err
	}
	h := sha256.Sum256(data)
	sha := hex.EncodeToString(h[:])
	size := int64(len(data))
	// Parse report to get shard_count (= totals.shards) and, under
	// strict mode, to verify shards[] is sorted per the requested key.
	var top map[string]json.RawMessage
	if err := json.Unmarshal(data, &top); err != nil {
		return fmt.Errorf("sharding-report-digest: decode report: %w", err)
	}
	totalsRaw, ok := top["totals"]
	if !ok {
		return fmt.Errorf("sharding-report-digest: report missing totals")
	}
	var totals map[string]json.RawMessage
	if err := json.Unmarshal(totalsRaw, &totals); err != nil {
		return fmt.Errorf("sharding-report-digest: decode totals: %w", err)
	}
	shardCountRaw, ok := totals["shards"]
	if !ok {
		return fmt.Errorf("sharding-report-digest: totals missing shards")
	}
	var shardCount int
	if err := json.Unmarshal(shardCountRaw, &shardCount); err != nil {
		return fmt.Errorf("sharding-report-digest: decode shards: %w", err)
	}

	// strict: verify shards[] is sorted per sortKey and set the
	// shards_sorted_invariant boolean accordingly. Since the producer
	// sorts deterministically, the invariant is true on any conforming
	// run; we re-verify as a defense-in-depth check.
	invariant := true
	if strict {
		shardsRaw, ok := top["shards"]
		if !ok {
			return fmt.Errorf("sharding-report-digest: report missing shards")
		}
		var shardsArr []map[string]json.RawMessage
		if err := json.Unmarshal(shardsRaw, &shardsArr); err != nil {
			return fmt.Errorf("sharding-report-digest: decode shards array: %w", err)
		}
		key := sortKey
		if key == "" {
			key = "basename"
		}
		for i := 1; i < len(shardsArr); i++ {
			var prevName, curName, prevSha, curSha string
			var prevBytes, curBytes int64
			_ = json.Unmarshal(shardsArr[i-1]["shard"], &prevName)
			_ = json.Unmarshal(shardsArr[i]["shard"], &curName)
			_ = json.Unmarshal(shardsArr[i-1]["sha256"], &prevSha)
			_ = json.Unmarshal(shardsArr[i]["sha256"], &curSha)
			_ = json.Unmarshal(shardsArr[i-1]["bytes"], &prevBytes)
			_ = json.Unmarshal(shardsArr[i]["bytes"], &curBytes)
			switch key {
			case "bytes":
				if prevBytes > curBytes || (prevBytes == curBytes && prevName > curName) {
					invariant = false
				}
			case "sha256":
				if prevSha > curSha || (prevSha == curSha && prevName > curName) {
					invariant = false
				}
			default: // basename
				if prevName > curName {
					invariant = false
				}
			}
			if !invariant {
				break
			}
		}
	}

	var buf strings.Builder
	buf.WriteString("{\n")
	buf.WriteString("  \"schema_version\": \"eventq.sharding-report-digest/v1\",\n")
	fmt.Fprintf(&buf, "  \"report_path\": %q,\n", filepath.Base(reportPath))
	fmt.Fprintf(&buf, "  \"report_sha256\": %q,\n", sha)
	fmt.Fprintf(&buf, "  \"report_bytes\": %d,\n", size)
	fmt.Fprintf(&buf, "  \"shard_count\": %d,\n", shardCount)
	if strict {
		key := sortKey
		if key == "" {
			key = "basename"
		}
		fmt.Fprintf(&buf, "  \"sort_key\": %q,\n", key)
		fmt.Fprintf(&buf, "  \"shards_sorted_invariant\": %t,\n", invariant)
	}
	buf.WriteString("  \"tool_version\": \"eventq/0.5.0\"\n")
	buf.WriteString("}\n")

	tmp := digestPath + ".tmp"
	if err := os.WriteFile(tmp, []byte(buf.String()), 0644); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	if err := os.Rename(tmp, digestPath); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}

// r11WriteShardingReportIndex writes the index sidecar. Enumerates every
// per-shard scalar field with a JSONPath locator of the form
// $.shards[<i>].<field>, typed as "string" | "integer" | "null".
func r11WriteShardingReportIndex(indexPath, reportPath string) error {
	data, err := os.ReadFile(reportPath)
	if err != nil {
		return err
	}
	dec := json.NewDecoder(strings.NewReader(string(data)))
	dec.UseNumber()
	var top map[string]interface{}
	if err := dec.Decode(&top); err != nil {
		return fmt.Errorf("sharding-report-index: decode report: %w", err)
	}
	shardsAny, ok := top["shards"].([]interface{})
	if !ok {
		return fmt.Errorf("sharding-report-index: report shards not an array")
	}
	totalsAny, ok := top["totals"].(map[string]interface{})
	if !ok {
		return fmt.Errorf("sharding-report-index: report totals not an object")
	}
	var shardCount int
	switch v := totalsAny["shards"].(type) {
	case json.Number:
		n, err := v.Int64()
		if err != nil {
			return fmt.Errorf("sharding-report-index: totals.shards not an integer: %w", err)
		}
		shardCount = int(n)
	case float64:
		shardCount = int(v)
	default:
		return fmt.Errorf("sharding-report-index: totals.shards has unexpected type %T", v)
	}

	// Per-shard field enumeration in fixed order.
	fieldOrder := []string{
		"shard", "bytes", "sha256",
		"events_total", "events_accepted", "events_invalid", "events_late",
		"events_duplicate", "events_unresolved_chargeback",
		"first_ts", "last_ts",
	}

	classify := func(v interface{}) string {
		if v == nil {
			return "null"
		}
		switch v.(type) {
		case string:
			return "string"
		case json.Number:
			return "integer"
		case float64:
			return "integer"
		case bool:
			return "bool"
		}
		return "unknown"
	}

	var buf strings.Builder
	buf.WriteString("{\n")
	if len(shardsAny) == 0 {
		buf.WriteString("  \"entries\": [],\n")
	} else {
		buf.WriteString("  \"entries\": [\n")
		total := len(shardsAny) * len(fieldOrder)
		written := 0
		for i, sRaw := range shardsAny {
			obj, _ := sRaw.(map[string]interface{})
			for _, fname := range fieldOrder {
				ty := classify(obj[fname])
				buf.WriteString("    {\n")
				fmt.Fprintf(&buf, "      \"name\": %q,\n", fname)
				fmt.Fprintf(&buf, "      \"type\": %q,\n", ty)
				fmt.Fprintf(&buf, "      \"path\": \"$.shards[%d].%s\"\n", i, fname)
				written++
				if written == total {
					buf.WriteString("    }\n")
				} else {
					buf.WriteString("    },\n")
				}
			}
		}
		buf.WriteString("  ],\n")
	}
	entryCount := len(shardsAny) * len(fieldOrder)
	fmt.Fprintf(&buf, "  \"entry_count\": %d,\n", entryCount)
	fmt.Fprintf(&buf, "  \"shard_count\": %d,\n", shardCount)
	fmt.Fprintf(&buf, "  \"generated_from\": %q,\n", filepath.Base(reportPath))
	buf.WriteString("  \"tool_version\": \"eventq/0.5.0\"\n")
	buf.WriteString("}\n")

	tmp := indexPath + ".tmp"
	if err := os.WriteFile(tmp, []byte(buf.String()), 0644); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	if err := os.Rename(tmp, indexPath); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}

// r11WriteShardingReportHistogram writes the distribution sidecar. Computes
// deterministic power-of-two histograms over each per-shard scalar metric
// in the sharding-report (bytes + events_total + the five buckets). The
// bucketing rule (powers of two, optional zero-bucket, inclusive
// upper_bound) is fully specified in the R11 instruction.
func r11WriteShardingReportHistogram(histogramPath, reportPath string) error {
	data, err := os.ReadFile(reportPath)
	if err != nil {
		return err
	}
	dec := json.NewDecoder(strings.NewReader(string(data)))
	dec.UseNumber()
	var top map[string]interface{}
	if err := dec.Decode(&top); err != nil {
		return fmt.Errorf("sharding-report-histogram: decode report: %w", err)
	}
	shardsAny, ok := top["shards"].([]interface{})
	if !ok {
		return fmt.Errorf("sharding-report-histogram: report shards not an array")
	}
	totalsAny, ok := top["totals"].(map[string]interface{})
	if !ok {
		return fmt.Errorf("sharding-report-histogram: report totals not an object")
	}
	var shardCount int
	switch v := totalsAny["shards"].(type) {
	case json.Number:
		n, err := v.Int64()
		if err != nil {
			return fmt.Errorf("sharding-report-histogram: totals.shards not an integer: %w", err)
		}
		shardCount = int(n)
	case float64:
		shardCount = int(v)
	default:
		return fmt.Errorf("sharding-report-histogram: totals.shards has unexpected type %T", v)
	}

	// Extract per-metric value vectors in sharded order.
	metrics := []string{
		"bytes", "events_total", "events_accepted", "events_invalid",
		"events_late", "events_duplicate", "events_unresolved_chargeback",
	}
	readInt := func(v interface{}) (int64, error) {
		switch x := v.(type) {
		case json.Number:
			return x.Int64()
		case float64:
			return int64(x), nil
		}
		return 0, fmt.Errorf("not an integer: %T", v)
	}
	values := map[string][]int64{}
	for _, m := range metrics {
		values[m] = make([]int64, 0, len(shardsAny))
	}
	for _, sRaw := range shardsAny {
		obj, _ := sRaw.(map[string]interface{})
		for _, m := range metrics {
			n, err := readInt(obj[m])
			if err != nil {
				return fmt.Errorf("sharding-report-histogram: shard field %s: %w", m, err)
			}
			values[m] = append(values[m], n)
		}
	}

	type bucket struct {
		upperBound int64
		count      int
	}
	buildHistogram := func(vs []int64) []bucket {
		if len(vs) == 0 {
			return nil
		}
		var vmax int64 = 0
		for _, v := range vs {
			if v > vmax {
				vmax = v
			}
		}
		if vmax == 0 {
			return []bucket{{upperBound: 0, count: len(vs)}}
		}
		var result []bucket
		var zeroCount int
		for _, v := range vs {
			if v == 0 {
				zeroCount++
			}
		}
		if zeroCount > 0 {
			result = append(result, bucket{upperBound: 0, count: zeroCount})
		}
		var upper int64 = 1
		var prev int64 = 0
		for upper < vmax {
			c := 0
			for _, v := range vs {
				if v > prev && v <= upper {
					c++
				}
			}
			result = append(result, bucket{upperBound: upper, count: c})
			prev = upper
			upper *= 2
		}
		c := 0
		for _, v := range vs {
			if v > prev && v <= upper {
				c++
			}
		}
		result = append(result, bucket{upperBound: upper, count: c})
		return result
	}

	var buf strings.Builder
	buf.WriteString("{\n")
	buf.WriteString("  \"schema_version\": \"eventq.sharding-report-histogram/v1\",\n")
	fmt.Fprintf(&buf, "  \"report_path\": %q,\n", filepath.Base(reportPath))
	fmt.Fprintf(&buf, "  \"shard_count\": %d,\n", shardCount)
	buf.WriteString("  \"buckets\": {\n")
	for mi, m := range metrics {
		hist := buildHistogram(values[m])
		if len(hist) == 0 {
			fmt.Fprintf(&buf, "    %q: []", m)
		} else {
			fmt.Fprintf(&buf, "    %q: [\n", m)
			for bi, b := range hist {
				buf.WriteString("      {\n")
				fmt.Fprintf(&buf, "        \"upper_bound\": %d,\n", b.upperBound)
				fmt.Fprintf(&buf, "        \"count\": %d\n", b.count)
				if bi == len(hist)-1 {
					buf.WriteString("      }\n")
				} else {
					buf.WriteString("      },\n")
				}
			}
			buf.WriteString("    ]")
		}
		if mi == len(metrics)-1 {
			buf.WriteString("\n")
		} else {
			buf.WriteString(",\n")
		}
	}
	buf.WriteString("  },\n")
	buf.WriteString("  \"tool_version\": \"eventq/0.5.0\"\n")
	buf.WriteString("}\n")

	tmp := histogramPath + ".tmp"
	if err := os.WriteFile(tmp, []byte(buf.String()), 0644); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	if err := os.Rename(tmp, histogramPath); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}
'''
src += r11_helpers

if src == orig:
    sys.exit("round_11 patch: no modifications applied")

with open(path, "w") as f:
    f.write(src)

print("round_11 patch: applied")
PYEOF

cd /app
/usr/local/go/bin/go build -o /app/eventq ./cmd/eventq
ls -la /app/eventq
