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

# T10: Verify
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

# T19: Multi-target verify
OUTPUT19=$($BV verify "$TEST_DIR4/manifest.json" 2>/dev/null)
REPRO19=$(json_field_raw "$OUTPUT19" '["reproducible"]')
if [ "$REPRO19" = "true" ]; then pass_test "T19: multi-target verify reproducible"; else fail_test "T19: multi-target verify reproducible" "got $REPRO19"; fi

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

# T22: Audit missing baseline target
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

# ============================================================
# T26: Lock command basic structure and provenance fields
# ============================================================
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

# Check version
LOCK_VER=$(json_field_raw "$LOCK26" '["version"]')
if [ "$LOCK_VER" = "1" ]; then pass_test "T26: lockfile version=1"; else fail_test "T26: lockfile version=1" "got $LOCK_VER"; fi

# Check created timestamp
LOCK_CREATED=$(json_field_raw "$LOCK26" '["created"]')
if echo "$LOCK_CREATED" | grep -q "T"; then pass_test "T26: lockfile has created timestamp"; else fail_test "T26: lockfile has created timestamp" "got $LOCK_CREATED"; fi

# Check provenance fields exist
LOCK26_VALID=$(echo "$LOCK26" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets']['prog']
ok = True
# Must have all provenance fields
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

# Check source hash matches actual
LOCK_SRC_HASH=$(echo "$LOCK26" | python3 -c "import sys,json; print(json.load(sys.stdin)['targets']['prog']['source_hashes']['prog.c'])" 2>/dev/null)
ACTUAL_SRC_HASH=$(sha256sum "$TEST_DIR26/prog.c" | cut -d' ' -f1)
if [ "$LOCK_SRC_HASH" = "$ACTUAL_SRC_HASH" ]; then pass_test "T26: source hash matches sha256sum"; else fail_test "T26: source hash matches sha256sum" "mismatch"; fi

# Check stderr has progress
if grep -q "\[building\]\|\[cache hit\]\|\[stored\]" "$WORKDIR/t26_stderr.txt"; then
    pass_test "T26: lock shows stderr progress"
else
    fail_test "T26: lock shows stderr progress" "missing"
fi

# ============================================================
# T27: Lock with dependencies - dep_fingerprints populated
# ============================================================
LOCK27=$($BV lock "$TEST_DIR4/manifest.json" 2>/dev/null)
EC27=$?
if [ $EC27 -eq 0 ]; then pass_test "T27: lock with deps exits 0"; else fail_test "T27: lock with deps exits 0" "exit code $EC27"; fi

LOCK27_DEP_VALID=$(echo "$LOCK27" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets']
ok = True
# app depends on base, so dep_fingerprints should contain base
if 'base' not in t['app']['dep_fingerprints']: ok = False
# base's dep_fingerprints should be empty
if len(t['base']['dep_fingerprints']) != 0: ok = False
# app's dep_fingerprints['base'] should equal base's fingerprint
if t['app']['dep_fingerprints']['base'] != t['base']['fingerprint']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$LOCK27_DEP_VALID" = "true" ]; then
    pass_test "T27: dep_fingerprints correctly populated"
else
    fail_test "T27: dep_fingerprints correctly populated" "wrong structure"
fi

# ============================================================
# T28: Check command - all match (round-trip)
# ============================================================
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

# ============================================================
# T29: Check command - detects source change with change_reasons
# ============================================================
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

# Modify source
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
# Should NOT have dep_changed, env_changed, compiler_changed, flags_changed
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

# ============================================================
# T30: Check - cascading dep change with impacted_by
# ============================================================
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

# Change only d's source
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

# d itself: source_changed, impacted_by=[]
if 'source_changed' not in tmap['d']['change_reasons']: ok = False
if tmap['d']['impacted_by'] != []: ok = False

# b: dep_changed (because d's fingerprint changed), impacted_by includes d
if 'dep_changed' not in tmap['b']['change_reasons']: ok = False
if 'd' not in tmap['b']['impacted_by']: ok = False

# c: same as b
if 'dep_changed' not in tmap['c']['change_reasons']: ok = False
if 'd' not in tmap['c']['impacted_by']: ok = False

# a: fingerprint depends on b and c output hashes which are unchanged
# (only d's source changed, b and c's outputs are identical)
# So a's fingerprint matches, change_reasons=[], impacted_by=[]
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

# ============================================================
# T31: Check - env_changed reason
# ============================================================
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

# ============================================================
# T32: Check - new_target (target not in lockfile)
# ============================================================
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

# ============================================================
# T33: Check - invalid lockfile
# ============================================================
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

# ============================================================
# T35: lock-diff - basic: added, removed, changed, unchanged
# ============================================================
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

# Lockfile A: targets x, y
cat > "$TEST_DIR35/manifest_a.json" << 'JEOF'
{"store_root":"./store_a","targets":[{"name":"x","sources":["x.c"],"compiler":"gcc","flags":["-O0"],"output":"x_out"},{"name":"y","sources":["y.c"],"compiler":"gcc","flags":["-O0"],"output":"y_out"}]}
JEOF
LF_A=$($BV lock "$TEST_DIR35/manifest_a.json" 2>/dev/null)
echo "$LF_A" > "$TEST_DIR35/lockfile_a.json"

# Lockfile B: targets x (source changed), z (new)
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

# ============================================================
# T36: lock-diff - cascading impact through deps
# ============================================================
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

# Change lib source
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
# lib changed: source_changed, impacted_by=[]
if 'source_changed' not in cmap['lib']['reasons']: ok = False
if cmap['lib']['impacted_by'] != []: ok = False
# app changed: dep_changed, impacted_by=['lib']
if 'dep_changed' not in cmap['app']['reasons']: ok = False
if 'lib' not in cmap['app']['impacted_by']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$DIFF36_VALID" = "true" ]; then
    pass_test "T36: lock-diff cascading dep impact"
else
    fail_test "T36: lock-diff cascading dep impact" "wrong cascade"
fi

# ============================================================
# T37: lock-diff - flags_changed and compiler_changed
# ============================================================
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

# ============================================================
# T38: lock-diff - error handling (invalid lockfile A)
# ============================================================
echo "not json" > "$WORKDIR/t38_bad.json"
$BV lock-diff "$WORKDIR/t38_bad.json" "$WORKDIR/t37_lf_b.json" >/dev/null 2>"$WORKDIR/t38_stderr.txt"
if [ $? -eq 1 ] && grep -q "invalid lockfile" "$WORKDIR/t38_stderr.txt"; then
    pass_test "T38: lock-diff invalid lockfile A"
else
    fail_test "T38: lock-diff invalid lockfile A" "missing"
fi

# T39: lock-diff - error handling (missing lockfile B)
$BV lock-diff "$WORKDIR/t37_lf_a.json" "/nonexistent/lf.json" >/dev/null 2>"$WORKDIR/t39_stderr.txt"
if [ $? -eq 1 ] && grep -q "lockfile not found" "$WORKDIR/t39_stderr.txt"; then
    pass_test "T39: lock-diff missing lockfile B"
else
    fail_test "T39: lock-diff missing lockfile B" "missing"
fi

# ============================================================
# T40: Check with diamond deps - multiple change reasons
# ============================================================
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

# Change both d's source AND a's source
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
# a should have both source_changed AND dep_changed
if 'source_changed' not in tmap['a']['change_reasons']: ok = False
if 'dep_changed' not in tmap['a']['change_reasons']: ok = False
# a's impacted_by should include b, c, d (all changed)
for dep in ['b', 'c', 'd']:
    if dep not in tmap['a']['impacted_by']: ok = False
# change_reasons should be sorted
if tmap['a']['change_reasons'] != sorted(tmap['a']['change_reasons']): ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$CHECK40_VALID" = "true" ]; then
    pass_test "T40: check multiple change_reasons (source+dep) and sorted"
else
    fail_test "T40: check multiple change_reasons" "wrong"
fi

# ============================================================
# T41: Check - change_reasons sorted alphabetically
# ============================================================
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

# ============================================================
# T42: Check targets appear in topological order
# ============================================================
CHECK42_TOPO=$(echo "$CHECK40" | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [t['name'] for t in d['targets']]
idx = {n:i for i,n in enumerate(names)}
ok = True
# d before b and c, b and c before a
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

# ============================================================
# T43: Check detects compiler_changed
# ============================================================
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

# Change compiler from gcc to g++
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
# source_changed should NOT be present (source unchanged)
if 'source_changed' in t['change_reasons']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$CHECK43_VALID" = "true" ]; then
    pass_test "T43: check detects compiler_changed"
else
    fail_test "T43: check detects compiler_changed" "wrong"
fi

# ============================================================
# T44: Check detects flags_changed
# ============================================================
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

# Change flags from -O2 to -O0 -Wall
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

# ============================================================
# T45: Lock command fails on compile error
# ============================================================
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

# ============================================================
# T46: Flag ordering correction - different flag orders produce different fingerprints
# ============================================================
TEST_DIR46="$WORKDIR/t46"
mkdir -p "$TEST_DIR46"
cat > "$TEST_DIR46/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("order test\n"); return 0; }
CEOF

# Build with flags ["-Wall", "-O2"]
cat > "$TEST_DIR46/manifest.json" << 'JEOF'
{"store_root":"./store_a","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-Wall","-O2"],"output":"prog"}]}
JEOF
OUT46A=$($BV build "$TEST_DIR46/manifest.json" 2>/dev/null)
FP46A=$(json_field_raw "$OUT46A" '["targets"][0]["fingerprint"]')

# Build with flags ["-O2", "-Wall"] (reversed order)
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

# ============================================================
# T47: Basic profile - build with --profile uses profile settings
# ============================================================
TEST_DIR47="$WORKDIR/t47"
mkdir -p "$TEST_DIR47"
cat > "$TEST_DIR47/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("profile test\n"); return 0; }
CEOF
cat > "$TEST_DIR47/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"release":{"flags_append":["-O2","-DNDEBUG"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF

# Build without profile
OUT47A=$($BV build "$TEST_DIR47/manifest.json" 2>/dev/null)
EC47A=$?
FP47A=$(json_field_raw "$OUT47A" '["targets"][0]["fingerprint"]')

# Build with profile
rm -rf "$TEST_DIR47/store"
OUT47B=$($BV build "$TEST_DIR47/manifest.json" --profile release 2>/dev/null)
EC47B=$?
FP47B=$(json_field_raw "$OUT47B" '["targets"][0]["fingerprint"]')

if [ $EC47A -eq 0 ] && [ $EC47B -eq 0 ] && [ "$FP47A" != "$FP47B" ]; then
    pass_test "T47: profile build produces different fingerprint"
else
    fail_test "T47: profile build produces different fingerprint" "ec=$EC47A/$EC47B fp_a=$FP47A fp_b=$FP47B"
fi

# ============================================================
# T48: Profile flags_remove + flags_append
# ============================================================
TEST_DIR48="$WORKDIR/t48"
mkdir -p "$TEST_DIR48"
cat > "$TEST_DIR48/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("flags test\n"); return 0; }
CEOF
cat > "$TEST_DIR48/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"opt":{"flags_remove":["-g"],"flags_append":["-O2","-DNDEBUG"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-g","-O0"],"output":"prog"}]}
JEOF

# Build with profile -- effective flags should be ["-O0", "-O2", "-DNDEBUG"]
OUT48=$($BV build "$TEST_DIR48/manifest.json" --profile opt 2>/dev/null)
EC48=$?
if [ $EC48 -eq 0 ]; then pass_test "T48: profile flags_remove+flags_append build succeeds"; else fail_test "T48: profile flags_remove+flags_append build succeeds" "exit $EC48"; fi

# Verify via lock that the effective flags are correct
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

# ============================================================
# T49: Profile compiler override
# ============================================================
TEST_DIR49="$WORKDIR/t49"
mkdir -p "$TEST_DIR49"
cat > "$TEST_DIR49/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("compiler override\n"); return 0; }
CEOF
cat > "$TEST_DIR49/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"cpp":{"compiler":"g++"}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF

# Build without profile (gcc)
OUT49A=$($BV build "$TEST_DIR49/manifest.json" 2>/dev/null)
FP49A=$(json_field_raw "$OUT49A" '["targets"][0]["fingerprint"]')

# Build with profile (g++)
rm -rf "$TEST_DIR49/store"
OUT49B=$($BV build "$TEST_DIR49/manifest.json" --profile cpp 2>/dev/null)
EC49=$?
FP49B=$(json_field_raw "$OUT49B" '["targets"][0]["fingerprint"]')

if [ $EC49 -eq 0 ] && [ "$FP49A" != "$FP49B" ]; then
    pass_test "T49: profile compiler override changes fingerprint"
else
    fail_test "T49: profile compiler override changes fingerprint" "ec=$EC49 fp_a=$FP49A fp_b=$FP49B"
fi

# Verify compiler in lockfile
rm -rf "$TEST_DIR49/store"
LOCK49=$($BV lock "$TEST_DIR49/manifest.json" --profile cpp 2>/dev/null)
LOCK49_COMPILER=$(echo "$LOCK49" | python3 -c "import sys,json; print(json.load(sys.stdin)['targets']['prog']['compiler'])" 2>/dev/null)
if [ "$LOCK49_COMPILER" = "g++" ]; then
    pass_test "T49: lockfile shows overridden compiler"
else
    fail_test "T49: lockfile shows overridden compiler" "got $LOCK49_COMPILER"
fi

# ============================================================
# T50: Profile env_capture_append
# ============================================================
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

# Build without profile
OUT50A=$($BV build "$TEST_DIR50/manifest.json" 2>/dev/null)
FP50A=$(json_field_raw "$OUT50A" '["targets"][0]["fingerprint"]')

# Build with profile (adds EXTRA_VAR to env_capture)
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

# ============================================================
# T51: Unknown profile error
# ============================================================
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

# ============================================================
# T52: Profile in lockfile - lock with --profile has "profile" field
# ============================================================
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

# ============================================================
# T53: Lock without profile - no "profile" field in lockfile JSON
# ============================================================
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

# ============================================================
# T54: Check with profile - lock with profile, check with same profile
# ============================================================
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

# ============================================================
# T55: Check profile mismatch - lock without profile, check with profile that changes flags
# ============================================================
TEST_DIR55="$WORKDIR/t55"
mkdir -p "$TEST_DIR55"
cat > "$TEST_DIR55/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("mismatch\n"); return 0; }
CEOF
cat > "$TEST_DIR55/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"rel":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF

# Lock without profile
LOCK55=$($BV lock "$TEST_DIR55/manifest.json" 2>/dev/null)
echo "$LOCK55" > "$TEST_DIR55/lockfile.json"

# Check with profile (changes effective flags)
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

# ============================================================
# T56: Profile validation - invalid profile field type
# ============================================================
TEST_DIR56="$WORKDIR/t56"
mkdir -p "$TEST_DIR56"
cat > "$TEST_DIR56/prog.c" << 'CEOF'
int main() { return 0; }
CEOF

# flags_append is a string instead of array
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

# ============================================================
# T57: Profile with deps - diamond dep structure, build with profile
# ============================================================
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

# Build without profile
OUT57A=$($BV build "$TEST_DIR57/manifest.json" 2>/dev/null)
EC57A=$?

# Build with profile
rm -rf "$TEST_DIR57/store"
OUT57B=$($BV build "$TEST_DIR57/manifest.json" --profile opt 2>/dev/null)
EC57B=$?

if [ $EC57A -eq 0 ] && [ $EC57B -eq 0 ]; then
    pass_test "T57: profile with diamond deps build succeeds"
else
    fail_test "T57: profile with diamond deps build succeeds" "ec=$EC57A/$EC57B"
fi

# All targets should have different fingerprints with profile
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

# ============================================================
# T58: Verify with profile - reproducibility still works with --profile
# ============================================================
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
