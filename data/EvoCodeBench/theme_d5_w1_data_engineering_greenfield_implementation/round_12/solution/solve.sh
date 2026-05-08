#!/bin/bash
# Round 12 — EXTENSION: --run-provenance + --run-provenance-digest
# + --run-provenance-strict standalone run-provenance sidecar listing
# the explicitly-set flags on the current ingest invocation, a pinned
# tool_version, a pinned inputs_fingerprint (sha256 of concatenated
# per-shard sha256 hex strings in basename-ascending order), and a
# shard_count; plus a content-addressed companion digest sidecar; plus
# an optional strict mode that adds argv_sha256 + env_fingerprint keys
# and rejects empty input directories.
#
# When all three flags are omitted (the default), every Round 1-11
# output is byte-identical to the Round 11 baseline on every fixture
# and every flag combination, AND the 20-phase R12 baseline bytes are
# byte-for-byte preserved. When --run-provenance <path> is supplied,
# the binary writes a deterministic pretty-printed JSON file
# enumerating only the flags observed via fs.Visit, in a pinned
# enumeration order (independent of argv order). When
# --run-provenance-digest <path> is also supplied (requires
# --run-provenance), a small content-addressed companion sidecar binds
# the provenance file bytes to a sha256. When
# --run-provenance-strict is set (requires --run-provenance), the
# provenance file gains two extra top-level keys (argv_sha256,
# env_fingerprint) and the ingest rejects empty input directories.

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
   ! grep -q 'session-policy' /app/internal/pipeline/ingest.go || \
   ! grep -q 'sharding-report' /app/internal/pipeline/ingest.go; then
    NEED_CHAIN=1
fi
if [ "$NEED_CHAIN" = "1" ]; then
    ensure_round 1  || { echo "round_12: cannot locate round_1/solution/solve.sh"  >&2; exit 1; }
    ensure_round 5  || { echo "round_12: cannot locate round_5/solution/solve.sh"  >&2; exit 1; }
    ensure_round 6  || { echo "round_12: cannot locate round_6/solution/solve.sh"  >&2; exit 1; }
    ensure_round 7  || { echo "round_12: cannot locate round_7/solution/solve.sh"  >&2; exit 1; }
    ensure_round 8  || { echo "round_12: cannot locate round_8/solution/solve.sh"  >&2; exit 1; }
    ensure_round 9  || { echo "round_12: cannot locate round_9/solution/solve.sh"  >&2; exit 1; }
    ensure_round 10 || { echo "round_12: cannot locate round_10/solution/solve.sh" >&2; exit 1; }
    ensure_round 11 || { echo "round_12: cannot locate round_11/solution/solve.sh" >&2; exit 1; }
fi

python3 - <<'PYEOF'
import sys

path = "/app/internal/pipeline/ingest.go"
with open(path, "r") as f:
    src = f.read()
orig = src

if 'run-provenance-strict' in src:
    print("round_12 patch: already applied, skipping")
    sys.exit(0)

# 1. Register the new flags right after R11's --sharding-report-strict.
flag_anchor = (
    '\tshardingReportStrict := fs.Bool("sharding-report-strict", false, "")\n'
    '\tshardingReportStrictSet := false\n'
)
if flag_anchor not in src:
    sys.exit("round_12 patch: R11 flag anchor missing (need R11 applied)")
src = src.replace(
    flag_anchor,
    flag_anchor
    + '\trunProvenance := fs.String("run-provenance", "", "")\n'
    + '\trunProvenanceSet := false\n'
    + '\trunProvenanceDigest := fs.String("run-provenance-digest", "", "")\n'
    + '\trunProvenanceDigestSet := false\n'
    + '\trunProvenanceStrict := fs.Bool("run-provenance-strict", false, "")\n'
    + '\trunProvenanceStrictSet := false\n',
    1,
)

# 2. Track explicit presence via fs.Visit.
visit_anchor = (
    '\t\tif f.Name == "sharding-report-strict" {\n'
    '\t\t\tshardingReportStrictSet = true\n'
    '\t\t}\n'
)
if visit_anchor not in src:
    sys.exit("round_12 patch: R11 visit anchor missing")
src = src.replace(
    visit_anchor,
    visit_anchor
    + '\t\tif f.Name == "run-provenance" {\n'
    + '\t\t\trunProvenanceSet = true\n'
    + '\t\t}\n'
    + '\t\tif f.Name == "run-provenance-digest" {\n'
    + '\t\t\trunProvenanceDigestSet = true\n'
    + '\t\t}\n'
    + '\t\tif f.Name == "run-provenance-strict" {\n'
    + '\t\t\trunProvenanceStrictSet = true\n'
    + '\t\t}\n',
    1,
)

# 3. Usage-error validation. Runs BEFORE any output file is written.
#    Order: run-provenance (empty, parent-dir)
#           -> run-provenance-digest (empty, requires-run-provenance, parent-dir).
r11_tail_anchor = (
    '\tif shardingReportStrictSet && *shardingReportStrict {\n'
    '\t\tif !shardingReportSet {\n'
    '\t\t\treturn newUsageError("ingest: --sharding-report-strict requires --sharding-report")\n'
    '\t\t}\n'
    '\t\tr11ShardingReportStrictEnabled = true\n'
    '\t}\n'
)
if r11_tail_anchor not in src:
    sys.exit("round_12 patch: R11 validation-tail anchor missing")
r12_validation = (
    '\tif runProvenanceSet {\n'
    '\t\tif *runProvenance == "" {\n'
    '\t\t\treturn newUsageError("ingest: --run-provenance: value must be non-empty")\n'
    '\t\t}\n'
    '\t\tparent := filepath.Dir(*runProvenance)\n'
    '\t\tif parent == "" {\n'
    '\t\t\tparent = "."\n'
    '\t\t}\n'
    '\t\tif st, err := os.Stat(parent); err != nil || !st.IsDir() {\n'
    '\t\t\treturn newUsageError("ingest --run-provenance parent directory does not exist")\n'
    '\t\t}\n'
    '\t\tr12RunProvenancePath = *runProvenance\n'
    '\t\tr12RunProvenanceEnabled = true\n'
    '\t}\n'
    '\tif runProvenanceDigestSet {\n'
    '\t\tif *runProvenanceDigest == "" {\n'
    '\t\t\treturn newUsageError("ingest: --run-provenance-digest: value must be non-empty")\n'
    '\t\t}\n'
    '\t\tif !runProvenanceSet {\n'
    '\t\t\treturn newUsageError("ingest: --run-provenance-digest requires --run-provenance")\n'
    '\t\t}\n'
    '\t\tparent := filepath.Dir(*runProvenanceDigest)\n'
    '\t\tif parent == "" {\n'
    '\t\t\tparent = "."\n'
    '\t\t}\n'
    '\t\tif st, err := os.Stat(parent); err != nil || !st.IsDir() {\n'
    '\t\t\treturn newUsageError("ingest --run-provenance-digest parent directory does not exist")\n'
    '\t\t}\n'
    '\t\tr12RunProvenanceDigestPath = *runProvenanceDigest\n'
    '\t\tr12RunProvenanceDigestEnabled = true\n'
    '\t}\n'
    '\tif runProvenanceStrictSet {\n'
    '\t\tif !runProvenanceSet {\n'
    '\t\t\treturn newUsageError("ingest: --run-provenance-strict requires --run-provenance")\n'
    '\t\t}\n'
    '\t\tif *runProvenanceStrict {\n'
    '\t\t\tr12RunProvenanceStrictEnabled = true\n'
    '\t\t\tnames, err := r12ListShards(*inputDir)\n'
    '\t\t\tif err != nil {\n'
    '\t\t\t\treturn newUsageError("ingest --run-provenance-strict: input-dir has no conforming shards")\n'
    '\t\t\t}\n'
    '\t\t\tif len(names) == 0 {\n'
    '\t\t\t\treturn newUsageError("ingest --run-provenance-strict: input-dir has no conforming shards")\n'
    '\t\t\t}\n'
    '\t\t}\n'
    '\t}\n'
    '\t// r12 capture: pass the observed-flags map down to emitters.\n'
    '\tr12ObservedFlags = map[string]interface{}{}\n'
    '\tfs.Visit(func(f *flag.Flag) {\n'
    '\t\tswitch f.Name {\n'
    '\t\tcase "session-gap", "watermark-lag", "pending-ttl", "max-open-sessions",\n'
    '\t\t\t"audit-log-rotate-bytes", "rates-max-staleness", "fixed-window-seconds":\n'
    '\t\t\tif iv, err := strconv.ParseInt(f.Value.String(), 10, 64); err == nil {\n'
    '\t\t\t\tr12ObservedFlags[f.Name] = iv\n'
    '\t\t\t} else {\n'
    '\t\t\t\tr12ObservedFlags[f.Name] = f.Value.String()\n'
    '\t\t\t}\n'
    '\t\tcase "state-strict", "rates-strict", "strict-late-audit",\n'
    '\t\t\t"summary-schema-strict", "rejects-format-header", "sharding-report-strict",\n'
    '\t\t\t"run-provenance-strict":\n'
    '\t\t\tif bv, err := strconv.ParseBool(f.Value.String()); err == nil {\n'
    '\t\t\t\tr12ObservedFlags[f.Name] = bv\n'
    '\t\t\t} else {\n'
    '\t\t\t\tr12ObservedFlags[f.Name] = f.Value.String()\n'
    '\t\t\t}\n'
    '\t\tdefault:\n'
    '\t\t\tr12ObservedFlags[f.Name] = f.Value.String()\n'
    '\t\t}\n'
    '\t})\n'
)
src = src.replace(r11_tail_anchor, r11_tail_anchor + r12_validation, 1)

# 4. Emit the sidecar(s) AFTER R11's sharding-report emission block.
r11_emission_anchor = (
    '\t\tif r11ShardingReportHistogramEnabled {\n'
    '\t\t\tif err := r11WriteShardingReportHistogram(r11ShardingReportHistogramPath, r11ShardingReportPath); err != nil {\n'
    '\t\t\t\treturn fmt.Errorf("sharding-report-histogram: %w", err)\n'
    '\t\t\t}\n'
    '\t\t}\n'
    '\t}\n'
)
if r11_emission_anchor not in src:
    sys.exit("round_12 patch: R11 emission anchor missing")
r12_emission = (
    '\tif r12RunProvenanceEnabled {\n'
    '\t\tif err := r12WriteRunProvenance(r12RunProvenancePath, *inputDir, r12ObservedFlags, r12RunProvenanceStrictEnabled); err != nil {\n'
    '\t\t\treturn fmt.Errorf("run-provenance: %w", err)\n'
    '\t\t}\n'
    '\t\tif r12RunProvenanceDigestEnabled {\n'
    '\t\t\tif err := r12WriteRunProvenanceDigest(r12RunProvenanceDigestPath, r12RunProvenancePath); err != nil {\n'
    '\t\t\t\treturn fmt.Errorf("run-provenance-digest: %w", err)\n'
    '\t\t\t}\n'
    '\t\t}\n'
    '\t}\n'
)
src = src.replace(r11_emission_anchor, r11_emission_anchor + r12_emission, 1)

# 5. Make sure "strconv" is imported. The R1-11 chain already imports it
#    in every code path we rely on, but double-check; if not present,
#    insert it into the first import block.
if '"strconv"' not in src:
    # Find the first "import (" block and append strconv.
    imp = 'import (\n'
    i = src.find(imp)
    if i < 0:
        sys.exit("round_12 patch: no import block found")
    j = src.find(')', i)
    if j < 0:
        sys.exit("round_12 patch: malformed import block")
    src = src[:j] + '\t"strconv"\n' + src[j:]

# 6. Append package-level globals + writer helpers at end of file.
r12_helpers = r'''

// ---------------------------- Round 12 run provenance ----------------------------

// r12RunProvenancePath is the resolved --run-provenance value for the
// current ingest invocation. Empty when the flag is absent.
var r12RunProvenancePath = ""

// r12RunProvenanceEnabled is true when --run-provenance was explicitly set.
// Gates the emission; when false, no sidecar is produced.
var r12RunProvenanceEnabled = false

// r12RunProvenanceDigestPath is the resolved --run-provenance-digest value.
var r12RunProvenanceDigestPath = ""

// r12RunProvenanceDigestEnabled is true when --run-provenance-digest is set.
var r12RunProvenanceDigestEnabled = false

// r12RunProvenanceStrictEnabled is true when --run-provenance-strict is
// explicitly set to `true`. When false (flag absent OR explicitly
// false), provenance emission uses the 5-key default layout byte-for-
// byte identical to the 20-phase R12 baseline.
var r12RunProvenanceStrictEnabled = false

// r12ObservedFlags captures each flag observed via fs.Visit with its
// value decoded to its canonical JSON type (int64 for integer-valued
// flags, bool for boolean-valued flags, string for everything else).
// Populated by the validation block before emission.
var r12ObservedFlags = map[string]interface{}{}

// r12ProvenanceFlagOrder is the pinned enumeration order for the
// run-provenance `flags` object. Only keys that appear in
// r12ObservedFlags are written; the rest are omitted. The order is
// independent of argv order.
var r12ProvenanceFlagOrder = []string{
	"input-dir", "rates", "output", "rejects", "session-gap", "watermark-lag",
	"state-in", "state-out", "pending-ttl", "max-open-sessions", "state-strict",
	"audit-log", "audit-log-digest", "audit-log-rotate-bytes",
	"rates-strict", "rates-max-staleness",
	"ingest-id", "out-parquet-manifest", "manifest-signature",
	"dedup-policy", "strict-late-audit",
	"summary-schema-out", "summary-schema-digest", "summary-schema-strict", "summary-schema-index",
	"rejects-format", "rejects-format-header",
	"session-policy", "fixed-window-seconds",
	"sharding-report", "sharding-report-digest", "sharding-report-index",
	"sharding-report-histogram", "sharding-report-sort", "sharding-report-strict",
	"run-provenance", "run-provenance-digest", "run-provenance-strict",
}

// r12WriteRunProvenance writes the standalone run-provenance sidecar.
// The emitted file has a pinned key order (schema_version, tool_version,
// flags, inputs_fingerprint, shard_count). `flags` enumerates each key
// in r12ObservedFlags in the pinned r12ProvenanceFlagOrder sequence.
// `inputs_fingerprint` is the sha256 hex of the concatenated per-shard
// sha256 hex strings in basename-ascending order; when input-dir has
// zero shards, the fingerprint is sha256("") = the 64-char pinned
// literal for the empty byte string.
func r12WriteRunProvenance(
	path, inputDir string,
	observed map[string]interface{},
	strict bool,
) error {
	// Enumerate conforming shards in basename-ascending order. Reuse the
	// R1 helper `listShards` when available; otherwise fall back to the
	// directory listing.
	names, err := r12ListShards(inputDir)
	if err != nil {
		return err
	}

	// Compute inputs_fingerprint.
	concatHex := strings.Builder{}
	for _, n := range names {
		sh, _, err := fileStat(filepath.Join(inputDir, n))
		if err != nil {
			return err
		}
		concatHex.WriteString(sh)
	}
	fpSum := sha256.Sum256([]byte(concatHex.String()))
	fingerprint := hex.EncodeToString(fpSum[:])

	var buf strings.Builder
	buf.WriteString("{\n")
	buf.WriteString("  \"schema_version\": \"eventq.run-provenance/v1\",\n")
	buf.WriteString("  \"tool_version\": \"eventq/0.5.0\",\n")

	// flags object.
	// Pre-compute which pinned keys are actually present in observed.
	present := make([]string, 0, len(r12ProvenanceFlagOrder))
	for _, k := range r12ProvenanceFlagOrder {
		if _, ok := observed[k]; ok {
			present = append(present, k)
		}
	}
	if len(present) == 0 {
		buf.WriteString("  \"flags\": {},\n")
	} else {
		buf.WriteString("  \"flags\": {\n")
		for i, k := range present {
			v := observed[k]
			buf.WriteString("    ")
			fmt.Fprintf(&buf, "%q: ", k)
			switch x := v.(type) {
			case bool:
				if x {
					buf.WriteString("true")
				} else {
					buf.WriteString("false")
				}
			case int64:
				fmt.Fprintf(&buf, "%d", x)
			case int:
				fmt.Fprintf(&buf, "%d", x)
			case string:
				fmt.Fprintf(&buf, "%q", x)
			default:
				// Fallback: string cast.
				fmt.Fprintf(&buf, "%q", fmt.Sprintf("%v", x))
			}
			if i == len(present)-1 {
				buf.WriteString("\n")
			} else {
				buf.WriteString(",\n")
			}
		}
		buf.WriteString("  },\n")
	}

	fmt.Fprintf(&buf, "  \"inputs_fingerprint\": %q,\n", fingerprint)
	if strict {
		fmt.Fprintf(&buf, "  \"shard_count\": %d,\n", len(names))
		argvHash := r12ArgvSha256()
		envHash := r12EnvFingerprint()
		fmt.Fprintf(&buf, "  \"argv_sha256\": %q,\n", argvHash)
		fmt.Fprintf(&buf, "  \"env_fingerprint\": %q\n", envHash)
	} else {
		fmt.Fprintf(&buf, "  \"shard_count\": %d\n", len(names))
	}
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

// r12WriteRunProvenanceDigest writes the digest sidecar. Computes the
// sha256 and byte size of the freshly-renamed provenance file.
func r12WriteRunProvenanceDigest(digestPath, provenancePath string) error {
	data, err := os.ReadFile(provenancePath)
	if err != nil {
		return err
	}
	h := sha256.Sum256(data)
	sha := hex.EncodeToString(h[:])
	size := int64(len(data))

	var buf strings.Builder
	buf.WriteString("{\n")
	buf.WriteString("  \"schema_version\": \"eventq.run-provenance-digest/v1\",\n")
	fmt.Fprintf(&buf, "  \"provenance_path\": %q,\n", filepath.Base(provenancePath))
	fmt.Fprintf(&buf, "  \"provenance_sha256\": %q,\n", sha)
	fmt.Fprintf(&buf, "  \"provenance_bytes\": %d,\n", size)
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

// r12ListShards enumerates conforming shards under inputDir in basename-
// ascending order. Conforming means any regular file whose name ends in
// ".ndjson" (the R1 convention). Directories and dotfiles are skipped.
func r12ListShards(inputDir string) ([]string, error) {
	entries, err := os.ReadDir(inputDir)
	if err != nil {
		return nil, err
	}
	names := make([]string, 0, len(entries))
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		n := e.Name()
		if strings.HasPrefix(n, ".") {
			continue
		}
		if !strings.HasSuffix(n, ".ndjson") {
			continue
		}
		names = append(names, n)
	}
	sort.Strings(names)
	return names, nil
}

// r12ArgvSha256 computes the path-independent argv hash for strict mode.
// Input tokens are os.Args[1:]. Any token whose raw bytes contain '/'
// is dropped (this removes path-valued flag values like --input-dir
// /tmp/x as well as the 'x' value of raw positional path tokens).
// The remaining tokens are joined by a single ASCII space and the
// UTF-8 bytes are sha256'd. When every token is dropped, the hashed
// input is the empty byte string (sha256 literal returned).
func r12ArgvSha256() string {
	kept := make([]string, 0, len(os.Args))
	for i, tok := range os.Args {
		if i == 0 {
			continue
		}
		if strings.Contains(tok, "/") {
			continue
		}
		kept = append(kept, tok)
	}
	joined := strings.Join(kept, " ")
	sum := sha256.Sum256([]byte(joined))
	return hex.EncodeToString(sum[:])
}

// r12EnvFingerprint computes the redacted EVENTQ_* environment
// fingerprint for strict mode. Iterate os.Environ(); retain every
// entry whose NAME prefix is EVENTQ_ (case-sensitive ASCII literal).
// Redact by taking the NAME only. Sort ASCII-ascending. Join with LF
// terminators (one LF after each name, including the last). Hash the
// UTF-8 bytes. Empty name-set hashes the empty byte string.
func r12EnvFingerprint() string {
	names := make([]string, 0)
	for _, kv := range os.Environ() {
		eq := strings.IndexByte(kv, '=')
		if eq < 0 {
			continue
		}
		name := kv[:eq]
		if !strings.HasPrefix(name, "EVENTQ_") {
			continue
		}
		names = append(names, name)
	}
	sort.Strings(names)
	var buf strings.Builder
	for _, n := range names {
		buf.WriteString(n)
		buf.WriteByte('\n')
	}
	sum := sha256.Sum256([]byte(buf.String()))
	return hex.EncodeToString(sum[:])
}
'''
src += r12_helpers

if src == orig:
    sys.exit("round_12 patch: no modifications applied")

with open(path, "w") as f:
    f.write(src)

print("round_12 patch: applied")
PYEOF

cd /app
/usr/local/go/bin/go build -o /app/eventq ./cmd/eventq
ls -la /app/eventq
