#!/bin/bash
# Round 13 — CORRECTION: --summary-time-range-policy <accepted|observed>
# reconciles --output's summary.time_range with the broader corpus used
# by the Round 11 sharding-report (every JSON-parsed line with a valid
# RFC 3339 UTC ts, regardless of audit bucket).
#
# Default (flag absent) and `accepted` preserve Round 1-12 byte-identity
# on every output. Under `observed`, only the two `time_range` value
# lines of --output are rewritten to span the broader corpus; every
# other sidecar byte is unchanged. When --run-provenance is also set,
# the observed argv token is recorded under flags["summary-time-range-
# policy"] in the pinned enumeration order (appended after
# run-provenance-strict).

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
   ! grep -q 'sharding-report' /app/internal/pipeline/ingest.go || \
   ! grep -q 'run-provenance' /app/internal/pipeline/ingest.go; then
    NEED_CHAIN=1
fi
if [ "$NEED_CHAIN" = "1" ]; then
    ensure_round 1  || { echo "round_13: cannot locate round_1/solution/solve.sh"  >&2; exit 1; }
    ensure_round 5  || { echo "round_13: cannot locate round_5/solution/solve.sh"  >&2; exit 1; }
    ensure_round 6  || { echo "round_13: cannot locate round_6/solution/solve.sh"  >&2; exit 1; }
    ensure_round 7  || { echo "round_13: cannot locate round_7/solution/solve.sh"  >&2; exit 1; }
    ensure_round 8  || { echo "round_13: cannot locate round_8/solution/solve.sh"  >&2; exit 1; }
    ensure_round 9  || { echo "round_13: cannot locate round_9/solution/solve.sh"  >&2; exit 1; }
    ensure_round 10 || { echo "round_13: cannot locate round_10/solution/solve.sh" >&2; exit 1; }
    ensure_round 11 || { echo "round_13: cannot locate round_11/solution/solve.sh" >&2; exit 1; }
    ensure_round 12 || { echo "round_13: cannot locate round_12/solution/solve.sh" >&2; exit 1; }
fi

python3 - <<'PYEOF'
import sys

path = "/app/internal/pipeline/ingest.go"
with open(path, "r") as f:
    src = f.read()
orig = src

if 'summary-time-range-policy' in src:
    print("round_13 patch: already applied, skipping")
    sys.exit(0)

# 1. Register the flag right after R12's --run-provenance-strict.
flag_anchor = (
    '\trunProvenanceStrict := fs.Bool("run-provenance-strict", false, "")\n'
    '\trunProvenanceStrictSet := false\n'
)
if flag_anchor not in src:
    sys.exit("round_13 patch: R12 flag anchor missing (need R12 applied)")
src = src.replace(
    flag_anchor,
    flag_anchor
    + '\tsummaryTimeRangePolicy := fs.String("summary-time-range-policy", "", "")\n'
    + '\tsummaryTimeRangePolicySet := false\n',
    1,
)

# 2. Track explicit presence via fs.Visit.
visit_anchor = (
    '\t\tif f.Name == "run-provenance-strict" {\n'
    '\t\t\trunProvenanceStrictSet = true\n'
    '\t\t}\n'
)
if visit_anchor not in src:
    sys.exit("round_13 patch: R12 visit anchor missing")
src = src.replace(
    visit_anchor,
    visit_anchor
    + '\t\tif f.Name == "summary-time-range-policy" {\n'
    + '\t\t\tsummaryTimeRangePolicySet = true\n'
    + '\t\t}\n',
    1,
)

# 3. Usage-error validation runs BEFORE any output file is written.
#    Add checks right after R12's validation block (identified by the
#    r12ObservedFlags capture terminator).
r12_tail_anchor = (
    '\t// r12 capture: pass the observed-flags map down to emitters.\n'
)
if r12_tail_anchor not in src:
    sys.exit("round_13 patch: R12 validation-tail anchor missing")
r13_validation = (
    '\tif summaryTimeRangePolicySet {\n'
    '\t\tif *summaryTimeRangePolicy == "" {\n'
    '\t\t\treturn newUsageError("ingest: --summary-time-range-policy: value must be non-empty")\n'
    '\t\t}\n'
    '\t\tswitch *summaryTimeRangePolicy {\n'
    '\t\tcase "accepted", "observed", "strict-observed":\n'
    '\t\tdefault:\n'
    '\t\t\treturn newUsageError("ingest: --summary-time-range-policy: value must be one of accepted|observed|strict-observed")\n'
    '\t\t}\n'
    '\t\tr13SummaryTimeRangePolicy = *summaryTimeRangePolicy\n'
    '\t\tr13SummaryTimeRangePolicySet = true\n'
    '\t}\n'
)
src = src.replace(r12_tail_anchor, r13_validation + r12_tail_anchor, 1)

# 4. After R12 emission (which is the LAST emission in the chain prior
#    to R13), apply the time-range rewrite to --output when policy is
#    observed. We locate the end of the R12 emission block and append
#    our rewrite. The R12 emission block is self-contained:
r12_emission_anchor = (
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
if r12_emission_anchor not in src:
    sys.exit("round_13 patch: R12 emission anchor missing")
r13_emission = (
    '\tif r13SummaryTimeRangePolicySet && r13SummaryTimeRangePolicy == "observed" {\n'
    '\t\tif err := r13RewriteSummaryTimeRange(*output, *inputDir); err != nil {\n'
    '\t\t\treturn fmt.Errorf("summary-time-range-policy: %w", err)\n'
    '\t\t}\n'
    '\t}\n'
    '\tif r13SummaryTimeRangePolicySet && r13SummaryTimeRangePolicy == "strict-observed" {\n'
    '\t\tdiverged, accMin, accMax, obsMin, obsMax, err := r13CheckStrictObserved(*output, *inputDir)\n'
    '\t\tif err != nil {\n'
    '\t\t\treturn fmt.Errorf("summary-time-range-policy: %w", err)\n'
    '\t\t}\n'
    '\t\tif diverged {\n'
    '\t\t\tr13DeleteAllSidecars(fs)\n'
    '\t\t\treturn newUsageError(fmt.Sprintf("ingest: --summary-time-range-policy: strict-observed divergence: accepted=[%s,%s] observed=[%s,%s]", accMin, accMax, obsMin, obsMax))\n'
    '\t\t}\n'
    '\t}\n'
)
# Insert r13_emission AFTER the r12_emission_anchor block in source order
# (time-range rewrite runs after every other emission is finalized so
# that sidecar bytes observing --output content are unaffected — there
# are none in R1-12, but the ordering matches the "runs last" contract).
src = src.replace(r12_emission_anchor, r12_emission_anchor + r13_emission, 1)

# 5. Append the --summary-time-range-policy key to the pinned
#    provenance flag enumeration order, right after run-provenance-
#    strict. The R12 helper defines `r12ProvenanceFlagOrder`; extend it
#    in-place by rewriting the closing bracket line.
flag_order_anchor = (
    '\t"run-provenance", "run-provenance-digest", "run-provenance-strict",\n'
    '}\n'
)
if flag_order_anchor not in src:
    sys.exit("round_13 patch: R12 flag order anchor missing")
src = src.replace(
    flag_order_anchor,
    '\t"run-provenance", "run-provenance-digest", "run-provenance-strict",\n'
    '\t"summary-time-range-policy",\n'
    '}\n',
    1,
)

# 6. Append R13 globals + helpers at end of file.
r13_helpers = r'''

// ---------------------------- Round 13 summary time-range policy ----------------------------

// r13SummaryTimeRangePolicy holds the resolved value of
// --summary-time-range-policy for the current ingest invocation.
// Only "accepted" or "observed" are possible after validation; the
// zero value ("") indicates the flag is absent.
var r13SummaryTimeRangePolicy = ""

// r13SummaryTimeRangePolicySet is true when the flag was explicitly
// supplied on argv. When false, no rewrite is attempted and R1-12
// byte-identity is preserved.
var r13SummaryTimeRangePolicySet = false

// r13Rfc3339UtcPattern matches the exact Round 1 timestamp form
// YYYY-MM-DDTHH:MM:SSZ with four-digit year, two-digit month/day,
// two-digit hour/minute/second, and the literal trailing `Z`.
var r13Rfc3339UtcPattern = regexp.MustCompile(`^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$`)

// r13TimeRangeBlockPattern captures the two-line `time_range` block
// inside --output. Because the Round 1-12 writer always emits the block
// with exact 4-space indentation for the inner keys and 2-space
// indentation for the outer key, and both fields appear inside the
// same JSON object, the regex is scoped tight enough to avoid matching
// any other sub-object's inner `min` / `max` fields.
var r13TimeRangeBlockPattern = regexp.MustCompile(
	`(?m)^(  "time_range": \{\n)` +
		`    "min": (?:null|"[0-9T:Z\-]+"),\n` +
		`    "max": (?:null|"[0-9T:Z\-]+")\n` +
		`(  \},\n)`,
)

// r13ObservedTimeRange walks every conforming shard in inputDir,
// reads each NDJSON line, and collects the min/max ts across every
// line that (a) parsed as a JSON object and (b) carried a `ts` field
// whose value is an RFC 3339 UTC timestamp of the exact Round 1 form.
// Returns (min, max, any) where `any` is false if zero lines
// contributed (emit JSON null); otherwise both strings are the
// lexicographic min and max of the collected ts strings.
func r13ObservedTimeRange(inputDir string) (string, string, bool, error) {
	names, err := r12ListShards(inputDir)
	if err != nil {
		return "", "", false, err
	}
	var minTS, maxTS string
	any := false
	for _, n := range names {
		data, err := os.ReadFile(filepath.Join(inputDir, n))
		if err != nil {
			return "", "", false, err
		}
		// Iterate raw lines. Round 1 NDJSON is LF-separated; a trailing
		// LF leaves an empty final line which we skip. We deliberately
		// avoid bufio.Scanner's default max-line limit so extremely
		// long lines still parse cleanly.
		start := 0
		for i := 0; i <= len(data); i++ {
			if i < len(data) && data[i] != '\n' {
				continue
			}
			line := data[start:i]
			start = i + 1
			if len(line) == 0 {
				continue
			}
			var obj map[string]interface{}
			if err := json.Unmarshal(line, &obj); err != nil {
				continue
			}
			raw, ok := obj["ts"]
			if !ok {
				continue
			}
			tsStr, ok := raw.(string)
			if !ok {
				continue
			}
			if !r13Rfc3339UtcPattern.MatchString(tsStr) {
				continue
			}
			if !any {
				minTS = tsStr
				maxTS = tsStr
				any = true
				continue
			}
			if tsStr < minTS {
				minTS = tsStr
			}
			if tsStr > maxTS {
				maxTS = tsStr
			}
		}
	}
	return minTS, maxTS, any, nil
}

// r13ReadAcceptedTimeRange parses the finalized --output file and
// returns the time_range.min / time_range.max values. A JSON null for
// either yields the empty string. This is the range under the accepted
// (default) policy, as produced by the R1-12 baseline writer.
func r13ReadAcceptedTimeRange(outputPath string) (string, string, error) {
	data, err := os.ReadFile(outputPath)
	if err != nil {
		return "", "", err
	}
	var doc map[string]interface{}
	if err := json.Unmarshal(data, &doc); err != nil {
		return "", "", fmt.Errorf("read accepted time_range: %w", err)
	}
	trRaw, ok := doc["time_range"]
	if !ok {
		return "", "", nil
	}
	tr, ok := trRaw.(map[string]interface{})
	if !ok {
		return "", "", nil
	}
	asStr := func(v interface{}) string {
		if v == nil {
			return ""
		}
		if s, ok := v.(string); ok {
			return s
		}
		return ""
	}
	return asStr(tr["min"]), asStr(tr["max"]), nil
}

// r13CheckStrictObserved is the strict-observed guard: it reads the
// accepted time_range from the finalized --output, recomputes the
// observed time_range from the broader corpus, and reports whether
// the two diverge. Both halves of the range (min and max) participate
// in the comparison; divergence is reported if EITHER differs. When
// the accepted range is null (empty), the observed range must also be
// null for coincidence.
func r13CheckStrictObserved(outputPath, inputDir string) (bool, string, string, string, string, error) {
	accMin, accMax, err := r13ReadAcceptedTimeRange(outputPath)
	if err != nil {
		return false, "", "", "", "", err
	}
	obsMin, obsMax, any, err := r13ObservedTimeRange(inputDir)
	if err != nil {
		return false, "", "", "", "", err
	}
	accMinRendered := accMin
	if accMinRendered == "" {
		accMinRendered = "null"
	}
	accMaxRendered := accMax
	if accMaxRendered == "" {
		accMaxRendered = "null"
	}
	obsMinRendered := obsMin
	obsMaxRendered := obsMax
	if !any {
		obsMinRendered = "null"
		obsMaxRendered = "null"
	}
	diverged := accMinRendered != obsMinRendered || accMaxRendered != obsMaxRendered
	return diverged, accMinRendered, accMaxRendered, obsMinRendered, obsMaxRendered, nil
}

// r13DeleteAllSidecars removes every output path referenced by the
// FlagSet's explicitly-visited string-valued flags whose name ends in a
// known path suffix or is one of the core output flags. This satisfies
// the strict-observed atomicity contract: on divergence, no output
// files remain on disk.
func r13DeleteAllSidecars(fs *flag.FlagSet) {
	candidates := map[string]bool{
		"output": true, "rejects": true,
		"state-out": true, "audit-log": true, "audit-log-digest": true,
		"out-parquet-manifest": true, "manifest-signature": true,
		"summary-schema-out": true, "summary-schema-digest": true,
		"summary-schema-index": true,
		"sharding-report": true, "sharding-report-digest": true,
		"sharding-report-index": true, "sharding-report-histogram": true,
		"run-provenance": true, "run-provenance-digest": true,
	}
	fs.Visit(func(f *flag.Flag) {
		if !candidates[f.Name] {
			return
		}
		path := f.Value.String()
		if path == "" {
			return
		}
		_ = os.Remove(path)
		_ = os.Remove(path + ".tmp")
	})
}

// r13RewriteSummaryTimeRange rewrites the two-line `time_range` block
// inside the already-finalized --output file to reflect the observed
// (broader) corpus. All other bytes are preserved byte-for-byte. The
// rewrite is atomic: .tmp + rename.
func r13RewriteSummaryTimeRange(outputPath, inputDir string) error {
	data, err := os.ReadFile(outputPath)
	if err != nil {
		return err
	}
	minTS, maxTS, any, err := r13ObservedTimeRange(inputDir)
	if err != nil {
		return err
	}
	var replacement string
	if !any {
		replacement = "$1" + "    \"min\": null,\n" + "    \"max\": null\n" + "$2"
	} else {
		replacement = fmt.Sprintf("$1    \"min\": %q,\n    \"max\": %q\n$2", minTS, maxTS)
	}
	loc := r13TimeRangeBlockPattern.FindIndex(data)
	if loc == nil {
		return fmt.Errorf("summary-time-range-policy: time_range block not found in %s", outputPath)
	}
	out := r13TimeRangeBlockPattern.ReplaceAll(data, []byte(replacement))
	tmp := outputPath + ".tmp"
	if err := os.WriteFile(tmp, out, 0644); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	if err := os.Rename(tmp, outputPath); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}
'''
src += r13_helpers

# 7. Ensure "regexp" and "encoding/json" are imported. The R1-12 chain
#    imports encoding/json already, but regexp may be missing.
if '"regexp"' not in src:
    imp = 'import (\n'
    i = src.find(imp)
    if i < 0:
        sys.exit("round_13 patch: no import block found")
    j = src.find(')', i)
    if j < 0:
        sys.exit("round_13 patch: malformed import block")
    src = src[:j] + '\t"regexp"\n' + src[j:]

if src == orig:
    sys.exit("round_13 patch: no modifications applied")

with open(path, "w") as f:
    f.write(src)

print("round_13 patch: applied")
PYEOF

cd /app
/usr/local/go/bin/go build -o /app/eventq ./cmd/eventq
ls -la /app/eventq
