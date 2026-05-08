#!/bin/bash

# === Test Framework ===
PASS=0
FAIL=0
TOTAL=0

pass_test() {
    echo "PASS: $1"
    PASS=$((PASS + 1))
    TOTAL=$((TOTAL + 1))
}

fail_test() {
    echo "FAIL: $1 -- $2"
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
}

json_field() {
    echo "$1" | python3 -c "import sys,json; d=json.load(sys.stdin); print(json.dumps(d$2))" 2>/dev/null
}

json_field_raw() {
    echo "$1" | python3 -c "
import sys, json
d = json.load(sys.stdin)
v = d$2
if isinstance(v, bool):
    print('true' if v else 'false')
elif isinstance(v, str):
    print(v)
else:
    print(json.dumps(v))
" 2>/dev/null
}

# === Setup ===
BV=/app/buildvault
if [ ! -x "$BV" ]; then
    cd /app && go build -o buildvault . 2>/dev/null
fi

WORKDIR=$(mktemp -d /tmp/bv_test_XXXXXX)
trap "rm -rf $WORKDIR" EXIT

# ============================================================
# R1 Tests (T1-T25) - Regression coverage
# ============================================================

# T1: Basic single target build
TEST_DIR="$WORKDIR/t1"
mkdir -p "$TEST_DIR"
cat > "$TEST_DIR/hello.c" << 'CEOF'
#include <stdio.h>
int main() { printf("hello\n"); return 0; }
CEOF
cat > "$TEST_DIR/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"hello","sources":["hello.c"],"compiler":"gcc","flags":["-O0"],"output":"hello"}]}
JEOF
OUTPUT=$($BV build "$TEST_DIR/manifest.json" 2>"$WORKDIR/t1_stderr.txt")
EC=$?
if [ $EC -eq 0 ]; then pass_test "T1: basic build exits 0"; else fail_test "T1: basic build exits 0" "exit code $EC"; fi
FP=$(json_field_raw "$OUTPUT" '["targets"][0]["fingerprint"]')
if [ ${#FP} -eq 64 ]; then pass_test "T1: fingerprint is 64 hex chars"; else fail_test "T1: fingerprint is 64 hex chars" "got ${#FP}"; fi
OH=$(json_field_raw "$OUTPUT" '["targets"][0]["output_hash"]')
if [ ${#OH} -eq 64 ]; then pass_test "T1: output_hash is 64 hex chars"; else fail_test "T1: output_hash is 64 hex chars" "got ${#OH}"; fi
CACHED=$(json_field_raw "$OUTPUT" '["targets"][0]["cached"]')
if [ "$CACHED" = "false" ]; then pass_test "T1: first build not cached"; else fail_test "T1: first build not cached" "got $CACHED"; fi
if grep -q "\[building\] hello" "$WORKDIR/t1_stderr.txt"; then pass_test "T1: stderr shows [building]"; else fail_test "T1: stderr shows [building]" "missing"; fi
if grep -q "\[stored\] hello" "$WORKDIR/t1_stderr.txt"; then pass_test "T1: stderr shows [stored]"; else fail_test "T1: stderr shows [stored]" "missing"; fi

# T2: Cache hit
OUTPUT2=$($BV build "$TEST_DIR/manifest.json" 2>"$WORKDIR/t2_stderr.txt")
CACHED2=$(json_field_raw "$OUTPUT2" '["targets"][0]["cached"]')
if [ "$CACHED2" = "true" ]; then pass_test "T2: second build is cached"; else fail_test "T2: second build is cached" "got $CACHED2"; fi
if grep -q "\[cache hit\] hello" "$WORKDIR/t2_stderr.txt"; then pass_test "T2: stderr shows [cache hit]"; else fail_test "T2: stderr shows [cache hit]" "missing"; fi
FP2=$(json_field_raw "$OUTPUT2" '["targets"][0]["fingerprint"]')
if [ "$FP" = "$FP2" ]; then pass_test "T2: fingerprint stable"; else fail_test "T2: fingerprint stable" "mismatch"; fi

# T3: Fingerprint changes with source
cat > "$TEST_DIR/hello.c" << 'CEOF'
#include <stdio.h>
int main() { printf("hello world\n"); return 0; }
CEOF
OUTPUT3=$($BV build "$TEST_DIR/manifest.json" 2>/dev/null)
FP3=$(json_field_raw "$OUTPUT3" '["targets"][0]["fingerprint"]')
if [ "$FP" != "$FP3" ]; then pass_test "T3: fingerprint changes on source change"; else fail_test "T3: fingerprint changes on source change" "same"; fi

# T4: Dependencies
TEST_DIR4="$WORKDIR/t4"
mkdir -p "$TEST_DIR4"
cat > "$TEST_DIR4/base.c" << 'CEOF'
#include <stdio.h>
void base_func() { printf("base\n"); }
int main() { base_func(); return 0; }
CEOF
cat > "$TEST_DIR4/app.c" << 'CEOF'
#include <stdio.h>
int main() { printf("app\n"); return 0; }
CEOF
cat > "$TEST_DIR4/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"app","sources":["app.c"],"compiler":"gcc","flags":["-O0"],"output":"app","deps":["base"]},{"name":"base","sources":["base.c"],"compiler":"gcc","flags":["-O0"],"output":"base"}]}
JEOF
OUTPUT4=$($BV build "$TEST_DIR4/manifest.json" 2>"$WORKDIR/t4_stderr.txt")
if [ $? -eq 0 ]; then pass_test "T4: dep build exits 0"; else fail_test "T4: dep build exits 0" "non-zero"; fi
STDERR4=$(cat "$WORKDIR/t4_stderr.txt")
BASE_POS=$(echo "$STDERR4" | grep -n "\[building\] base" | head -1 | cut -d: -f1)
APP_POS=$(echo "$STDERR4" | grep -n "\[building\] app" | head -1 | cut -d: -f1)
if [ -n "$BASE_POS" ] && [ -n "$APP_POS" ] && [ "$BASE_POS" -lt "$APP_POS" ]; then pass_test "T4: base built before app"; else fail_test "T4: base built before app" "wrong order"; fi

# T5: Diamond dependencies
TEST_DIR5="$WORKDIR/t5"
mkdir -p "$TEST_DIR5"
for name in d b c a; do
cat > "$TEST_DIR5/${name}.c" << CEOF
#include <stdio.h>
int main() { printf("$name\n"); return 0; }
CEOF
done
cat > "$TEST_DIR5/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out","deps":["b","c"]},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["d"]},{"name":"c","sources":["c.c"],"compiler":"gcc","flags":["-O0"],"output":"c_out","deps":["d"]},{"name":"d","sources":["d.c"],"compiler":"gcc","flags":["-O0"],"output":"d_out"}]}
JEOF
OUTPUT5=$($BV build "$TEST_DIR5/manifest.json" 2>"$WORKDIR/t5_stderr.txt")
if [ $? -eq 0 ]; then pass_test "T5: diamond deps build exits 0"; else fail_test "T5: diamond deps build exits 0" "non-zero"; fi
STDERR5=$(cat "$WORKDIR/t5_stderr.txt")
D_COUNT=$(echo "$STDERR5" | grep -c "\[building\] d")
if [ "$D_COUNT" -eq 1 ]; then pass_test "T5: d built exactly once"; else fail_test "T5: d built exactly once" "count=$D_COUNT"; fi

# T6: Cycle detection
TEST_DIR6="$WORKDIR/t6"
mkdir -p "$TEST_DIR6"
cat > "$TEST_DIR6/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cp "$TEST_DIR6/a.c" "$TEST_DIR6/b.c"
cp "$TEST_DIR6/a.c" "$TEST_DIR6/c.c"
cat > "$TEST_DIR6/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":[],"output":"a_out","deps":["b"]},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":[],"output":"b_out","deps":["c"]},{"name":"c","sources":["c.c"],"compiler":"gcc","flags":[],"output":"c_out","deps":["a"]}]}
JEOF
$BV build "$TEST_DIR6/manifest.json" >/dev/null 2>"$WORKDIR/t6_stderr.txt"
if [ $? -eq 1 ]; then pass_test "T6: cycle detection exits 1"; else fail_test "T6: cycle detection exits 1" "wrong exit"; fi
if grep -q "dependency cycle detected:" "$WORKDIR/t6_stderr.txt" && grep -q " -> " "$WORKDIR/t6_stderr.txt"; then pass_test "T6: cycle error message"; else fail_test "T6: cycle error message" "missing"; fi

# T7: Unknown dependency
TEST_DIR7="$WORKDIR/t7"
mkdir -p "$TEST_DIR7"
cat > "$TEST_DIR7/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR7/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":[],"output":"a_out","deps":["nonexistent"]}]}
JEOF
$BV build "$TEST_DIR7/manifest.json" >/dev/null 2>"$WORKDIR/t7_stderr.txt"
if [ $? -eq 1 ]; then pass_test "T7: unknown dep exits 1"; else fail_test "T7: unknown dep exits 1" "wrong exit"; fi
if grep -q "depends on unknown target" "$WORKDIR/t7_stderr.txt"; then pass_test "T7: unknown dep error msg"; else fail_test "T7: unknown dep error msg" "missing"; fi

# T8: Duplicate target
TEST_DIR8="$WORKDIR/t8"
mkdir -p "$TEST_DIR8"
cat > "$TEST_DIR8/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR8/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"dup","sources":["a.c"],"compiler":"gcc","flags":[],"output":"d1"},{"name":"dup","sources":["a.c"],"compiler":"gcc","flags":[],"output":"d2"}]}
JEOF
$BV build "$TEST_DIR8/manifest.json" >/dev/null 2>"$WORKDIR/t8_stderr.txt"
if [ $? -eq 1 ] && grep -q "duplicate target name" "$WORKDIR/t8_stderr.txt"; then pass_test "T8: duplicate name error"; else fail_test "T8: duplicate name error" "missing"; fi

# T9: Missing source
TEST_DIR9="$WORKDIR/t9"
mkdir -p "$TEST_DIR9"
cat > "$TEST_DIR9/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"missing","sources":["nosuch.c"],"compiler":"gcc","flags":[],"output":"out"}]}
JEOF
$BV build "$TEST_DIR9/manifest.json" >/dev/null 2>"$WORKDIR/t9_stderr.txt"
if [ $? -eq 1 ] && grep -q "source file not found" "$WORKDIR/t9_stderr.txt"; then pass_test "T9: missing source error"; else fail_test "T9: missing source error" "missing"; fi

# T10: Verify (R4: now uses cached_hash/fresh_hash)
TEST_DIR10="$WORKDIR/t10"
mkdir -p "$TEST_DIR10"
cat > "$TEST_DIR10/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("deterministic\n"); return 0; }
CEOF
cat > "$TEST_DIR10/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
OUTPUT10=$($BV verify "$TEST_DIR10/manifest.json" 2>/dev/null)
REPRO=$(json_field_raw "$OUTPUT10" '["reproducible"]')
if [ "$REPRO" = "true" ]; then pass_test "T10: verify reproducible"; else fail_test "T10: verify reproducible" "got $REPRO"; fi
# R4: Check new field names
T10_CACHED_HASH=$(json_field_raw "$OUTPUT10" '["targets"][0]["cached_hash"]')
T10_FRESH_HASH=$(json_field_raw "$OUTPUT10" '["targets"][0]["fresh_hash"]')
if [ ${#T10_CACHED_HASH} -eq 64 ] && [ ${#T10_FRESH_HASH} -eq 64 ]; then pass_test "T10: verify uses cached_hash/fresh_hash fields"; else fail_test "T10: verify uses cached_hash/fresh_hash fields" "cached_hash=$T10_CACHED_HASH fresh_hash=$T10_FRESH_HASH"; fi

# T11: Inspect
OUTPUT11=$($BV inspect "$TEST_DIR5/manifest.json" 2>/dev/null)
if [ $? -eq 0 ]; then pass_test "T11: inspect exits 0"; else fail_test "T11: inspect exits 0" "non-zero"; fi
A_TDEPS=$(echo "$OUTPUT11" | python3 -c "
import sys, json
data = json.load(sys.stdin)
for t in data['targets']:
    if t['name'] == 'a':
        print(json.dumps(sorted(t['transitive_deps'])))
        break
" 2>/dev/null)
if echo "$A_TDEPS" | python3 -c "import sys,json; d=json.load(sys.stdin); exit(0 if set(d)=={'b','c','d'} else 1)" 2>/dev/null; then
    pass_test "T11: a's transitive_deps correct"
else
    fail_test "T11: a's transitive_deps correct" "got: $A_TDEPS"
fi

# T12-T13: Audit
TEST_DIR12="$WORKDIR/t12"
mkdir -p "$TEST_DIR12"
cat > "$TEST_DIR12/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("audit me\n"); return 0; }
CEOF
cat > "$TEST_DIR12/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
BUILD12=$($BV build "$TEST_DIR12/manifest.json" 2>/dev/null)
FP12=$(json_field_raw "$BUILD12" '["targets"][0]["fingerprint"]')
OH12=$(json_field_raw "$BUILD12" '["targets"][0]["output_hash"]')
cat > "$TEST_DIR12/baseline.json" << BEOF
{"targets":{"prog":{"fingerprint":"$FP12","output_hash":"$OH12"}}}
BEOF
AUDIT12=$($BV audit "$TEST_DIR12/manifest.json" --baseline "$TEST_DIR12/baseline.json" 2>/dev/null)
MATCHES12=$(json_field_raw "$AUDIT12" '["matches"]')
if [ "$MATCHES12" = "true" ]; then pass_test "T12: audit matches"; else fail_test "T12: audit matches" "got $MATCHES12"; fi

cat > "$TEST_DIR12/bad_baseline.json" << 'BEOF'
{"targets":{"prog":{"fingerprint":"0000000000000000000000000000000000000000000000000000000000000000","output_hash":"1111111111111111111111111111111111111111111111111111111111111111"}}}
BEOF
AUDIT13=$($BV audit "$TEST_DIR12/manifest.json" --baseline "$TEST_DIR12/bad_baseline.json" 2>/dev/null)
MATCHES13=$(json_field_raw "$AUDIT13" '["matches"]')
if [ "$MATCHES13" = "false" ]; then pass_test "T13: audit mismatch"; else fail_test "T13: audit mismatch" "got $MATCHES13"; fi

# T14: GC
TEST_DIR14="$WORKDIR/t14"
mkdir -p "$TEST_DIR14"
cat > "$TEST_DIR14/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR14/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"}]}
JEOF
$BV build "$TEST_DIR14/manifest.json" >/dev/null 2>/dev/null
STORE14="$TEST_DIR14/store"
mkdir -p "$STORE14/objects/ff/ff00000000000000000000000000000000000000000000000000000000000000"
echo "stale" > "$STORE14/objects/ff/ff00000000000000000000000000000000000000000000000000000000000000/artifact"
echo '{"name":"old","fingerprint":"ff00000000000000000000000000000000000000000000000000000000000000","output_hash":"0000","compiler":"gcc","flags":[],"sources":[],"build_timestamp":"2024-01-01T00:00:00Z"}' > "$STORE14/objects/ff/ff00000000000000000000000000000000000000000000000000000000000000/metadata.json"
GC14=$($BV gc --manifest "$TEST_DIR14/manifest.json" "$STORE14" 2>/dev/null)
REMOVED14=$(json_field_raw "$GC14" '["removed"]')
if [ "$REMOVED14" = "1" ]; then pass_test "T14: gc removed stale entry"; else fail_test "T14: gc removed stale entry" "removed=$REMOVED14"; fi

# T15: Env capture
TEST_DIR15="$WORKDIR/t15"
mkdir -p "$TEST_DIR15"
cat > "$TEST_DIR15/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR15/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","env_capture":["BUILD_PROFILE"]}]}
JEOF
export BUILD_PROFILE="debug"
OUT15A=$($BV build "$TEST_DIR15/manifest.json" 2>/dev/null)
FP15A=$(json_field_raw "$OUT15A" '["targets"][0]["fingerprint"]')
rm -rf "$TEST_DIR15/store"
export BUILD_PROFILE="release"
OUT15B=$($BV build "$TEST_DIR15/manifest.json" 2>/dev/null)
FP15B=$(json_field_raw "$OUT15B" '["targets"][0]["fingerprint"]')
unset BUILD_PROFILE
if [ "$FP15A" != "$FP15B" ]; then pass_test "T15: env_capture changes fingerprint"; else fail_test "T15: env_capture changes fingerprint" "same"; fi

# T16: Store layout
TEST_DIR16="$WORKDIR/t16"
mkdir -p "$TEST_DIR16"
cat > "$TEST_DIR16/prog.c" << 'CEOF'
int main() { return 42; }
CEOF
cat > "$TEST_DIR16/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
OUT16=$($BV build "$TEST_DIR16/manifest.json" 2>/dev/null)
FP16=$(json_field_raw "$OUT16" '["targets"][0]["fingerprint"]')
PREFIX16="${FP16:0:2}"
if [ -f "$TEST_DIR16/store/objects/$PREFIX16/$FP16/artifact" ] && [ -f "$TEST_DIR16/store/objects/$PREFIX16/$FP16/metadata.json" ]; then
    pass_test "T16: store layout correct"
else
    fail_test "T16: store layout correct" "files missing"
fi

# T17-T18: Invalid/missing manifest
TEST_DIR17="$WORKDIR/t17"
mkdir -p "$TEST_DIR17"
echo "not json {{{" > "$TEST_DIR17/manifest.json"
$BV build "$TEST_DIR17/manifest.json" >/dev/null 2>"$WORKDIR/t17_stderr.txt"
if [ $? -eq 1 ] && grep -q "invalid manifest" "$WORKDIR/t17_stderr.txt"; then pass_test "T17: invalid JSON error"; else fail_test "T17: invalid JSON error" "missing"; fi
$BV build "/nonexistent/manifest.json" >/dev/null 2>"$WORKDIR/t18_stderr.txt"
if [ $? -eq 1 ] && grep -q "manifest not found" "$WORKDIR/t18_stderr.txt"; then pass_test "T18: missing manifest error"; else fail_test "T18: missing manifest error" "missing"; fi

# T19: Multi-target verify (R4: uses cached_hash/fresh_hash)
OUTPUT19=$($BV verify "$TEST_DIR4/manifest.json" 2>/dev/null)
REPRO19=$(json_field_raw "$OUTPUT19" '["reproducible"]')
if [ "$REPRO19" = "true" ]; then pass_test "T19: multi-target verify reproducible"; else fail_test "T19: multi-target verify reproducible" "got $REPRO19"; fi
# Verify R4 field names present in multi-target output
T19_VALID=$(echo "$OUTPUT19" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
for t in d['targets']:
    if 'cached_hash' not in t or 'fresh_hash' not in t:
        ok = False
    if 'first_hash' in t or 'second_hash' in t:
        ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T19_VALID" = "true" ]; then pass_test "T19: multi-target verify uses new field names"; else fail_test "T19: multi-target verify uses new field names" "old fields found"; fi

# T20: Compile failure
TEST_DIR20="$WORKDIR/t20"
mkdir -p "$TEST_DIR20"
cat > "$TEST_DIR20/bad.c" << 'CEOF'
#include <stdio.h>
int main() { this is not valid C code }
CEOF
cat > "$TEST_DIR20/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"bad","sources":["bad.c"],"compiler":"gcc","flags":["-O0"],"output":"bad"}]}
JEOF
$BV build "$TEST_DIR20/manifest.json" >/dev/null 2>"$WORKDIR/t20_stderr.txt"
if [ $? -eq 1 ] && grep -q "\[failed\] bad:" "$WORKDIR/t20_stderr.txt"; then pass_test "T20: compile failure"; else fail_test "T20: compile failure" "missing"; fi

# T21: Dep output hash affects dependent fingerprint
TEST_DIR21="$WORKDIR/t21"
mkdir -p "$TEST_DIR21"
cat > "$TEST_DIR21/dep.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR21/app.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR21/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"dep","sources":["dep.c"],"compiler":"gcc","flags":["-O0"],"output":"dep_out"},{"name":"app","sources":["app.c"],"compiler":"gcc","flags":["-O0"],"output":"app_out","deps":["dep"]}]}
JEOF
OUT21A=$($BV build "$TEST_DIR21/manifest.json" 2>/dev/null)
APP_FP_A=$(echo "$OUT21A" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='app']" 2>/dev/null)
cat > "$TEST_DIR21/dep.c" << 'CEOF'
int main() { return 99; }
CEOF
rm -rf "$TEST_DIR21/store"
OUT21B=$($BV build "$TEST_DIR21/manifest.json" 2>/dev/null)
APP_FP_B=$(echo "$OUT21B" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='app']" 2>/dev/null)
if [ "$APP_FP_A" != "$APP_FP_B" ]; then pass_test "T21: dep change affects app fingerprint"; else fail_test "T21: dep change affects app fingerprint" "same"; fi

# T22: Audit missing baseline target (R4: now uses extra_in_current)
TEST_DIR22="$WORKDIR/t22"
mkdir -p "$TEST_DIR22"
cat > "$TEST_DIR22/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR22/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"}]}
JEOF
cat > "$TEST_DIR22/baseline.json" << 'BEOF'
{"targets":{}}
BEOF
AUDIT22=$($BV audit "$TEST_DIR22/manifest.json" --baseline "$TEST_DIR22/baseline.json" 2>/dev/null)
MATCHES22=$(json_field_raw "$AUDIT22" '["matches"]')
if [ "$MATCHES22" = "false" ]; then pass_test "T22: audit missing baseline target"; else fail_test "T22: audit missing baseline target" "got $MATCHES22"; fi

# T23: Store root absolute path
SR16=$(json_field_raw "$OUT16" '["store_root"]')
if [[ "$SR16" = /* ]]; then pass_test "T23: store_root is absolute"; else fail_test "T23: store_root is absolute" "got $SR16"; fi

# T24: Multi-source target
TEST_DIR24="$WORKDIR/t24"
mkdir -p "$TEST_DIR24"
cat > "$TEST_DIR24/util.c" << 'CEOF'
int add(int a, int b) { return a + b; }
CEOF
cat > "$TEST_DIR24/main.c" << 'CEOF'
#include <stdio.h>
extern int add(int, int);
int main() { printf("%d\n", add(3, 4)); return 0; }
CEOF
cat > "$TEST_DIR24/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"multi","sources":["main.c","util.c"],"compiler":"gcc","flags":["-O0"],"output":"multi"}]}
JEOF
OUT24=$($BV build "$TEST_DIR24/manifest.json" 2>/dev/null)
if [ $? -eq 0 ]; then pass_test "T24: multi-source build"; else fail_test "T24: multi-source build" "non-zero"; fi

# T25: Metadata completeness
META16=$(cat "$TEST_DIR16/store/objects/$PREFIX16/$FP16/metadata.json" 2>/dev/null)
META_COMPILER=$(json_field_raw "$META16" '["compiler"]')
if [ "$META_COMPILER" = "gcc" ]; then pass_test "T25: metadata.compiler"; else fail_test "T25: metadata.compiler" "got $META_COMPILER"; fi

# ============================================================
# === ROUND 2 TESTS: Lock, Check, Lock-Diff ===
# ============================================================

# T26: Lock command basic structure and provenance fields
TEST_DIR26="$WORKDIR/t26"
mkdir -p "$TEST_DIR26"
cat > "$TEST_DIR26/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("locktest\n"); return 0; }
CEOF
cat > "$TEST_DIR26/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0","-Wall"],"output":"prog","env_capture":["MY_BUILD_VAR"]}]}
JEOF

export MY_BUILD_VAR="test_value_123"
LOCK26=$($BV lock "$TEST_DIR26/manifest.json" 2>"$WORKDIR/t26_stderr.txt")
EC26=$?
unset MY_BUILD_VAR
if [ $EC26 -eq 0 ]; then pass_test "T26: lock exits 0"; else fail_test "T26: lock exits 0" "exit code $EC26"; fi

LOCK_VER=$(json_field_raw "$LOCK26" '["version"]')
if [ "$LOCK_VER" = "1" ]; then pass_test "T26: lockfile version=1"; else fail_test "T26: lockfile version=1" "got $LOCK_VER"; fi

LOCK_CREATED=$(json_field_raw "$LOCK26" '["created"]')
if echo "$LOCK_CREATED" | grep -q "T"; then pass_test "T26: lockfile has created timestamp"; else fail_test "T26: lockfile has created timestamp" "got $LOCK_CREATED"; fi

LOCK26_VALID=$(echo "$LOCK26" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets']['prog']
ok = True
if 'fingerprint' not in t or len(t['fingerprint']) != 64: ok = False
if 'output_hash' not in t or len(t['output_hash']) != 64: ok = False
if 'source_hashes' not in t or 'prog.c' not in t['source_hashes']: ok = False
if 'dep_fingerprints' not in t or not isinstance(t['dep_fingerprints'], dict): ok = False
if 'env_values' not in t or t['env_values'].get('MY_BUILD_VAR') != 'test_value_123': ok = False
if 'compiler' not in t or t['compiler'] != 'gcc': ok = False
if 'flags' not in t or t['flags'] != ['-O0', '-Wall']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$LOCK26_VALID" = "true" ]; then
    pass_test "T26: lockfile has all provenance fields"
else
    fail_test "T26: lockfile has all provenance fields" "missing or wrong fields"
fi

LOCK_SRC_HASH=$(echo "$LOCK26" | python3 -c "import sys,json; print(json.load(sys.stdin)['targets']['prog']['source_hashes']['prog.c'])" 2>/dev/null)
ACTUAL_SRC_HASH=$(sha256sum "$TEST_DIR26/prog.c" | cut -d' ' -f1)
if [ "$LOCK_SRC_HASH" = "$ACTUAL_SRC_HASH" ]; then pass_test "T26: source hash matches sha256sum"; else fail_test "T26: source hash matches sha256sum" "mismatch"; fi

if grep -q "\[building\]\|\[cache hit\]\|\[stored\]" "$WORKDIR/t26_stderr.txt"; then
    pass_test "T26: lock shows stderr progress"
else
    fail_test "T26: lock shows stderr progress" "missing"
fi

# T27: Lock with dependencies
LOCK27=$($BV lock "$TEST_DIR4/manifest.json" 2>/dev/null)
EC27=$?
if [ $EC27 -eq 0 ]; then pass_test "T27: lock with deps exits 0"; else fail_test "T27: lock with deps exits 0" "exit code $EC27"; fi

LOCK27_DEP_VALID=$(echo "$LOCK27" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets']
ok = True
if 'base' not in t['app']['dep_fingerprints']: ok = False
if len(t['base']['dep_fingerprints']) != 0: ok = False
if t['app']['dep_fingerprints']['base'] != t['base']['fingerprint']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$LOCK27_DEP_VALID" = "true" ]; then
    pass_test "T27: dep_fingerprints correctly populated"
else
    fail_test "T27: dep_fingerprints correctly populated" "wrong structure"
fi

# T28: Check command - all match (round-trip)
echo "$LOCK27" > "$WORKDIR/t28_lockfile.json"
CHECK28=$($BV check "$TEST_DIR4/manifest.json" --lockfile "$WORKDIR/t28_lockfile.json" 2>/dev/null)
EC28=$?
if [ $EC28 -eq 0 ]; then pass_test "T28: check exits 0"; else fail_test "T28: check exits 0" "exit code $EC28"; fi

CHECK28_VALID=$(echo "$CHECK28" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['all_match'] != True: ok = False
for t in d['targets']:
    if t['fingerprint_match'] != True: ok = False
    if t['output_match'] != True: ok = False
    if t['change_reasons'] != []: ok = False
    if t['impacted_by'] != []: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$CHECK28_VALID" = "true" ]; then
    pass_test "T28: check all_match with correct lockfile"
else
    fail_test "T28: check all_match with correct lockfile" "mismatch"
fi

# T29: Check command - detects source change with change_reasons
TEST_DIR29="$WORKDIR/t29"
mkdir -p "$TEST_DIR29"
cat > "$TEST_DIR29/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("original\n"); return 0; }
CEOF
cat > "$TEST_DIR29/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
LOCK29=$($BV lock "$TEST_DIR29/manifest.json" 2>/dev/null)
echo "$LOCK29" > "$TEST_DIR29/lockfile.json"

cat > "$TEST_DIR29/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("modified\n"); return 0; }
CEOF
rm -rf "$TEST_DIR29/store"

CHECK29=$($BV check "$TEST_DIR29/manifest.json" --lockfile "$TEST_DIR29/lockfile.json" 2>/dev/null)
CHECK29_VALID=$(echo "$CHECK29" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['all_match'] != False: ok = False
t = d['targets'][0]
if t['fingerprint_match'] != False: ok = False
if 'source_changed' not in t['change_reasons']: ok = False
for r in t['change_reasons']:
    if r not in ('source_changed',):
        ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$CHECK29_VALID" = "true" ]; then
    pass_test "T29: check detects source_changed reason"
else
    fail_test "T29: check detects source_changed reason" "wrong reasons"
fi

# T30: Check - cascading dep change with impacted_by
TEST_DIR30="$WORKDIR/t30"
mkdir -p "$TEST_DIR30"
for name in d b c a; do
cat > "$TEST_DIR30/${name}.c" << CEOF
#include <stdio.h>
int main() { printf("$name\n"); return 0; }
CEOF
done
cat > "$TEST_DIR30/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out","deps":["b","c"]},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["d"]},{"name":"c","sources":["c.c"],"compiler":"gcc","flags":["-O0"],"output":"c_out","deps":["d"]},{"name":"d","sources":["d.c"],"compiler":"gcc","flags":["-O0"],"output":"d_out"}]}
JEOF
LOCK30=$($BV lock "$TEST_DIR30/manifest.json" 2>/dev/null)
echo "$LOCK30" > "$TEST_DIR30/lockfile.json"

cat > "$TEST_DIR30/d.c" << 'CEOF'
#include <stdio.h>
int main() { printf("d_modified\n"); return 0; }
CEOF
rm -rf "$TEST_DIR30/store"

CHECK30=$($BV check "$TEST_DIR30/manifest.json" --lockfile "$TEST_DIR30/lockfile.json" 2>/dev/null)
CHECK30_VALID=$(echo "$CHECK30" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['all_match'] != False: ok = False
tmap = {t['name']: t for t in d['targets']}
if 'source_changed' not in tmap['d']['change_reasons']: ok = False
if tmap['d']['impacted_by'] != []: ok = False
if 'dep_changed' not in tmap['b']['change_reasons']: ok = False
if 'd' not in tmap['b']['impacted_by']: ok = False
if 'dep_changed' not in tmap['c']['change_reasons']: ok = False
if 'd' not in tmap['c']['impacted_by']: ok = False
if tmap['a']['fingerprint_match'] != True: ok = False
if tmap['a']['change_reasons'] != []: ok = False
if tmap['a']['impacted_by'] != []: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$CHECK30_VALID" = "true" ]; then
    pass_test "T30: cascading dep change with impacted_by"
else
    fail_test "T30: cascading dep change with impacted_by" "wrong cascade"
fi

# T31: Check - env_changed reason
TEST_DIR31="$WORKDIR/t31"
mkdir -p "$TEST_DIR31"
cat > "$TEST_DIR31/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR31/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","env_capture":["TEST_ENV_VAR"]}]}
JEOF
export TEST_ENV_VAR="value_a"
LOCK31=$($BV lock "$TEST_DIR31/manifest.json" 2>/dev/null)
echo "$LOCK31" > "$TEST_DIR31/lockfile.json"
rm -rf "$TEST_DIR31/store"

export TEST_ENV_VAR="value_b"
CHECK31=$($BV check "$TEST_DIR31/manifest.json" --lockfile "$TEST_DIR31/lockfile.json" 2>/dev/null)
unset TEST_ENV_VAR
CHECK31_VALID=$(echo "$CHECK31" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets'][0]
ok = d['all_match'] == False and 'env_changed' in t['change_reasons']
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$CHECK31_VALID" = "true" ]; then
    pass_test "T31: check detects env_changed"
else
    fail_test "T31: check detects env_changed" "wrong"
fi

# T32: Check - new_target
TEST_DIR32="$WORKDIR/t32"
mkdir -p "$TEST_DIR32"
cat > "$TEST_DIR32/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR32/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"alpha","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"alpha_out"}]}
JEOF
cat > "$TEST_DIR32/lockfile.json" << 'LEOF'
{"version":1,"created":"2024-01-01T00:00:00Z","targets":{}}
LEOF
CHECK32=$($BV check "$TEST_DIR32/manifest.json" --lockfile "$TEST_DIR32/lockfile.json" 2>/dev/null)
CHECK32_VALID=$(echo "$CHECK32" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets'][0]
ok = (d['all_match'] == False and
      t['fingerprint_match'] == False and
      t['output_match'] == False and
      t['change_reasons'] == ['new_target'])
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$CHECK32_VALID" = "true" ]; then
    pass_test "T32: check new_target reason for missing lockfile entry"
else
    fail_test "T32: check new_target reason" "wrong"
fi

# T33: Check - invalid lockfile
echo "not json {{{" > "$WORKDIR/t33_bad.json"
$BV check "$TEST_DIR32/manifest.json" --lockfile "$WORKDIR/t33_bad.json" >/dev/null 2>"$WORKDIR/t33_stderr.txt"
if [ $? -eq 1 ] && grep -q "invalid lockfile" "$WORKDIR/t33_stderr.txt"; then
    pass_test "T33: invalid lockfile error"
else
    fail_test "T33: invalid lockfile error" "missing"
fi

# T34: Missing lockfile
$BV check "$TEST_DIR32/manifest.json" --lockfile "/nonexistent/lf.json" >/dev/null 2>"$WORKDIR/t34_stderr.txt"
if [ $? -eq 1 ] && grep -q "lockfile not found" "$WORKDIR/t34_stderr.txt"; then
    pass_test "T34: missing lockfile error"
else
    fail_test "T34: missing lockfile error" "missing"
fi

# T35: lock-diff basic
TEST_DIR35="$WORKDIR/t35"
mkdir -p "$TEST_DIR35"
cat > "$TEST_DIR35/x.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR35/y.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR35/z.c" << 'CEOF'
int main() { return 2; }
CEOF

cat > "$TEST_DIR35/manifest_a.json" << 'JEOF'
{"store_root":"./store_a","targets":[{"name":"x","sources":["x.c"],"compiler":"gcc","flags":["-O0"],"output":"x_out"},{"name":"y","sources":["y.c"],"compiler":"gcc","flags":["-O0"],"output":"y_out"}]}
JEOF
LF_A=$($BV lock "$TEST_DIR35/manifest_a.json" 2>/dev/null)
echo "$LF_A" > "$TEST_DIR35/lockfile_a.json"

cat > "$TEST_DIR35/x.c" << 'CEOF'
int main() { return 99; }
CEOF
cat > "$TEST_DIR35/manifest_b.json" << 'JEOF'
{"store_root":"./store_b","targets":[{"name":"x","sources":["x.c"],"compiler":"gcc","flags":["-O0"],"output":"x_out"},{"name":"z","sources":["z.c"],"compiler":"gcc","flags":["-O0"],"output":"z_out"}]}
JEOF
LF_B=$($BV lock "$TEST_DIR35/manifest_b.json" 2>/dev/null)
echo "$LF_B" > "$TEST_DIR35/lockfile_b.json"

DIFF35=$($BV lock-diff "$TEST_DIR35/lockfile_a.json" "$TEST_DIR35/lockfile_b.json" 2>/dev/null)
EC35=$?
if [ $EC35 -eq 0 ]; then pass_test "T35: lock-diff exits 0"; else fail_test "T35: lock-diff exits 0" "exit $EC35"; fi

DIFF35_VALID=$(echo "$DIFF35" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if sorted(d['added']) != ['z']: ok = False
if sorted(d['removed']) != ['y']: ok = False
if d['unchanged'] != []: ok = False
if len(d['changed']) != 1: ok = False
c = d['changed'][0]
if c['name'] != 'x': ok = False
if 'source_changed' not in c['reasons']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$DIFF35_VALID" = "true" ]; then
    pass_test "T35: lock-diff added/removed/changed/unchanged correct"
else
    fail_test "T35: lock-diff correct" "wrong"
fi

# T36: lock-diff cascading
TEST_DIR36="$WORKDIR/t36"
mkdir -p "$TEST_DIR36"
for name in lib app; do
cat > "$TEST_DIR36/${name}.c" << CEOF
#include <stdio.h>
int main() { printf("$name\n"); return 0; }
CEOF
done
cat > "$TEST_DIR36/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"lib","sources":["lib.c"],"compiler":"gcc","flags":["-O0"],"output":"lib_out"},{"name":"app","sources":["app.c"],"compiler":"gcc","flags":["-O0"],"output":"app_out","deps":["lib"]}]}
JEOF

LF36_A=$($BV lock "$TEST_DIR36/manifest.json" 2>/dev/null)
echo "$LF36_A" > "$TEST_DIR36/lf_a.json"

cat > "$TEST_DIR36/lib.c" << 'CEOF'
#include <stdio.h>
int main() { printf("lib_v2\n"); return 0; }
CEOF
rm -rf "$TEST_DIR36/store"
LF36_B=$($BV lock "$TEST_DIR36/manifest.json" 2>/dev/null)
echo "$LF36_B" > "$TEST_DIR36/lf_b.json"

DIFF36=$($BV lock-diff "$TEST_DIR36/lf_a.json" "$TEST_DIR36/lf_b.json" 2>/dev/null)
DIFF36_VALID=$(echo "$DIFF36" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['added'] != [] or d['removed'] != []: ok = False
if d['unchanged'] != []: ok = False
cmap = {c['name']: c for c in d['changed']}
if 'lib' not in cmap or 'app' not in cmap: ok = False
if 'source_changed' not in cmap['lib']['reasons']: ok = False
if cmap['lib']['impacted_by'] != []: ok = False
if 'dep_changed' not in cmap['app']['reasons']: ok = False
if 'lib' not in cmap['app']['impacted_by']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$DIFF36_VALID" = "true" ]; then
    pass_test "T36: lock-diff cascading dep impact"
else
    fail_test "T36: lock-diff cascading dep impact" "wrong cascade"
fi

# T37: lock-diff flags_changed and compiler_changed
cat > "$WORKDIR/t37_lf_a.json" << 'LEOF'
{"version":1,"created":"2024-01-01T00:00:00Z","targets":{"prog":{"fingerprint":"aaaa000000000000000000000000000000000000000000000000000000000000","output_hash":"bbbb000000000000000000000000000000000000000000000000000000000000","source_hashes":{"prog.c":"cccc000000000000000000000000000000000000000000000000000000000000"},"dep_fingerprints":{},"env_values":{},"compiler":"gcc","flags":["-O0"]}}}
LEOF
cat > "$WORKDIR/t37_lf_b.json" << 'LEOF'
{"version":1,"created":"2024-01-02T00:00:00Z","targets":{"prog":{"fingerprint":"dddd000000000000000000000000000000000000000000000000000000000000","output_hash":"eeee000000000000000000000000000000000000000000000000000000000000","source_hashes":{"prog.c":"cccc000000000000000000000000000000000000000000000000000000000000"},"dep_fingerprints":{},"env_values":{},"compiler":"g++","flags":["-O2","-Wall"]}}}
LEOF

DIFF37=$($BV lock-diff "$WORKDIR/t37_lf_a.json" "$WORKDIR/t37_lf_b.json" 2>/dev/null)
DIFF37_VALID=$(echo "$DIFF37" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if len(d['changed']) != 1: ok = False
c = d['changed'][0]
if 'compiler_changed' not in c['reasons']: ok = False
if 'flags_changed' not in c['reasons']: ok = False
if 'source_changed' in c['reasons']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$DIFF37_VALID" = "true" ]; then
    pass_test "T37: lock-diff detects compiler_changed and flags_changed"
else
    fail_test "T37: lock-diff compiler/flags change" "wrong"
fi

# T38: lock-diff - invalid lockfile A
echo "not json" > "$WORKDIR/t38_bad.json"
$BV lock-diff "$WORKDIR/t38_bad.json" "$WORKDIR/t37_lf_b.json" >/dev/null 2>"$WORKDIR/t38_stderr.txt"
if [ $? -eq 1 ] && grep -q "invalid lockfile" "$WORKDIR/t38_stderr.txt"; then
    pass_test "T38: lock-diff invalid lockfile A"
else
    fail_test "T38: lock-diff invalid lockfile A" "missing"
fi

# T39: lock-diff - missing lockfile B
$BV lock-diff "$WORKDIR/t37_lf_a.json" "/nonexistent/lf.json" >/dev/null 2>"$WORKDIR/t39_stderr.txt"
if [ $? -eq 1 ] && grep -q "lockfile not found" "$WORKDIR/t39_stderr.txt"; then
    pass_test "T39: lock-diff missing lockfile B"
else
    fail_test "T39: lock-diff missing lockfile B" "missing"
fi

# T40: Check with diamond deps - multiple change reasons
TEST_DIR40="$WORKDIR/t40"
mkdir -p "$TEST_DIR40"
for name in d b c a; do
cat > "$TEST_DIR40/${name}.c" << CEOF
#include <stdio.h>
int main() { printf("$name\n"); return 0; }
CEOF
done
cat > "$TEST_DIR40/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out","deps":["b","c"]},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["d"]},{"name":"c","sources":["c.c"],"compiler":"gcc","flags":["-O0"],"output":"c_out","deps":["d"]},{"name":"d","sources":["d.c"],"compiler":"gcc","flags":["-O0"],"output":"d_out"}]}
JEOF
LOCK40=$($BV lock "$TEST_DIR40/manifest.json" 2>/dev/null)
echo "$LOCK40" > "$TEST_DIR40/lockfile.json"

cat > "$TEST_DIR40/d.c" << 'CEOF'
#include <stdio.h>
int main() { printf("d_changed\n"); return 0; }
CEOF
cat > "$TEST_DIR40/a.c" << 'CEOF'
#include <stdio.h>
int main() { printf("a_changed\n"); return 0; }
CEOF
rm -rf "$TEST_DIR40/store"

CHECK40=$($BV check "$TEST_DIR40/manifest.json" --lockfile "$TEST_DIR40/lockfile.json" 2>/dev/null)
CHECK40_VALID=$(echo "$CHECK40" | python3 -c "
import sys, json
d = json.load(sys.stdin)
tmap = {t['name']: t for t in d['targets']}
ok = True
if 'source_changed' not in tmap['a']['change_reasons']: ok = False
if 'dep_changed' not in tmap['a']['change_reasons']: ok = False
for dep in ['b', 'c', 'd']:
    if dep not in tmap['a']['impacted_by']: ok = False
if tmap['a']['change_reasons'] != sorted(tmap['a']['change_reasons']): ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$CHECK40_VALID" = "true" ]; then
    pass_test "T40: check multiple change_reasons (source+dep) and sorted"
else
    fail_test "T40: check multiple change_reasons" "wrong"
fi

# T41: Check - change_reasons sorted alphabetically
CHECK41_SORTED=$(echo "$CHECK40" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
for t in d['targets']:
    if t['change_reasons'] != sorted(t['change_reasons']): ok = False
    if t['impacted_by'] != sorted(t['impacted_by']): ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$CHECK41_SORTED" = "true" ]; then
    pass_test "T41: all change_reasons and impacted_by are sorted"
else
    fail_test "T41: sorted arrays" "unsorted"
fi

# T42: Check targets appear in topological order
CHECK42_TOPO=$(echo "$CHECK40" | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [t['name'] for t in d['targets']]
idx = {n:i for i,n in enumerate(names)}
ok = True
if idx.get('d',99) >= idx.get('b',0): ok = False
if idx.get('d',99) >= idx.get('c',0): ok = False
if idx.get('b',99) >= idx.get('a',0): ok = False
if idx.get('c',99) >= idx.get('a',0): ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$CHECK42_TOPO" = "true" ]; then
    pass_test "T42: check targets in topological order"
else
    fail_test "T42: check targets in topological order" "wrong order"
fi

# T43: Check detects compiler_changed
TEST_DIR43="$WORKDIR/t43"
mkdir -p "$TEST_DIR43"
cat > "$TEST_DIR43/hello.c" << 'CEOF'
#include <stdio.h>
int main() { printf("hello\n"); return 0; }
CEOF
cat > "$TEST_DIR43/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"hello","sources":["hello.c"],"compiler":"gcc","flags":["-O0"],"output":"hello_out"}]}
JEOF
LOCK43=$($BV lock "$TEST_DIR43/manifest.json" 2>/dev/null)
echo "$LOCK43" > "$TEST_DIR43/lockfile.json"

cat > "$TEST_DIR43/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"hello","sources":["hello.c"],"compiler":"g++","flags":["-O0"],"output":"hello_out"}]}
JEOF
rm -rf "$TEST_DIR43/store"
CHECK43=$($BV check "$TEST_DIR43/manifest.json" --lockfile "$TEST_DIR43/lockfile.json" 2>/dev/null)
CHECK43_VALID=$(echo "$CHECK43" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['all_match'] != False: ok = False
t = d['targets'][0]
if t['name'] != 'hello': ok = False
if t['fingerprint_match'] != False: ok = False
if 'compiler_changed' not in t['change_reasons']: ok = False
if 'source_changed' in t['change_reasons']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$CHECK43_VALID" = "true" ]; then
    pass_test "T43: check detects compiler_changed"
else
    fail_test "T43: check detects compiler_changed" "wrong"
fi

# T44: Check detects flags_changed
TEST_DIR44="$WORKDIR/t44"
mkdir -p "$TEST_DIR44"
cat > "$TEST_DIR44/hello.c" << 'CEOF'
#include <stdio.h>
int main() { printf("hello\n"); return 0; }
CEOF
cat > "$TEST_DIR44/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"hello","sources":["hello.c"],"compiler":"gcc","flags":["-O2"],"output":"hello_out"}]}
JEOF
LOCK44=$($BV lock "$TEST_DIR44/manifest.json" 2>/dev/null)
echo "$LOCK44" > "$TEST_DIR44/lockfile.json"

cat > "$TEST_DIR44/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"hello","sources":["hello.c"],"compiler":"gcc","flags":["-O0","-Wall"],"output":"hello_out"}]}
JEOF
rm -rf "$TEST_DIR44/store"
CHECK44=$($BV check "$TEST_DIR44/manifest.json" --lockfile "$TEST_DIR44/lockfile.json" 2>/dev/null)
CHECK44_VALID=$(echo "$CHECK44" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['all_match'] != False: ok = False
t = d['targets'][0]
if t['name'] != 'hello': ok = False
if t['fingerprint_match'] != False: ok = False
if 'flags_changed' not in t['change_reasons']: ok = False
if 'compiler_changed' in t['change_reasons']: ok = False
if 'source_changed' in t['change_reasons']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$CHECK44_VALID" = "true" ]; then
    pass_test "T44: check detects flags_changed"
else
    fail_test "T44: check detects flags_changed" "wrong"
fi

# T45: Lock command fails on compile error
TEST_DIR45="$WORKDIR/t45"
mkdir -p "$TEST_DIR45"
cat > "$TEST_DIR45/bad.c" << 'CEOF'
this is not valid C code !!!
CEOF
cat > "$TEST_DIR45/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"bad","sources":["bad.c"],"compiler":"gcc","flags":[],"output":"bad_out"}]}
JEOF
$BV lock "$TEST_DIR45/manifest.json" >/dev/null 2>"$WORKDIR/t45_stderr.txt"
EC45=$?
if [ $EC45 -eq 1 ] && grep -q "\[failed\]" "$WORKDIR/t45_stderr.txt"; then
    pass_test "T45: lock exits 1 on compile failure"
else
    fail_test "T45: lock exits 1 on compile failure" "exit=$EC45"
fi

# ============================================================
# === ROUND 3 TESTS: Flag ordering correction + Profiles ===
# ============================================================

# T46: Flag ordering correction
TEST_DIR46="$WORKDIR/t46"
mkdir -p "$TEST_DIR46"
cat > "$TEST_DIR46/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("order test\n"); return 0; }
CEOF

cat > "$TEST_DIR46/manifest.json" << 'JEOF'
{"store_root":"./store_a","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-Wall","-O2"],"output":"prog"}]}
JEOF
OUT46A=$($BV build "$TEST_DIR46/manifest.json" 2>/dev/null)
FP46A=$(json_field_raw "$OUT46A" '["targets"][0]["fingerprint"]')

cat > "$TEST_DIR46/manifest.json" << 'JEOF'
{"store_root":"./store_b","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O2","-Wall"],"output":"prog"}]}
JEOF
OUT46B=$($BV build "$TEST_DIR46/manifest.json" 2>/dev/null)
FP46B=$(json_field_raw "$OUT46B" '["targets"][0]["fingerprint"]')

if [ "$FP46A" != "$FP46B" ]; then
    pass_test "T46: flag ordering produces different fingerprints"
else
    fail_test "T46: flag ordering produces different fingerprints" "same fingerprint: $FP46A"
fi

# T47: Basic profile
TEST_DIR47="$WORKDIR/t47"
mkdir -p "$TEST_DIR47"
cat > "$TEST_DIR47/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("profile test\n"); return 0; }
CEOF
cat > "$TEST_DIR47/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"release":{"flags_append":["-O2","-DNDEBUG"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF

OUT47A=$($BV build "$TEST_DIR47/manifest.json" 2>/dev/null)
EC47A=$?
FP47A=$(json_field_raw "$OUT47A" '["targets"][0]["fingerprint"]')

rm -rf "$TEST_DIR47/store"
OUT47B=$($BV build "$TEST_DIR47/manifest.json" --profile release 2>/dev/null)
EC47B=$?
FP47B=$(json_field_raw "$OUT47B" '["targets"][0]["fingerprint"]')

if [ $EC47A -eq 0 ] && [ $EC47B -eq 0 ] && [ "$FP47A" != "$FP47B" ]; then
    pass_test "T47: profile build produces different fingerprint"
else
    fail_test "T47: profile build produces different fingerprint" "ec=$EC47A/$EC47B fp_a=$FP47A fp_b=$FP47B"
fi

# T48: Profile flags_remove + flags_append
TEST_DIR48="$WORKDIR/t48"
mkdir -p "$TEST_DIR48"
cat > "$TEST_DIR48/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("flags test\n"); return 0; }
CEOF
cat > "$TEST_DIR48/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"opt":{"flags_remove":["-g"],"flags_append":["-O2","-DNDEBUG"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-g","-O0"],"output":"prog"}]}
JEOF

OUT48=$($BV build "$TEST_DIR48/manifest.json" --profile opt 2>/dev/null)
EC48=$?
if [ $EC48 -eq 0 ]; then pass_test "T48: profile flags_remove+flags_append build succeeds"; else fail_test "T48: profile flags_remove+flags_append build succeeds" "exit $EC48"; fi

rm -rf "$TEST_DIR48/store"
LOCK48=$($BV lock "$TEST_DIR48/manifest.json" --profile opt 2>/dev/null)
LOCK48_FLAGS=$(echo "$LOCK48" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(json.dumps(d['targets']['prog']['flags']))
" 2>/dev/null)
if [ "$LOCK48_FLAGS" = '["-O0", "-O2", "-DNDEBUG"]' ]; then
    pass_test "T48: profile effective flags correct"
else
    fail_test "T48: profile effective flags correct" "got $LOCK48_FLAGS"
fi

# T49: Profile compiler override
TEST_DIR49="$WORKDIR/t49"
mkdir -p "$TEST_DIR49"
cat > "$TEST_DIR49/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("compiler override\n"); return 0; }
CEOF
cat > "$TEST_DIR49/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"cpp":{"compiler":"g++"}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF

OUT49A=$($BV build "$TEST_DIR49/manifest.json" 2>/dev/null)
FP49A=$(json_field_raw "$OUT49A" '["targets"][0]["fingerprint"]')

rm -rf "$TEST_DIR49/store"
OUT49B=$($BV build "$TEST_DIR49/manifest.json" --profile cpp 2>/dev/null)
EC49=$?
FP49B=$(json_field_raw "$OUT49B" '["targets"][0]["fingerprint"]')

if [ $EC49 -eq 0 ] && [ "$FP49A" != "$FP49B" ]; then
    pass_test "T49: profile compiler override changes fingerprint"
else
    fail_test "T49: profile compiler override changes fingerprint" "ec=$EC49 fp_a=$FP49A fp_b=$FP49B"
fi

rm -rf "$TEST_DIR49/store"
LOCK49=$($BV lock "$TEST_DIR49/manifest.json" --profile cpp 2>/dev/null)
LOCK49_COMPILER=$(echo "$LOCK49" | python3 -c "import sys,json; print(json.load(sys.stdin)['targets']['prog']['compiler'])" 2>/dev/null)
if [ "$LOCK49_COMPILER" = "g++" ]; then
    pass_test "T49: lockfile shows overridden compiler"
else
    fail_test "T49: lockfile shows overridden compiler" "got $LOCK49_COMPILER"
fi

# T50: Profile env_capture_append
TEST_DIR50="$WORKDIR/t50"
mkdir -p "$TEST_DIR50"
cat > "$TEST_DIR50/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR50/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"envprof":{"env_capture_append":["EXTRA_VAR"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","env_capture":["BASE_VAR"]}]}
JEOF

export BASE_VAR="base_val"
export EXTRA_VAR="extra_val"

OUT50A=$($BV build "$TEST_DIR50/manifest.json" 2>/dev/null)
FP50A=$(json_field_raw "$OUT50A" '["targets"][0]["fingerprint"]')

rm -rf "$TEST_DIR50/store"
OUT50B=$($BV build "$TEST_DIR50/manifest.json" --profile envprof 2>/dev/null)
FP50B=$(json_field_raw "$OUT50B" '["targets"][0]["fingerprint"]')

unset BASE_VAR
unset EXTRA_VAR

if [ "$FP50A" != "$FP50B" ]; then
    pass_test "T50: profile env_capture_append changes fingerprint"
else
    fail_test "T50: profile env_capture_append changes fingerprint" "same fingerprint"
fi

# T51: Unknown profile error
TEST_DIR51="$WORKDIR/t51"
mkdir -p "$TEST_DIR51"
cat > "$TEST_DIR51/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR51/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF

$BV build "$TEST_DIR51/manifest.json" --profile nonexistent >/dev/null 2>"$WORKDIR/t51_stderr.txt"
EC51=$?
if [ $EC51 -eq 1 ] && grep -q "unknown profile" "$WORKDIR/t51_stderr.txt"; then
    pass_test "T51: unknown profile exits 1 with error"
else
    fail_test "T51: unknown profile exits 1 with error" "ec=$EC51"
fi

# T52: Profile in lockfile
TEST_DIR52="$WORKDIR/t52"
mkdir -p "$TEST_DIR52"
cat > "$TEST_DIR52/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR52/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"rel":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF

LOCK52=$($BV lock "$TEST_DIR52/manifest.json" --profile rel 2>/dev/null)
LOCK52_PROF=$(echo "$LOCK52" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('profile',''))" 2>/dev/null)
if [ "$LOCK52_PROF" = "rel" ]; then
    pass_test "T52: lockfile has profile field when using --profile"
else
    fail_test "T52: lockfile has profile field when using --profile" "got '$LOCK52_PROF'"
fi

# T53: Lock without profile - no profile field
TEST_DIR53="$WORKDIR/t53"
mkdir -p "$TEST_DIR53"
cat > "$TEST_DIR53/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR53/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"rel":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF

LOCK53=$($BV lock "$TEST_DIR53/manifest.json" 2>/dev/null)
LOCK53_HAS_PROF=$(echo "$LOCK53" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print('true' if 'profile' in d else 'false')
" 2>/dev/null)
if [ "$LOCK53_HAS_PROF" = "false" ]; then
    pass_test "T53: lockfile has no profile field without --profile"
else
    fail_test "T53: lockfile has no profile field without --profile" "profile field present"
fi

# T54: Check with profile
TEST_DIR54="$WORKDIR/t54"
mkdir -p "$TEST_DIR54"
cat > "$TEST_DIR54/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("check profile\n"); return 0; }
CEOF
cat > "$TEST_DIR54/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"rel":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF

LOCK54=$($BV lock "$TEST_DIR54/manifest.json" --profile rel 2>/dev/null)
echo "$LOCK54" > "$TEST_DIR54/lockfile.json"

CHECK54=$($BV check "$TEST_DIR54/manifest.json" --profile rel --lockfile "$TEST_DIR54/lockfile.json" 2>/dev/null)
CHECK54_VALID=$(echo "$CHECK54" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = d['all_match'] == True
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$CHECK54_VALID" = "true" ]; then
    pass_test "T54: check with same profile matches lockfile"
else
    fail_test "T54: check with same profile matches lockfile" "all_match not true"
fi

# T55: Check profile mismatch
TEST_DIR55="$WORKDIR/t55"
mkdir -p "$TEST_DIR55"
cat > "$TEST_DIR55/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("mismatch\n"); return 0; }
CEOF
cat > "$TEST_DIR55/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"rel":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF

LOCK55=$($BV lock "$TEST_DIR55/manifest.json" 2>/dev/null)
echo "$LOCK55" > "$TEST_DIR55/lockfile.json"

rm -rf "$TEST_DIR55/store"
CHECK55=$($BV check "$TEST_DIR55/manifest.json" --profile rel --lockfile "$TEST_DIR55/lockfile.json" 2>/dev/null)
CHECK55_VALID=$(echo "$CHECK55" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['all_match'] != False: ok = False
t = d['targets'][0]
if t['fingerprint_match'] != False: ok = False
if 'flags_changed' not in t['change_reasons']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$CHECK55_VALID" = "true" ]; then
    pass_test "T55: check with different profile detects flags_changed"
else
    fail_test "T55: check with different profile detects flags_changed" "wrong"
fi

# T56: Profile validation - invalid field type
TEST_DIR56="$WORKDIR/t56"
mkdir -p "$TEST_DIR56"
cat > "$TEST_DIR56/prog.c" << 'CEOF'
int main() { return 0; }
CEOF

cat > "$TEST_DIR56/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"bad":{"flags_append":"not_an_array"}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF

$BV build "$TEST_DIR56/manifest.json" >/dev/null 2>"$WORKDIR/t56_stderr.txt"
EC56=$?
if [ $EC56 -eq 1 ] && grep -q "flags_append must be an array" "$WORKDIR/t56_stderr.txt"; then
    pass_test "T56: profile validation rejects invalid flags_append type"
else
    fail_test "T56: profile validation rejects invalid flags_append type" "ec=$EC56"
fi

# T57: Profile with deps - diamond dep structure
TEST_DIR57="$WORKDIR/t57"
mkdir -p "$TEST_DIR57"
for name in d b c a; do
cat > "$TEST_DIR57/${name}.c" << CEOF
#include <stdio.h>
int main() { printf("$name\n"); return 0; }
CEOF
done
cat > "$TEST_DIR57/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"opt":{"flags_append":["-O2"]}},"targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out","deps":["b","c"]},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["d"]},{"name":"c","sources":["c.c"],"compiler":"gcc","flags":["-O0"],"output":"c_out","deps":["d"]},{"name":"d","sources":["d.c"],"compiler":"gcc","flags":["-O0"],"output":"d_out"}]}
JEOF

OUT57A=$($BV build "$TEST_DIR57/manifest.json" 2>/dev/null)
EC57A=$?

rm -rf "$TEST_DIR57/store"
OUT57B=$($BV build "$TEST_DIR57/manifest.json" --profile opt 2>/dev/null)
EC57B=$?

if [ $EC57A -eq 0 ] && [ $EC57B -eq 0 ]; then
    pass_test "T57: profile with diamond deps build succeeds"
else
    fail_test "T57: profile with diamond deps build succeeds" "ec=$EC57A/$EC57B"
fi

T57_ALL_DIFF=$(python3 << PYEOF
import json
a = json.loads("""$OUT57A""")
b = json.loads("""$OUT57B""")
fps_a = {t['name']: t['fingerprint'] for t in a['targets']}
fps_b = {t['name']: t['fingerprint'] for t in b['targets']}
ok = all(fps_a[n] != fps_b[n] for n in fps_a)
print('true' if ok else 'false')
PYEOF
)
if [ "$T57_ALL_DIFF" = "true" ]; then
    pass_test "T57: all targets have different fingerprints with profile"
else
    fail_test "T57: all targets have different fingerprints with profile" "some same"
fi

# T58: Verify with profile
TEST_DIR58="$WORKDIR/t58"
mkdir -p "$TEST_DIR58"
cat > "$TEST_DIR58/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("verify profile\n"); return 0; }
CEOF
cat > "$TEST_DIR58/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"rel":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF

OUT58=$($BV verify "$TEST_DIR58/manifest.json" --profile rel 2>/dev/null)
REPRO58=$(json_field_raw "$OUT58" '["reproducible"]')
if [ "$REPRO58" = "true" ]; then
    pass_test "T58: verify with profile is reproducible"
else
    fail_test "T58: verify with profile is reproducible" "got $REPRO58"
fi

# ============================================================
# === ROUND 4 TESTS: Verify format change + Audit chain hash + Partial baseline ===
# ============================================================

# T59: Verify new format - check cached_hash/fresh_hash fields, no first_hash/second_hash
TEST_DIR59="$WORKDIR/t59"
mkdir -p "$TEST_DIR59"
cat > "$TEST_DIR59/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("format check\n"); return 0; }
CEOF
cat > "$TEST_DIR59/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF

OUTPUT59=$($BV verify "$TEST_DIR59/manifest.json" 2>/dev/null)
T59_VALID=$(echo "$OUTPUT59" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
t = d['targets'][0]
# Must have cached_hash and fresh_hash
if 'cached_hash' not in t: ok = False
if 'fresh_hash' not in t: ok = False
if len(t.get('cached_hash','')) != 64: ok = False
if len(t.get('fresh_hash','')) != 64: ok = False
# Must NOT have first_hash or second_hash
if 'first_hash' in t: ok = False
if 'second_hash' in t: ok = False
# Must have reproducible fields
if 'reproducible' not in t: ok = False
if 'reproducible' not in d: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T59_VALID" = "true" ]; then
    pass_test "T59: verify uses cached_hash/fresh_hash, no first_hash/second_hash"
else
    fail_test "T59: verify uses cached_hash/fresh_hash, no first_hash/second_hash" "wrong format"
fi

# T60: Verify includes cached_size and fresh_size per target
T60_VALID=$(echo "$OUTPUT59" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
t = d['targets'][0]
if 'cached_size' not in t: ok = False
if 'fresh_size' not in t: ok = False
if not isinstance(t.get('cached_size'), int) or t['cached_size'] <= 0: ok = False
if not isinstance(t.get('fresh_size'), int) or t['fresh_size'] <= 0: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T60_VALID" = "true" ]; then
    pass_test "T60: verify includes cached_size and fresh_size (positive integers)"
else
    fail_test "T60: verify includes cached_size and fresh_size (positive integers)" "wrong"
fi

# T61: Verify includes chain_hash in output
T61_VALID=$(echo "$OUTPUT59" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if 'chain_hash' not in d: ok = False
if len(d.get('chain_hash','')) != 64: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T61_VALID" = "true" ]; then
    pass_test "T61: verify includes chain_hash (64 hex chars)"
else
    fail_test "T61: verify includes chain_hash (64 hex chars)" "wrong"
fi

# T62: Verify stderr shows "[verify] rebuilding from clean state"
TEST_DIR62="$WORKDIR/t62"
mkdir -p "$TEST_DIR62"
cat > "$TEST_DIR62/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("stderr check\n"); return 0; }
CEOF
cat > "$TEST_DIR62/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF

$BV verify "$TEST_DIR62/manifest.json" >/dev/null 2>"$WORKDIR/t62_stderr.txt"
if grep -q "\[verify\] rebuilding from clean state" "$WORKDIR/t62_stderr.txt"; then
    pass_test "T62: verify stderr shows rebuilding message"
else
    fail_test "T62: verify stderr shows rebuilding message" "missing"
fi

# T63: Verify with profile - both passes should work with new fields
TEST_DIR63="$WORKDIR/t63"
mkdir -p "$TEST_DIR63"
cat > "$TEST_DIR63/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("profile verify\n"); return 0; }
CEOF
cat > "$TEST_DIR63/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"rel":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF

OUTPUT63=$($BV verify "$TEST_DIR63/manifest.json" --profile rel 2>/dev/null)
EC63=$?
T63_VALID=$(echo "$OUTPUT63" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['reproducible'] != True: ok = False
t = d['targets'][0]
if 'cached_hash' not in t or 'fresh_hash' not in t: ok = False
if t['cached_hash'] != t['fresh_hash']: ok = False
if 'cached_size' not in t or 'fresh_size' not in t: ok = False
if 'chain_hash' not in d or len(d['chain_hash']) != 64: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ $EC63 -eq 0 ] && [ "$T63_VALID" = "true" ]; then
    pass_test "T63: verify with profile works correctly with all R4 fields"
else
    fail_test "T63: verify with profile works correctly with all R4 fields" "ec=$EC63 valid=$T63_VALID"
fi

# T64: Audit chain_hash - verify chain_hash is 64 hex chars
TEST_DIR64="$WORKDIR/t64"
mkdir -p "$TEST_DIR64"
cat > "$TEST_DIR64/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("chain hash test\n"); return 0; }
CEOF
cat > "$TEST_DIR64/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
BUILD64=$($BV build "$TEST_DIR64/manifest.json" 2>/dev/null)
FP64=$(json_field_raw "$BUILD64" '["targets"][0]["fingerprint"]')
OH64=$(json_field_raw "$BUILD64" '["targets"][0]["output_hash"]')
cat > "$TEST_DIR64/baseline.json" << BEOF
{"targets":{"prog":{"fingerprint":"$FP64","output_hash":"$OH64"}}}
BEOF
AUDIT64=$($BV audit "$TEST_DIR64/manifest.json" --baseline "$TEST_DIR64/baseline.json" 2>/dev/null)
CHAIN64=$(json_field_raw "$AUDIT64" '["chain_hash"]')
if [ ${#CHAIN64} -eq 64 ]; then
    pass_test "T64: audit chain_hash is 64 hex chars"
else
    fail_test "T64: audit chain_hash is 64 hex chars" "got ${#CHAIN64} chars: $CHAIN64"
fi

# T65: Audit chain_hash with baseline that has chain_hash - verify chain_match=true
cat > "$TEST_DIR64/baseline_with_chain.json" << BEOF
{"chain_hash":"$CHAIN64","targets":{"prog":{"fingerprint":"$FP64","output_hash":"$OH64"}}}
BEOF
AUDIT65=$($BV audit "$TEST_DIR64/manifest.json" --baseline "$TEST_DIR64/baseline_with_chain.json" 2>/dev/null)
T65_VALID=$(echo "$AUDIT65" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if 'chain_match' not in d: ok = False
if d['chain_match'] != True: ok = False
if d['matches'] != True: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T65_VALID" = "true" ]; then
    pass_test "T65: audit with baseline chain_hash shows chain_match=true"
else
    fail_test "T65: audit with baseline chain_hash shows chain_match=true" "wrong"
fi

# T66: Audit chain_hash without baseline chain_hash - verify no chain_match field
AUDIT66=$($BV audit "$TEST_DIR64/manifest.json" --baseline "$TEST_DIR64/baseline.json" 2>/dev/null)
T66_VALID=$(echo "$AUDIT66" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
# chain_hash should always be present
if 'chain_hash' not in d or len(d['chain_hash']) != 64: ok = False
# chain_match should NOT be present (baseline has no chain_hash)
if 'chain_match' in d: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T66_VALID" = "true" ]; then
    pass_test "T66: audit without baseline chain_hash omits chain_match"
else
    fail_test "T66: audit without baseline chain_hash omits chain_match" "wrong"
fi

# T67: Audit chain_match=false causes matches=false even when targets match
cat > "$TEST_DIR64/baseline_bad_chain.json" << BEOF
{"chain_hash":"0000000000000000000000000000000000000000000000000000000000000000","targets":{"prog":{"fingerprint":"$FP64","output_hash":"$OH64"}}}
BEOF
AUDIT67=$($BV audit "$TEST_DIR64/manifest.json" --baseline "$TEST_DIR64/baseline_bad_chain.json" 2>/dev/null)
T67_VALID=$(echo "$AUDIT67" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
# Individual targets match
if d['targets'][0]['fingerprint_match'] != True: ok = False
if d['targets'][0]['output_match'] != True: ok = False
# But chain_match is false
if d.get('chain_match') != False: ok = False
# So matches should be false
if d['matches'] != False: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T67_VALID" = "true" ]; then
    pass_test "T67: chain_match=false causes matches=false even when targets match"
else
    fail_test "T67: chain_match=false causes matches=false even when targets match" "wrong"
fi

# T68: Chain hash deterministic - same manifest produces same chain hash
TEST_DIR68="$WORKDIR/t68"
mkdir -p "$TEST_DIR68"
cat > "$TEST_DIR68/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("deterministic chain\n"); return 0; }
CEOF
cat > "$TEST_DIR68/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
BUILD68=$($BV build "$TEST_DIR68/manifest.json" 2>/dev/null)
FP68=$(json_field_raw "$BUILD68" '["targets"][0]["fingerprint"]')
OH68=$(json_field_raw "$BUILD68" '["targets"][0]["output_hash"]')
cat > "$TEST_DIR68/baseline.json" << BEOF
{"targets":{"prog":{"fingerprint":"$FP68","output_hash":"$OH68"}}}
BEOF

AUDIT68A=$($BV audit "$TEST_DIR68/manifest.json" --baseline "$TEST_DIR68/baseline.json" 2>/dev/null)
CHAIN68A=$(json_field_raw "$AUDIT68A" '["chain_hash"]')

AUDIT68B=$($BV audit "$TEST_DIR68/manifest.json" --baseline "$TEST_DIR68/baseline.json" 2>/dev/null)
CHAIN68B=$(json_field_raw "$AUDIT68B" '["chain_hash"]')

if [ "$CHAIN68A" = "$CHAIN68B" ] && [ ${#CHAIN68A} -eq 64 ]; then
    pass_test "T68: chain hash is deterministic"
else
    fail_test "T68: chain hash is deterministic" "a=$CHAIN68A b=$CHAIN68B"
fi

# T69: Chain hash changes when targets change
cat > "$TEST_DIR68/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("chain v2\n"); return 0; }
CEOF
rm -rf "$TEST_DIR68/store"
BUILD69=$($BV build "$TEST_DIR68/manifest.json" 2>/dev/null)
FP69=$(json_field_raw "$BUILD69" '["targets"][0]["fingerprint"]')
OH69=$(json_field_raw "$BUILD69" '["targets"][0]["output_hash"]')
cat > "$TEST_DIR68/baseline2.json" << BEOF
{"targets":{"prog":{"fingerprint":"$FP69","output_hash":"$OH69"}}}
BEOF
AUDIT69=$($BV audit "$TEST_DIR68/manifest.json" --baseline "$TEST_DIR68/baseline2.json" 2>/dev/null)
CHAIN69=$(json_field_raw "$AUDIT69" '["chain_hash"]')

if [ "$CHAIN68A" != "$CHAIN69" ]; then
    pass_test "T69: chain hash changes when targets change"
else
    fail_test "T69: chain hash changes when targets change" "same chain hash"
fi

# T70: Verify chain_hash matches audit chain_hash (cross-command consistency)
TEST_DIR70="$WORKDIR/t70"
mkdir -p "$TEST_DIR70"
cat > "$TEST_DIR70/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("cross verify\n"); return 0; }
CEOF
cat > "$TEST_DIR70/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF

# Run verify to get chain_hash
OUTPUT70V=$($BV verify "$TEST_DIR70/manifest.json" 2>/dev/null)
VERIFY_CHAIN70=$(json_field_raw "$OUTPUT70V" '["chain_hash"]')

# Run build then audit to get chain_hash
BUILD70=$($BV build "$TEST_DIR70/manifest.json" 2>/dev/null)
FP70=$(json_field_raw "$BUILD70" '["targets"][0]["fingerprint"]')
OH70=$(json_field_raw "$BUILD70" '["targets"][0]["output_hash"]')
cat > "$TEST_DIR70/baseline.json" << BEOF
{"targets":{"prog":{"fingerprint":"$FP70","output_hash":"$OH70"}}}
BEOF
AUDIT70=$($BV audit "$TEST_DIR70/manifest.json" --baseline "$TEST_DIR70/baseline.json" 2>/dev/null)
AUDIT_CHAIN70=$(json_field_raw "$AUDIT70" '["chain_hash"]')

if [ "$VERIFY_CHAIN70" = "$AUDIT_CHAIN70" ] && [ ${#VERIFY_CHAIN70} -eq 64 ]; then
    pass_test "T70: verify chain_hash matches audit chain_hash (cross-command)"
else
    fail_test "T70: verify chain_hash matches audit chain_hash (cross-command)" "verify=$VERIFY_CHAIN70 audit=$AUDIT_CHAIN70"
fi

# T71: Audit extra_in_baseline - baseline has targets not in manifest
TEST_DIR71="$WORKDIR/t71"
mkdir -p "$TEST_DIR71"
cat > "$TEST_DIR71/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("partial test\n"); return 0; }
CEOF
cat > "$TEST_DIR71/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
BUILD71=$($BV build "$TEST_DIR71/manifest.json" 2>/dev/null)
FP71=$(json_field_raw "$BUILD71" '["targets"][0]["fingerprint"]')
OH71=$(json_field_raw "$BUILD71" '["targets"][0]["output_hash"]')

# Baseline has "prog" (matches) plus "old_target" and "another_old" (extra in baseline)
cat > "$TEST_DIR71/baseline.json" << BEOF
{"targets":{"prog":{"fingerprint":"$FP71","output_hash":"$OH71"},"old_target":{"fingerprint":"aaaa000000000000000000000000000000000000000000000000000000000000","output_hash":"bbbb000000000000000000000000000000000000000000000000000000000000"},"another_old":{"fingerprint":"cccc000000000000000000000000000000000000000000000000000000000000","output_hash":"dddd000000000000000000000000000000000000000000000000000000000000"}}}
BEOF
AUDIT71=$($BV audit "$TEST_DIR71/manifest.json" --baseline "$TEST_DIR71/baseline.json" 2>/dev/null)
T71_VALID=$(echo "$AUDIT71" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
# extra_in_baseline should contain objects for old_target and another_old, sorted by name
eib = d.get('extra_in_baseline',[])
if len(eib) != 2: ok = False
elif eib[0]['name'] != 'another_old' or eib[1]['name'] != 'old_target': ok = False
elif eib[0]['fingerprint'] != 'cccc000000000000000000000000000000000000000000000000000000000000': ok = False
elif eib[0]['output_hash'] != 'dddd000000000000000000000000000000000000000000000000000000000000': ok = False
elif eib[1]['fingerprint'] != 'aaaa000000000000000000000000000000000000000000000000000000000000': ok = False
elif eib[1]['output_hash'] != 'bbbb000000000000000000000000000000000000000000000000000000000000': ok = False
# extra_in_current should be empty
if d.get('extra_in_current',[]) != []: ok = False
# matches should be false because of extra targets
if d['matches'] != False: ok = False
# targets array should only contain common targets (prog)
if len(d['targets']) != 1: ok = False
if d['targets'][0]['name'] != 'prog': ok = False
# prog itself should match
if d['targets'][0]['fingerprint_match'] != True: ok = False
if d['targets'][0]['output_match'] != True: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T71_VALID" = "true" ]; then
    pass_test "T71: audit extra_in_baseline with correct partial baseline handling"
else
    fail_test "T71: audit extra_in_baseline with correct partial baseline handling" "wrong"
fi

# T72: Audit extra_in_current - manifest has targets not in baseline
TEST_DIR72="$WORKDIR/t72"
mkdir -p "$TEST_DIR72"
cat > "$TEST_DIR72/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR72/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR72/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"alpha","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"alpha_out"},{"name":"beta","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"beta_out"}]}
JEOF
BUILD72=$($BV build "$TEST_DIR72/manifest.json" 2>/dev/null)

# Baseline only has alpha (beta is extra in current)
FP72_ALPHA=$(echo "$BUILD72" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='alpha']" 2>/dev/null)
OH72_ALPHA=$(echo "$BUILD72" | python3 -c "import sys,json; [print(t['output_hash']) for t in json.load(sys.stdin)['targets'] if t['name']=='alpha']" 2>/dev/null)
cat > "$TEST_DIR72/baseline.json" << BEOF
{"targets":{"alpha":{"fingerprint":"$FP72_ALPHA","output_hash":"$OH72_ALPHA"}}}
BEOF
AUDIT72=$($BV audit "$TEST_DIR72/manifest.json" --baseline "$TEST_DIR72/baseline.json" 2>/dev/null)
T72_VALID=$(echo "$AUDIT72" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
# extra_in_current should contain object for beta with fingerprint and output_hash from current build
eic = d.get('extra_in_current',[])
if len(eic) != 1: ok = False
elif eic[0]['name'] != 'beta': ok = False
elif len(eic[0].get('fingerprint','')) != 64: ok = False
elif len(eic[0].get('output_hash','')) != 64: ok = False
# extra_in_baseline should be empty
if d.get('extra_in_baseline',[]) != []: ok = False
# matches should be false (extra targets)
if d['matches'] != False: ok = False
# targets array should only contain common targets (alpha)
if len(d['targets']) != 1: ok = False
if d['targets'][0]['name'] != 'alpha': ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T72_VALID" = "true" ]; then
    pass_test "T72: audit extra_in_current with correct partial baseline handling"
else
    fail_test "T72: audit extra_in_current with correct partial baseline handling" "wrong"
fi

# T73: Audit matches=false when extra targets exist even if common targets match
# Reuse T71's setup - prog matches perfectly but extra_in_baseline is non-empty
T73_MATCHES=$(json_field_raw "$AUDIT71" '["matches"]')
if [ "$T73_MATCHES" = "false" ]; then
    pass_test "T73: matches=false when extra targets exist even if common targets match"
else
    fail_test "T73: matches=false when extra targets exist even if common targets match" "got $T73_MATCHES"
fi

# T74: Audit with both extra_in_baseline and extra_in_current
TEST_DIR74="$WORKDIR/t74"
mkdir -p "$TEST_DIR74"
cat > "$TEST_DIR74/x.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR74/y.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR74/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"x","sources":["x.c"],"compiler":"gcc","flags":["-O0"],"output":"x_out"},{"name":"y","sources":["y.c"],"compiler":"gcc","flags":["-O0"],"output":"y_out"}]}
JEOF
BUILD74=$($BV build "$TEST_DIR74/manifest.json" 2>/dev/null)
FP74_X=$(echo "$BUILD74" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='x']" 2>/dev/null)
OH74_X=$(echo "$BUILD74" | python3 -c "import sys,json; [print(t['output_hash']) for t in json.load(sys.stdin)['targets'] if t['name']=='x']" 2>/dev/null)

# Baseline has x (common) and z (extra in baseline), missing y (extra in current)
cat > "$TEST_DIR74/baseline.json" << BEOF
{"targets":{"x":{"fingerprint":"$FP74_X","output_hash":"$OH74_X"},"z":{"fingerprint":"aaaa000000000000000000000000000000000000000000000000000000000000","output_hash":"bbbb000000000000000000000000000000000000000000000000000000000000"}}}
BEOF
AUDIT74=$($BV audit "$TEST_DIR74/manifest.json" --baseline "$TEST_DIR74/baseline.json" 2>/dev/null)
T74_VALID=$(echo "$AUDIT74" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
eib = d.get('extra_in_baseline',[])
if len(eib) != 1 or eib[0]['name'] != 'z': ok = False
elif eib[0]['fingerprint'] != 'aaaa000000000000000000000000000000000000000000000000000000000000': ok = False
elif eib[0]['output_hash'] != 'bbbb000000000000000000000000000000000000000000000000000000000000': ok = False
eic = d.get('extra_in_current',[])
if len(eic) != 1 or eic[0]['name'] != 'y': ok = False
elif len(eic[0].get('fingerprint','')) != 64: ok = False
elif len(eic[0].get('output_hash','')) != 64: ok = False
if d['matches'] != False: ok = False
# targets array should only contain x (the common target)
if len(d['targets']) != 1: ok = False
if d['targets'][0]['name'] != 'x': ok = False
if d['targets'][0]['fingerprint_match'] != True: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T74_VALID" = "true" ]; then
    pass_test "T74: audit with both extra_in_baseline and extra_in_current"
else
    fail_test "T74: audit with both extra_in_baseline and extra_in_current" "wrong"
fi

# T75: Audit with profile and chain_hash
TEST_DIR75="$WORKDIR/t75"
mkdir -p "$TEST_DIR75"
cat > "$TEST_DIR75/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("profile audit\n"); return 0; }
CEOF
cat > "$TEST_DIR75/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"rel":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF

BUILD75=$($BV build "$TEST_DIR75/manifest.json" --profile rel 2>/dev/null)
FP75=$(json_field_raw "$BUILD75" '["targets"][0]["fingerprint"]')
OH75=$(json_field_raw "$BUILD75" '["targets"][0]["output_hash"]')
cat > "$TEST_DIR75/baseline.json" << BEOF
{"targets":{"prog":{"fingerprint":"$FP75","output_hash":"$OH75"}}}
BEOF
AUDIT75=$($BV audit "$TEST_DIR75/manifest.json" --profile rel --baseline "$TEST_DIR75/baseline.json" 2>/dev/null)
T75_VALID=$(echo "$AUDIT75" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['matches'] != True: ok = False
if 'chain_hash' not in d or len(d['chain_hash']) != 64: ok = False
if d.get('extra_in_baseline',[]) != []: ok = False
if d.get('extra_in_current',[]) != []: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T75_VALID" = "true" ]; then
    pass_test "T75: audit with profile and chain_hash works correctly"
else
    fail_test "T75: audit with profile and chain_hash works correctly" "wrong"
fi

# T76: Verify reproducible with deps works correctly (end-to-end with all R4 fields)
TEST_DIR76="$WORKDIR/t76"
mkdir -p "$TEST_DIR76"
cat > "$TEST_DIR76/lib.c" << 'CEOF'
#include <stdio.h>
int main() { printf("lib\n"); return 0; }
CEOF
cat > "$TEST_DIR76/app.c" << 'CEOF'
#include <stdio.h>
int main() { printf("app\n"); return 0; }
CEOF
cat > "$TEST_DIR76/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"lib","sources":["lib.c"],"compiler":"gcc","flags":["-O0"],"output":"lib_out"},{"name":"app","sources":["app.c"],"compiler":"gcc","flags":["-O0"],"output":"app_out","deps":["lib"]}]}
JEOF

OUTPUT76=$($BV verify "$TEST_DIR76/manifest.json" 2>"$WORKDIR/t76_stderr.txt")
EC76=$?
T76_VALID=$(echo "$OUTPUT76" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['reproducible'] != True: ok = False
if len(d['targets']) != 2: ok = False
for t in d['targets']:
    if 'cached_hash' not in t or 'fresh_hash' not in t: ok = False
    if t['reproducible'] != True: ok = False
    if t['cached_hash'] != t['fresh_hash']: ok = False
    if 'cached_size' not in t or 'fresh_size' not in t: ok = False
    if t['cached_size'] <= 0 or t['fresh_size'] <= 0: ok = False
# Check topological order: lib before app
names = [t['name'] for t in d['targets']]
if names.index('lib') >= names.index('app'): ok = False
# Check chain_hash
if 'chain_hash' not in d or len(d['chain_hash']) != 64: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ $EC76 -eq 0 ] && [ "$T76_VALID" = "true" ]; then
    pass_test "T76: verify reproducible with deps works correctly with all R4 fields"
else
    fail_test "T76: verify reproducible with deps works correctly with all R4 fields" "ec=$EC76 valid=$T76_VALID"
fi

# Also check that stderr shows the rebuilding message
if grep -q "\[verify\] rebuilding from clean state" "$WORKDIR/t76_stderr.txt"; then
    pass_test "T76: verify with deps shows rebuilding message"
else
    fail_test "T76: verify with deps shows rebuilding message" "missing"
fi

# T77: Audit extra_in_baseline and extra_in_current are empty arrays when all match
T77_EMPTY=$(echo "$AUDIT64" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d.get('extra_in_baseline') != []: ok = False
if d.get('extra_in_current') != []: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T77_EMPTY" = "true" ]; then
    pass_test "T77: audit extra_in_baseline and extra_in_current are empty arrays when all targets match"
else
    fail_test "T77: audit extra_in_baseline and extra_in_current are empty arrays when all targets match" "wrong"
fi

# T78: Audit chain_hash computation is correct (sha256 of concatenated fingerprints)
# For a single-target case: chain_hash = sha256(fingerprint_string)
T78_EXPECTED=$(echo -n "$FP64" | sha256sum | cut -d' ' -f1)
if [ "$CHAIN64" = "$T78_EXPECTED" ]; then
    pass_test "T78: audit chain_hash correctly computed as sha256 of fingerprint concatenation"
else
    fail_test "T78: audit chain_hash correctly computed as sha256 of fingerprint concatenation" "expected=$T78_EXPECTED got=$CHAIN64"
fi

# T79: Verify fingerprint_stable=true in normal case (no env changes between passes)
TEST_DIR79="$WORKDIR/t79"
mkdir -p "$TEST_DIR79"
cat > "$TEST_DIR79/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("fp stable\n"); return 0; }
CEOF
cat > "$TEST_DIR79/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
OUTPUT79=$($BV verify "$TEST_DIR79/manifest.json" 2>/dev/null)
T79_VALID=$(echo "$OUTPUT79" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if 'fingerprint_stable' not in d: ok = False
if d.get('fingerprint_stable') != True: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T79_VALID" = "true" ]; then
    pass_test "T79: verify fingerprint_stable=true in normal case"
else
    fail_test "T79: verify fingerprint_stable=true in normal case" "wrong: $OUTPUT79"
fi

# T80: Verify fingerprint_stable=true with deps
OUTPUT80=$($BV verify "$TEST_DIR76/manifest.json" 2>/dev/null)
T80_VALID=$(echo "$OUTPUT80" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d.get('fingerprint_stable') != True: ok = False
if d.get('reproducible') != True: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T80_VALID" = "true" ]; then
    pass_test "T80: verify fingerprint_stable=true with deps"
else
    fail_test "T80: verify fingerprint_stable=true with deps" "wrong"
fi

# T81: Verify fingerprint_stable field is present and boolean in all verify outputs
# Since env vars don't change between passes within the same process,
# fingerprint_stable should always be true in practice. We verify the field
# exists and is a boolean in both single-target and multi-target verify outputs.
T81_FIELD=$(echo "$OUTPUT79" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = 'fingerprint_stable' in d and isinstance(d['fingerprint_stable'], bool)
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T81_FIELD" = "true" ]; then
    pass_test "T81: verify output has fingerprint_stable boolean field"
else
    fail_test "T81: verify output has fingerprint_stable boolean field" "missing or wrong type"
fi

# T82: Audit extra_in_baseline objects have correct fingerprint and output_hash from baseline
# Reuse T71 data - verify the exact field values
T82_VALID=$(echo "$AUDIT71" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
eib = d.get('extra_in_baseline',[])
# Check that each object has name, fingerprint, output_hash fields
for obj in eib:
    if not all(k in obj for k in ('name', 'fingerprint', 'output_hash')):
        ok = False
# Verify specific values from baseline
eib_map = {e['name']: e for e in eib}
if 'old_target' in eib_map:
    if eib_map['old_target']['fingerprint'] != 'aaaa000000000000000000000000000000000000000000000000000000000000': ok = False
    if eib_map['old_target']['output_hash'] != 'bbbb000000000000000000000000000000000000000000000000000000000000': ok = False
else:
    ok = False
if 'another_old' in eib_map:
    if eib_map['another_old']['fingerprint'] != 'cccc000000000000000000000000000000000000000000000000000000000000': ok = False
    if eib_map['another_old']['output_hash'] != 'dddd000000000000000000000000000000000000000000000000000000000000': ok = False
else:
    ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T82_VALID" = "true" ]; then
    pass_test "T82: audit extra_in_baseline objects have correct fingerprint/output_hash from baseline"
else
    fail_test "T82: audit extra_in_baseline objects have correct fingerprint/output_hash from baseline" "wrong"
fi

# T83: Audit extra_in_current objects have fingerprint and output_hash from current build
T83_VALID=$(echo "$AUDIT72" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
eic = d.get('extra_in_current',[])
if len(eic) != 1: ok = False
else:
    obj = eic[0]
    if obj['name'] != 'beta': ok = False
    # fingerprint and output_hash should be 64 hex chars (from current build)
    if len(obj.get('fingerprint','')) != 64: ok = False
    if len(obj.get('output_hash','')) != 64: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T83_VALID" = "true" ]; then
    pass_test "T83: audit extra_in_current objects have fingerprint/output_hash from current build"
else
    fail_test "T83: audit extra_in_current objects have fingerprint/output_hash from current build" "wrong"
fi

# ============================================================
# Summary
# ============================================================
echo ""
echo "=============================="
echo "Test Results: $PASS passed, $FAIL failed, $TOTAL total"
echo "=============================="

mkdir -p /logs/verifier
if [ $FAIL -eq 0 ]; then
    echo "1" > /logs/verifier/reward.txt
    echo "ALL TESTS PASSED"
else
    echo "0" > /logs/verifier/reward.txt
    echo "SOME TESTS FAILED"
fi
