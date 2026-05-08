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

# T10: Verify (R4: cached_hash/fresh_hash)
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

# T12-T13: Audit (R4: chain_hash)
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

# T22: Audit missing baseline target (R4: partial baseline)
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
# R2 Tests (T26-T45) - Lock, Check, Lock-Diff
# ============================================================

# T26: Lock command basic structure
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

# T28: Check command - all match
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

# T29: Check detects source change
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

# T30: Check cascading dep change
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
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$CHECK30_VALID" = "true" ]; then
    pass_test "T30: cascading dep change with impacted_by"
else
    fail_test "T30: cascading dep change with impacted_by" "wrong cascade"
fi

# T31: Check env_changed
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

# T32: Check new_target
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

# T33: Invalid lockfile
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

# T36: lock-diff cascading dep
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

# T38: lock-diff invalid lockfile A
echo "not json" > "$WORKDIR/t38_bad.json"
$BV lock-diff "$WORKDIR/t38_bad.json" "$WORKDIR/t37_lf_b.json" >/dev/null 2>"$WORKDIR/t38_stderr.txt"
if [ $? -eq 1 ] && grep -q "invalid lockfile" "$WORKDIR/t38_stderr.txt"; then
    pass_test "T38: lock-diff invalid lockfile A"
else
    fail_test "T38: lock-diff invalid lockfile A" "missing"
fi

# T39: lock-diff missing lockfile B
$BV lock-diff "$WORKDIR/t37_lf_a.json" "/nonexistent/lf.json" >/dev/null 2>"$WORKDIR/t39_stderr.txt"
if [ $? -eq 1 ] && grep -q "lockfile not found" "$WORKDIR/t39_stderr.txt"; then
    pass_test "T39: lock-diff missing lockfile B"
else
    fail_test "T39: lock-diff missing lockfile B" "missing"
fi

# T40: Check with multiple change reasons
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

# T41: Check change_reasons sorted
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

# T42: Check targets in topological order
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

# T45: Lock fails on compile error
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
# R3 Tests (T46-T58) - Flag ordering + Profiles
# ============================================================

# T46: Flag ordering produces different fingerprints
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
    fail_test "T46: flag ordering produces different fingerprints" "same fingerprint"
fi

# T47: Basic profile build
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
FP47A=$(json_field_raw "$OUT47A" '["targets"][0]["fingerprint"]')
rm -rf "$TEST_DIR47/store"
OUT47B=$($BV build "$TEST_DIR47/manifest.json" --profile release 2>/dev/null)
FP47B=$(json_field_raw "$OUT47B" '["targets"][0]["fingerprint"]')
if [ "$FP47A" != "$FP47B" ]; then
    pass_test "T47: profile build produces different fingerprint"
else
    fail_test "T47: profile build produces different fingerprint" "same"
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
if [ $EC48 -eq 0 ]; then pass_test "T48: profile flags_remove+flags_append build succeeds"; else fail_test "T48: profile flags_remove+flags_append" "exit $EC48"; fi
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
FP49B=$(json_field_raw "$OUT49B" '["targets"][0]["fingerprint"]')
if [ "$FP49A" != "$FP49B" ]; then
    pass_test "T49: profile compiler override changes fingerprint"
else
    fail_test "T49: profile compiler override changes fingerprint" "same"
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
    fail_test "T50: profile env_capture_append changes fingerprint" "same"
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
if [ $? -eq 1 ] && grep -q "unknown profile" "$WORKDIR/t51_stderr.txt"; then
    pass_test "T51: unknown profile exits 1 with error"
else
    fail_test "T51: unknown profile exits 1 with error" "wrong"
fi

# T52: Lock with --profile has profile field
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
    fail_test "T52: lockfile has profile field" "got '$LOCK52_PROF'"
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
    fail_test "T53: lockfile has no profile field without --profile" "present"
fi

# T54: Check with same profile matches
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
    fail_test "T54: check with same profile matches lockfile" "wrong"
fi

# T55: Check with different profile detects flags_changed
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

# T56: Profile validation - invalid flags_append type
TEST_DIR56="$WORKDIR/t56"
mkdir -p "$TEST_DIR56"
cat > "$TEST_DIR56/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR56/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"bad":{"flags_append":"not_an_array"}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
$BV build "$TEST_DIR56/manifest.json" >/dev/null 2>"$WORKDIR/t56_stderr.txt"
if [ $? -eq 1 ] && grep -q "flags_append must be an array" "$WORKDIR/t56_stderr.txt"; then
    pass_test "T56: profile validation rejects invalid flags_append type"
else
    fail_test "T56: profile validation rejects invalid flags_append type" "wrong"
fi

# T57: Profile with diamond deps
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
rm -rf "$TEST_DIR57/store"
OUT57B=$($BV build "$TEST_DIR57/manifest.json" --profile opt 2>/dev/null)
if [ $? -eq 0 ]; then
    pass_test "T57: profile with diamond deps build succeeds"
else
    fail_test "T57: profile with diamond deps build succeeds" "non-zero"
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
# R4 Tests (T59-T70) - Verify changes + Audit chain_hash + Partial baselines
# ============================================================

# T59: Verify output uses cached_hash/fresh_hash (not first_hash/second_hash)
OUT59=$($BV verify "$TEST_DIR10/manifest.json" 2>"$WORKDIR/t59_stderr.txt")
T59_FIELDS=$(echo "$OUT59" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets'][0]
ok = 'cached_hash' in t and 'fresh_hash' in t and 'first_hash' not in t and 'second_hash' not in t
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T59_FIELDS" = "true" ]; then
    pass_test "T59: verify uses cached_hash/fresh_hash"
else
    fail_test "T59: verify uses cached_hash/fresh_hash" "wrong fields"
fi

# T60: Verify prints [verify] rebuilding message
if grep -q "\[verify\] rebuilding from clean state" "$WORKDIR/t59_stderr.txt"; then
    pass_test "T60: verify prints rebuilding message"
else
    fail_test "T60: verify prints rebuilding message" "missing"
fi

# T61: Audit has chain_hash field
TEST_DIR61="$WORKDIR/t61"
mkdir -p "$TEST_DIR61"
cat > "$TEST_DIR61/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR61/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
BUILD61=$($BV build "$TEST_DIR61/manifest.json" 2>/dev/null)
FP61=$(json_field_raw "$BUILD61" '["targets"][0]["fingerprint"]')
OH61=$(json_field_raw "$BUILD61" '["targets"][0]["output_hash"]')
cat > "$TEST_DIR61/baseline.json" << BEOF
{"targets":{"prog":{"fingerprint":"$FP61","output_hash":"$OH61"}}}
BEOF
AUDIT61=$($BV audit "$TEST_DIR61/manifest.json" --baseline "$TEST_DIR61/baseline.json" 2>/dev/null)
CH61=$(json_field_raw "$AUDIT61" '["chain_hash"]')
if [ ${#CH61} -eq 64 ]; then
    pass_test "T61: audit has chain_hash (64 hex chars)"
else
    fail_test "T61: audit has chain_hash" "got ${#CH61} chars"
fi

# T62: Audit chain_match when baseline has chain_hash
# Compute the expected chain_hash from FP61
EXPECTED_CH=$(echo -n "$FP61" | sha256sum | cut -d' ' -f1)
cat > "$TEST_DIR61/baseline_ch.json" << BEOF
{"chain_hash":"$EXPECTED_CH","targets":{"prog":{"fingerprint":"$FP61","output_hash":"$OH61"}}}
BEOF
AUDIT62=$($BV audit "$TEST_DIR61/manifest.json" --baseline "$TEST_DIR61/baseline_ch.json" 2>/dev/null)
CM62=$(json_field_raw "$AUDIT62" '["chain_match"]')
M62=$(json_field_raw "$AUDIT62" '["matches"]')
if [ "$CM62" = "true" ] && [ "$M62" = "true" ]; then
    pass_test "T62: audit chain_match true when chain_hash matches"
else
    fail_test "T62: audit chain_match" "cm=$CM62 m=$M62"
fi

# T63: Audit chain_match false when baseline chain_hash differs
cat > "$TEST_DIR61/baseline_ch_bad.json" << BEOF
{"chain_hash":"0000000000000000000000000000000000000000000000000000000000000000","targets":{"prog":{"fingerprint":"$FP61","output_hash":"$OH61"}}}
BEOF
AUDIT63=$($BV audit "$TEST_DIR61/manifest.json" --baseline "$TEST_DIR61/baseline_ch_bad.json" 2>/dev/null)
CM63=$(json_field_raw "$AUDIT63" '["chain_match"]')
M63=$(json_field_raw "$AUDIT63" '["matches"]')
if [ "$CM63" = "false" ] && [ "$M63" = "false" ]; then
    pass_test "T63: audit chain_match false makes matches false"
else
    fail_test "T63: audit chain_match false" "cm=$CM63 m=$M63"
fi

# T64: Audit chain_match omitted when baseline has no chain_hash
AUDIT64=$($BV audit "$TEST_DIR61/manifest.json" --baseline "$TEST_DIR61/baseline.json" 2>/dev/null)
T64_NO_CM=$(echo "$AUDIT64" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print('true' if 'chain_match' not in d else 'false')
" 2>/dev/null)
if [ "$T64_NO_CM" = "true" ]; then
    pass_test "T64: chain_match omitted when baseline has no chain_hash"
else
    fail_test "T64: chain_match omitted" "present"
fi

# T65: Audit chain_hash with multi-target
TEST_DIR65="$WORKDIR/t65"
mkdir -p "$TEST_DIR65"
cat > "$TEST_DIR65/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR65/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR65/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["a"]}]}
JEOF
BUILD65=$($BV build "$TEST_DIR65/manifest.json" 2>/dev/null)
FP65A=$(echo "$BUILD65" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='a']" 2>/dev/null)
FP65B=$(echo "$BUILD65" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='b']" 2>/dev/null)
OH65A=$(echo "$BUILD65" | python3 -c "import sys,json; [print(t['output_hash']) for t in json.load(sys.stdin)['targets'] if t['name']=='a']" 2>/dev/null)
OH65B=$(echo "$BUILD65" | python3 -c "import sys,json; [print(t['output_hash']) for t in json.load(sys.stdin)['targets'] if t['name']=='b']" 2>/dev/null)
EXPECTED_CH65=$(echo -n "${FP65A}${FP65B}" | sha256sum | cut -d' ' -f1)
cat > "$TEST_DIR65/baseline.json" << BEOF
{"chain_hash":"$EXPECTED_CH65","targets":{"a":{"fingerprint":"$FP65A","output_hash":"$OH65A"},"b":{"fingerprint":"$FP65B","output_hash":"$OH65B"}}}
BEOF
AUDIT65=$($BV audit "$TEST_DIR65/manifest.json" --baseline "$TEST_DIR65/baseline.json" 2>/dev/null)
M65=$(json_field_raw "$AUDIT65" '["matches"]')
CM65=$(json_field_raw "$AUDIT65" '["chain_match"]')
if [ "$M65" = "true" ] && [ "$CM65" = "true" ]; then
    pass_test "T65: audit multi-target chain_hash matches"
else
    fail_test "T65: audit multi-target chain_hash" "m=$M65 cm=$CM65"
fi

# T66: Verify cached_hash equals fresh_hash for deterministic builds
T66_CHECK=$(echo "$OUT59" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets'][0]
ok = t['cached_hash'] == t['fresh_hash'] and t['reproducible'] == True
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T66_CHECK" = "true" ]; then
    pass_test "T66: verify cached_hash equals fresh_hash"
else
    fail_test "T66: verify cached_hash equals fresh_hash" "differ"
fi

# T67: Verify with deps uses cached_hash/fresh_hash format and has chain_hash
OUT67=$($BV verify "$TEST_DIR4/manifest.json" 2>/dev/null)
T67_CHECK=$(echo "$OUT67" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
for t in d['targets']:
    if 'cached_hash' not in t or 'fresh_hash' not in t:
        ok = False
    if t['reproducible'] != True:
        ok = False
if 'chain_hash' not in d or len(d['chain_hash']) != 64:
    ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T67_CHECK" = "true" ]; then
    pass_test "T67: verify with deps all reproducible cached_hash/fresh_hash + chain_hash"
else
    fail_test "T67: verify with deps" "wrong"
fi

# T68: Audit with profile has chain_hash
TEST_DIR68="$WORKDIR/t68"
mkdir -p "$TEST_DIR68"
cat > "$TEST_DIR68/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR68/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"rel":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
BUILD68=$($BV build "$TEST_DIR68/manifest.json" --profile rel 2>/dev/null)
FP68=$(json_field_raw "$BUILD68" '["targets"][0]["fingerprint"]')
OH68=$(json_field_raw "$BUILD68" '["targets"][0]["output_hash"]')
cat > "$TEST_DIR68/baseline.json" << BEOF
{"targets":{"prog":{"fingerprint":"$FP68","output_hash":"$OH68"}}}
BEOF
AUDIT68=$($BV audit "$TEST_DIR68/manifest.json" --profile rel --baseline "$TEST_DIR68/baseline.json" 2>/dev/null)
CH68=$(json_field_raw "$AUDIT68" '["chain_hash"]')
M68=$(json_field_raw "$AUDIT68" '["matches"]')
if [ ${#CH68} -eq 64 ] && [ "$M68" = "true" ]; then
    pass_test "T68: audit with profile has chain_hash and matches"
else
    fail_test "T68: audit with profile" "ch=${#CH68} m=$M68"
fi

# T69: Verify has cached_size and fresh_size fields
T69_SIZES=$(echo "$OUT59" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets'][0]
ok = 'cached_size' in t and 'fresh_size' in t
ok = ok and isinstance(t['cached_size'], int) and isinstance(t['fresh_size'], int)
ok = ok and t['cached_size'] > 0 and t['fresh_size'] > 0
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T69_SIZES" = "true" ]; then
    pass_test "T69: verify has cached_size and fresh_size > 0"
else
    fail_test "T69: verify cached_size/fresh_size" "missing or zero"
fi

# T70: Verify chain_hash is present and correct
T70_CH=$(echo "$OUT59" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = 'chain_hash' in d and len(d['chain_hash']) == 64
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T70_CH" = "true" ]; then
    pass_test "T70: verify has chain_hash (64 hex chars)"
else
    fail_test "T70: verify chain_hash" "missing or wrong length"
fi

# T70b: Verify has fingerprint_stable field (should be true for deterministic builds)
T70B_FP=$(echo "$OUT59" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = 'fingerprint_stable' in d and d['fingerprint_stable'] == True
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T70B_FP" = "true" ]; then
    pass_test "T70b: verify has fingerprint_stable=true"
else
    fail_test "T70b: verify fingerprint_stable" "missing or not true"
fi

# T71: Audit extra_in_baseline - baseline has targets not in current manifest
TEST_DIR71="$WORKDIR/t71"
mkdir -p "$TEST_DIR71"
cat > "$TEST_DIR71/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR71/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"}]}
JEOF
BUILD71=$($BV build "$TEST_DIR71/manifest.json" 2>/dev/null)
FP71=$(json_field_raw "$BUILD71" '["targets"][0]["fingerprint"]')
OH71=$(json_field_raw "$BUILD71" '["targets"][0]["output_hash"]')
# Baseline has "a" and "removed_target"
cat > "$TEST_DIR71/baseline.json" << BEOF
{"targets":{"a":{"fingerprint":"$FP71","output_hash":"$OH71"},"removed_target":{"fingerprint":"0000000000000000000000000000000000000000000000000000000000000000","output_hash":"1111111111111111111111111111111111111111111111111111111111111111"}}}
BEOF
AUDIT71=$($BV audit "$TEST_DIR71/manifest.json" --baseline "$TEST_DIR71/baseline.json" 2>/dev/null)
T71_VALID=$(echo "$AUDIT71" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['matches'] != False: ok = False
# extra_in_baseline should be object array sorted by name
eib = d['extra_in_baseline']
if len(eib) != 1: ok = False
elif eib[0]['name'] != 'removed_target': ok = False
elif 'fingerprint' not in eib[0]: ok = False
elif 'output_hash' not in eib[0]: ok = False
if d['extra_in_current'] != []: ok = False
# Only common targets (a) should be in per-target array
names = [t['name'] for t in d['targets']]
if names != ['a']: ok = False
# a should match
if not d['targets'][0]['fingerprint_match']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T71_VALID" = "true" ]; then
    pass_test "T71: audit extra_in_baseline correct"
else
    fail_test "T71: audit extra_in_baseline" "wrong"
fi

# T72: Audit extra_in_current - current has targets not in baseline
TEST_DIR72="$WORKDIR/t72"
mkdir -p "$TEST_DIR72"
cat > "$TEST_DIR72/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR72/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR72/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out"}]}
JEOF
BUILD72=$($BV build "$TEST_DIR72/manifest.json" 2>/dev/null)
FP72A=$(echo "$BUILD72" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='a']" 2>/dev/null)
OH72A=$(echo "$BUILD72" | python3 -c "import sys,json; [print(t['output_hash']) for t in json.load(sys.stdin)['targets'] if t['name']=='a']" 2>/dev/null)
# Baseline only has "a"
cat > "$TEST_DIR72/baseline.json" << BEOF
{"targets":{"a":{"fingerprint":"$FP72A","output_hash":"$OH72A"}}}
BEOF
AUDIT72=$($BV audit "$TEST_DIR72/manifest.json" --baseline "$TEST_DIR72/baseline.json" 2>/dev/null)
T72_VALID=$(echo "$AUDIT72" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['matches'] != False: ok = False
if d['extra_in_baseline'] != []: ok = False
# extra_in_current should be object array sorted by name
eic = d['extra_in_current']
if len(eic) != 1: ok = False
elif eic[0]['name'] != 'b': ok = False
elif 'fingerprint' not in eic[0]: ok = False
elif 'output_hash' not in eic[0]: ok = False
# Only common target (a) in per-target array
names = [t['name'] for t in d['targets']]
if names != ['a']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T72_VALID" = "true" ]; then
    pass_test "T72: audit extra_in_current correct"
else
    fail_test "T72: audit extra_in_current" "wrong"
fi

# T73: Audit has extra_in_baseline and extra_in_current as empty arrays when all match
T73_VALID=$(echo "$AUDIT61" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if 'extra_in_baseline' not in d: ok = False
elif d['extra_in_baseline'] != []: ok = False
if 'extra_in_current' not in d: ok = False
elif d['extra_in_current'] != []: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T73_VALID" = "true" ]; then
    pass_test "T73: audit has empty extra arrays when all match"
else
    fail_test "T73: audit empty extra arrays" "missing or non-empty"
fi

# ============================================================
# R5 Tests (T74-T90) - Selective builds, Status, Constraints
# ============================================================

# T74: Selective build - --targets builds only named targets + deps
TEST_DIR74="$WORKDIR/t74"
mkdir -p "$TEST_DIR74"
for name in base lib app extra; do
cat > "$TEST_DIR74/${name}.c" << CEOF
#include <stdio.h>
int main() { printf("$name\n"); return 0; }
CEOF
done
cat > "$TEST_DIR74/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"base","sources":["base.c"],"compiler":"gcc","flags":["-O0"],"output":"base_out"},{"name":"lib","sources":["lib.c"],"compiler":"gcc","flags":["-O0"],"output":"lib_out","deps":["base"]},{"name":"app","sources":["app.c"],"compiler":"gcc","flags":["-O0"],"output":"app_out","deps":["lib"]},{"name":"extra","sources":["extra.c"],"compiler":"gcc","flags":["-O0"],"output":"extra_out"}]}
JEOF
OUT74=$($BV build "$TEST_DIR74/manifest.json" --targets app 2>"$WORKDIR/t74_stderr.txt")
EC74=$?
T74_VALID=$(echo "$OUT74" | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [t['name'] for t in d['targets']]
ok = True
# Should include app and its transitive deps: base, lib
if 'app' not in names: ok = False
if 'lib' not in names: ok = False
if 'base' not in names: ok = False
# Should NOT include extra
if 'extra' in names: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ $EC74 -eq 0 ] && [ "$T74_VALID" = "true" ]; then
    pass_test "T74: selective build includes named target + deps, excludes others"
else
    fail_test "T74: selective build" "ec=$EC74 valid=$T74_VALID"
fi

# T75: Selective build - unknown target in --targets errors
$BV build "$TEST_DIR74/manifest.json" --targets nosuch >/dev/null 2>"$WORKDIR/t75_stderr.txt"
EC75=$?
if [ $EC75 -eq 1 ] && grep -q "unknown target: 'nosuch'" "$WORKDIR/t75_stderr.txt"; then
    pass_test "T75: unknown target in --targets errors"
else
    fail_test "T75: unknown target in --targets" "ec=$EC75"
fi

# T76: Selective lock - lockfile only contains selected targets
LOCK76=$($BV lock "$TEST_DIR74/manifest.json" --targets lib 2>/dev/null)
T76_VALID=$(echo "$LOCK76" | python3 -c "
import sys, json
d = json.load(sys.stdin)
keys = sorted(d['targets'].keys())
# lib depends on base, so lockfile should have base and lib, not app or extra
ok = keys == ['base', 'lib']
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T76_VALID" = "true" ]; then
    pass_test "T76: selective lock - lockfile only contains selected targets + deps"
else
    fail_test "T76: selective lock" "got wrong targets"
fi

# T77: Selective check - only checks selected targets
# First create a full lockfile
rm -rf "$TEST_DIR74/store"
LOCK77_FULL=$($BV lock "$TEST_DIR74/manifest.json" 2>/dev/null)
echo "$LOCK77_FULL" > "$TEST_DIR74/lockfile.json"
# Now modify extra's source (not in our check set)
cat > "$TEST_DIR74/extra.c" << 'CEOF'
#include <stdio.h>
int main() { printf("extra_modified\n"); return 0; }
CEOF
rm -rf "$TEST_DIR74/store"
CHECK77=$($BV check "$TEST_DIR74/manifest.json" --targets base --lockfile "$TEST_DIR74/lockfile.json" 2>/dev/null)
T77_VALID=$(echo "$CHECK77" | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [t['name'] for t in d['targets']]
ok = True
# Only 'base' should be checked (no deps for base)
if names != ['base']: ok = False
# base hasn't changed, should match
if d['all_match'] != True: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T77_VALID" = "true" ]; then
    pass_test "T77: selective check only checks selected targets"
else
    fail_test "T77: selective check" "wrong"
fi

# T78: Status command - basic output format
TEST_DIR78="$WORKDIR/t78"
mkdir -p "$TEST_DIR78"
cat > "$TEST_DIR78/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR78/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
STATUS78=$($BV status "$TEST_DIR78/manifest.json" 2>/dev/null)
EC78=$?
T78_VALID=$(echo "$STATUS78" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if 'targets' not in d: ok = False
if 'total_cached' not in d: ok = False
if 'total_uncached' not in d: ok = False
if 'store_size_bytes' not in d: ok = False
t = d['targets'][0]
if 'name' not in t or 'fingerprint' not in t or 'cached' not in t or 'stale_entries' not in t: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ $EC78 -eq 0 ] && [ "$T78_VALID" = "true" ]; then
    pass_test "T78: status command basic output format"
else
    fail_test "T78: status output format" "ec=$EC78 valid=$T78_VALID"
fi

# T79: Status shows cached/uncached correctly after build
rm -rf "$TEST_DIR78/store"
$BV build "$TEST_DIR78/manifest.json" >/dev/null 2>/dev/null
STATUS79=$($BV status "$TEST_DIR78/manifest.json" 2>/dev/null)
T79_VALID=$(echo "$STATUS79" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['total_cached'] != 1: ok = False
if d['total_uncached'] != 0: ok = False
t = d['targets'][0]
if t['cached'] != True: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T79_VALID" = "true" ]; then
    pass_test "T79: status shows cached after build"
else
    fail_test "T79: status shows cached after build" "wrong"
fi

# T80: Status stale_entries count
TEST_DIR80="$WORKDIR/t80"
mkdir -p "$TEST_DIR80"
cat > "$TEST_DIR80/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR80/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
$BV build "$TEST_DIR80/manifest.json" >/dev/null 2>/dev/null
# Change source - old entry stays in store
cat > "$TEST_DIR80/prog.c" << 'CEOF'
int main() { return 42; }
CEOF
$BV build "$TEST_DIR80/manifest.json" >/dev/null 2>/dev/null
STATUS80=$($BV status "$TEST_DIR80/manifest.json" 2>/dev/null)
STALE80=$(echo "$STATUS80" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(d['targets'][0]['stale_entries'])
" 2>/dev/null)
if [ "$STALE80" = "1" ]; then
    pass_test "T80: status stale_entries counts old cached versions"
else
    fail_test "T80: status stale_entries" "got $STALE80"
fi

# T81: Status store_size_bytes
T81_SIZE=$(echo "$STATUS80" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print('true' if d['store_size_bytes'] > 0 else 'false')
" 2>/dev/null)
if [ "$T81_SIZE" = "true" ]; then
    pass_test "T81: status store_size_bytes > 0"
else
    fail_test "T81: status store_size_bytes" "zero or negative"
fi

# T82: Status with profile
TEST_DIR82="$WORKDIR/t82"
mkdir -p "$TEST_DIR82"
cat > "$TEST_DIR82/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR82/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"rel":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
# Build without profile
$BV build "$TEST_DIR82/manifest.json" >/dev/null 2>/dev/null
# Status with profile - fingerprint should differ, so cached=false
STATUS82=$($BV status "$TEST_DIR82/manifest.json" --profile rel 2>/dev/null)
T82_VALID=$(echo "$STATUS82" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets'][0]
# With profile applied, fingerprint changes, so should be uncached
ok = t['cached'] == False and d['total_uncached'] == 1
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T82_VALID" = "true" ]; then
    pass_test "T82: status with profile shows uncached (different fingerprint)"
else
    fail_test "T82: status with profile" "wrong"
fi

# T83: Constraint require_profiles - passes with correct profile
TEST_DIR83="$WORKDIR/t83"
mkdir -p "$TEST_DIR83"
cat > "$TEST_DIR83/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR83/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"release":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","constraints":{"require_profiles":["release"]}}]}
JEOF
OUT83=$($BV build "$TEST_DIR83/manifest.json" --profile release 2>/dev/null)
EC83=$?
if [ $EC83 -eq 0 ]; then
    pass_test "T83: constraint require_profiles passes with correct profile"
else
    fail_test "T83: constraint require_profiles passes" "exit $EC83"
fi

# T84: Constraint require_profiles - fails without profile
$BV build "$TEST_DIR83/manifest.json" >/dev/null 2>"$WORKDIR/t84_stderr.txt"
EC84=$?
if [ $EC84 -eq 1 ] && grep -q "target 'prog' requires profile:" "$WORKDIR/t84_stderr.txt"; then
    pass_test "T84: constraint require_profiles fails without profile"
else
    fail_test "T84: constraint require_profiles fails" "ec=$EC84"
fi

# T85: Constraint incompatible_profiles - fails with matching profile
TEST_DIR85="$WORKDIR/t85"
mkdir -p "$TEST_DIR85"
cat > "$TEST_DIR85/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR85/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"debug":{"flags_append":["-g"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","constraints":{"incompatible_profiles":["debug"]}}]}
JEOF
$BV build "$TEST_DIR85/manifest.json" --profile debug >/dev/null 2>"$WORKDIR/t85_stderr.txt"
EC85=$?
if [ $EC85 -eq 1 ] && grep -q "target 'prog' incompatible with profile: 'debug'" "$WORKDIR/t85_stderr.txt"; then
    pass_test "T85: constraint incompatible_profiles fails with matching profile"
else
    fail_test "T85: constraint incompatible_profiles fails" "ec=$EC85"
fi

# T86: Constraints with --targets - only checks constraints for build set
TEST_DIR86="$WORKDIR/t86"
mkdir -p "$TEST_DIR86"
cat > "$TEST_DIR86/safe.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR86/restricted.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR86/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"release":{"flags_append":["-O2"]}},"targets":[{"name":"safe","sources":["safe.c"],"compiler":"gcc","flags":["-O0"],"output":"safe_out"},{"name":"restricted","sources":["restricted.c"],"compiler":"gcc","flags":["-O0"],"output":"restricted_out","constraints":{"require_profiles":["release"]}}]}
JEOF
# Build only "safe" target -- "restricted" has require_profiles constraint but is not in the build set
OUT86=$($BV build "$TEST_DIR86/manifest.json" --targets safe 2>/dev/null)
EC86=$?
if [ $EC86 -eq 0 ]; then
    pass_test "T86: constraints only checked for build set targets"
else
    fail_test "T86: constraints only checked for build set" "exit $EC86"
fi

# T87: --targets and --profile combined
TEST_DIR87="$WORKDIR/t87"
mkdir -p "$TEST_DIR87"
cat > "$TEST_DIR87/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR87/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR87/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"opt":{"flags_append":["-O2"]}},"targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["a"]}]}
JEOF
# Build only target b with profile opt -- should include a (dep) and b
OUT87=$($BV build "$TEST_DIR87/manifest.json" --targets b --profile opt 2>/dev/null)
EC87=$?
T87_VALID=$(echo "$OUT87" | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = sorted([t['name'] for t in d['targets']])
ok = names == ['a', 'b']
print('true' if ok else 'false')
" 2>/dev/null)
if [ $EC87 -eq 0 ] && [ "$T87_VALID" = "true" ]; then
    pass_test "T87: --targets and --profile combined"
else
    fail_test "T87: --targets and --profile combined" "ec=$EC87 valid=$T87_VALID"
fi
# Verify fingerprints differ from no-profile build
rm -rf "$TEST_DIR87/store"
OUT87_NOPROF=$($BV build "$TEST_DIR87/manifest.json" --targets b 2>/dev/null)
FP87_PROF=$(echo "$OUT87" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='b']" 2>/dev/null)
FP87_NOPROF=$(echo "$OUT87_NOPROF" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='b']" 2>/dev/null)
if [ "$FP87_PROF" != "$FP87_NOPROF" ]; then
    pass_test "T87: --targets+--profile fingerprint differs from no profile"
else
    fail_test "T87: fingerprint differs" "same"
fi

# T88: Status does NOT accept --targets (always shows all targets)
# Verify status shows ALL targets regardless
TEST_DIR88="$WORKDIR/t88"
mkdir -p "$TEST_DIR88"
cat > "$TEST_DIR88/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR88/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR88/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out"}]}
JEOF
STATUS88=$($BV status "$TEST_DIR88/manifest.json" 2>/dev/null)
T88_COUNT=$(echo "$STATUS88" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(len(d['targets']))
" 2>/dev/null)
if [ "$T88_COUNT" = "2" ]; then
    pass_test "T88: status always shows all targets"
else
    fail_test "T88: status always shows all targets" "count=$T88_COUNT"
fi

# T89: Constraint require_profiles error message format
$BV build "$TEST_DIR83/manifest.json" >/dev/null 2>"$WORKDIR/t89_stderr.txt"
if grep -q "requires profile: release" "$WORKDIR/t89_stderr.txt"; then
    pass_test "T89: require_profiles error lists profile names"
else
    fail_test "T89: require_profiles error message" "wrong format"
fi

# T90: Constraints checked for status too
$BV status "$TEST_DIR83/manifest.json" >/dev/null 2>"$WORKDIR/t90_stderr.txt"
EC90=$?
if [ $EC90 -eq 1 ] && grep -q "target 'prog' requires profile:" "$WORKDIR/t90_stderr.txt"; then
    pass_test "T90: constraints checked for status command"
else
    fail_test "T90: constraints checked for status" "ec=$EC90"
fi

# ============================================================
# R5 Hard Tests (T91-T97) - Discriminating tests for R5 features
# ============================================================

# T91: Diamond dependency --targets closure - exact target sets
# A->B, A->C, B->D, C->D (diamond). --targets A => {A,B,C,D}; --targets B => {B,D}
TEST_DIR91="$WORKDIR/t91"
mkdir -p "$TEST_DIR91"
for name in a b c d; do
cat > "$TEST_DIR91/${name}.c" << CEOF
#include <stdio.h>
int main() { printf("$name\n"); return 0; }
CEOF
done
cat > "$TEST_DIR91/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out","deps":["b","c"]},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["d"]},{"name":"c","sources":["c.c"],"compiler":"gcc","flags":["-O0"],"output":"c_out","deps":["d"]},{"name":"d","sources":["d.c"],"compiler":"gcc","flags":["-O0"],"output":"d_out"}]}
JEOF
# Case 1: --targets a should build all 4 in topo order
OUT91A=$($BV build "$TEST_DIR91/manifest.json" --targets a 2>"$WORKDIR/t91a_stderr.txt")
EC91A=$?
T91A_NAMES=$(echo "$OUT91A" | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [t['name'] for t in d['targets']]
print(','.join(sorted(names)))
" 2>/dev/null)
T91A_COUNT=$(echo "$OUT91A" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(len(d['targets']))
" 2>/dev/null)
if [ $EC91A -eq 0 ] && [ "$T91A_NAMES" = "a,b,c,d" ] && [ "$T91A_COUNT" = "4" ]; then
    pass_test "T91a: --targets a includes full diamond closure {a,b,c,d}"
else
    fail_test "T91a: --targets a diamond closure" "ec=$EC91A names=$T91A_NAMES count=$T91A_COUNT"
fi
# Verify topological order: d must appear before b AND c, b and c before a
T91A_ORDER=$(echo "$OUT91A" | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [t['name'] for t in d['targets']]
idx = {n: i for i, n in enumerate(names)}
ok = idx['d'] < idx['b'] and idx['d'] < idx['c'] and idx['b'] < idx['a'] and idx['c'] < idx['a']
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T91A_ORDER" = "true" ]; then
    pass_test "T91b: --targets a builds in correct topo order (d before b,c before a)"
else
    fail_test "T91b: --targets a topo order" "wrong order"
fi
# Case 2: --targets b should build only {b,d}
rm -rf "$TEST_DIR91/store"
OUT91B=$($BV build "$TEST_DIR91/manifest.json" --targets b 2>"$WORKDIR/t91b_stderr.txt")
EC91B=$?
T91B_NAMES=$(echo "$OUT91B" | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [t['name'] for t in d['targets']]
print(','.join(sorted(names)))
" 2>/dev/null)
T91B_COUNT=$(echo "$OUT91B" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(len(d['targets']))
" 2>/dev/null)
if [ $EC91B -eq 0 ] && [ "$T91B_NAMES" = "b,d" ] && [ "$T91B_COUNT" = "2" ]; then
    pass_test "T91c: --targets b includes only {b,d}, not a or c"
else
    fail_test "T91c: --targets b closure" "ec=$EC91B names=$T91B_NAMES count=$T91B_COUNT"
fi

# T92: Status store_size_bytes matches actual file size sum under objects/
TEST_DIR92="$WORKDIR/t92"
mkdir -p "$TEST_DIR92"
cat > "$TEST_DIR92/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("size test\n"); return 0; }
CEOF
cat > "$TEST_DIR92/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
$BV build "$TEST_DIR92/manifest.json" >/dev/null 2>/dev/null
STATUS92=$($BV status "$TEST_DIR92/manifest.json" 2>/dev/null)
REPORTED_SIZE=$(echo "$STATUS92" | python3 -c "import sys,json; print(json.load(sys.stdin)['store_size_bytes'])" 2>/dev/null)
# Compute actual size same way as Oracle: sum of file sizes (not du -sb which counts blocks)
ACTUAL_SIZE=$(python3 -c "
import os
total = 0
objects_dir = '$TEST_DIR92/store/objects'
for root, dirs, files in os.walk(objects_dir):
    for f in files:
        total += os.path.getsize(os.path.join(root, f))
print(total)
" 2>/dev/null)
if [ -n "$REPORTED_SIZE" ] && [ -n "$ACTUAL_SIZE" ] && [ "$REPORTED_SIZE" = "$ACTUAL_SIZE" ]; then
    pass_test "T92: store_size_bytes matches actual file size sum"
else
    fail_test "T92: store_size_bytes accuracy" "reported=$REPORTED_SIZE actual=$ACTUAL_SIZE"
fi

# T93: Selective check --targets reports correct change_reasons
TEST_DIR93="$WORKDIR/t93"
mkdir -p "$TEST_DIR93"
cat > "$TEST_DIR93/lib.c" << 'CEOF'
int lib_func() { return 1; }
int main() { return lib_func(); }
CEOF
cat > "$TEST_DIR93/app.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR93/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"lib","sources":["lib.c"],"compiler":"gcc","flags":["-O0"],"output":"lib_out"},{"name":"app","sources":["app.c"],"compiler":"gcc","flags":["-O0"],"output":"app_out","deps":["lib"]}]}
JEOF
# Lock the initial state
$BV lock "$TEST_DIR93/manifest.json" > "$TEST_DIR93/lock.json" 2>/dev/null
# Change lib source
cat > "$TEST_DIR93/lib.c" << 'CEOF'
int lib_func() { return 42; }
int main() { return lib_func(); }
CEOF
# Check only --targets lib
CHECK93=$($BV check "$TEST_DIR93/manifest.json" --lockfile "$TEST_DIR93/lock.json" --targets lib 2>/dev/null)
T93_VALID=$(echo "$CHECK93" | python3 -c "
import sys, json
d = json.load(sys.stdin)
# Should have exactly 1 target (lib only)
if len(d['targets']) != 1:
    print('false'); sys.exit(0)
t = d['targets'][0]
ok = (t['name'] == 'lib' and
      t['fingerprint_match'] == False and
      'source_changed' in t['change_reasons'] and
      d['all_match'] == False)
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T93_VALID" = "true" ]; then
    pass_test "T93: selective check --targets reports source_changed for modified target"
else
    fail_test "T93: selective check change_reasons" "got: $CHECK93"
fi

# T94: Multiple constraints on same target - require_profiles AND incompatible_profiles
TEST_DIR94="$WORKDIR/t94"
mkdir -p "$TEST_DIR94"
cat > "$TEST_DIR94/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR94/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"release":{"flags_append":["-O2"]},"debug":{"flags_append":["-g"]},"fast":{"flags_append":["-O3"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","constraints":{"require_profiles":["release","fast"],"incompatible_profiles":["debug"]}}]}
JEOF
# Case 1: profile=release satisfies require, not in incompatible -> should PASS
OUT94A=$($BV build "$TEST_DIR94/manifest.json" --profile release 2>/dev/null)
EC94A=$?
if [ $EC94A -eq 0 ]; then
    pass_test "T94a: dual constraints - release satisfies require and not in incompatible"
else
    fail_test "T94a: dual constraints release" "exit $EC94A"
fi
# Case 2: profile=debug is NOT in require_profiles -> should FAIL with require error
$BV build "$TEST_DIR94/manifest.json" --profile debug >/dev/null 2>"$WORKDIR/t94b_stderr.txt"
EC94B=$?
if [ $EC94B -eq 1 ] && grep -q "target 'prog' requires profile:" "$WORKDIR/t94b_stderr.txt"; then
    pass_test "T94b: dual constraints - debug fails require_profiles check (checked before incompatible)"
else
    fail_test "T94b: dual constraints debug fails require" "ec=$EC94B stderr=$(cat $WORKDIR/t94b_stderr.txt)"
fi
# Case 3: no profile at all -> should FAIL require
$BV build "$TEST_DIR94/manifest.json" >/dev/null 2>"$WORKDIR/t94c_stderr.txt"
EC94C=$?
if [ $EC94C -eq 1 ] && grep -q "target 'prog' requires profile:" "$WORKDIR/t94c_stderr.txt"; then
    pass_test "T94c: dual constraints - no profile fails require_profiles"
else
    fail_test "T94c: dual constraints no profile" "ec=$EC94C"
fi

# T95: Status with no store directory - all uncached, stale_entries=0, store_size_bytes=0
TEST_DIR95="$WORKDIR/t95"
mkdir -p "$TEST_DIR95"
cat > "$TEST_DIR95/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR95/manifest.json" << 'JEOF'
{"store_root":"./nonexistent_store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
# Ensure the store directory does NOT exist
rm -rf "$TEST_DIR95/nonexistent_store"
STATUS95=$($BV status "$TEST_DIR95/manifest.json" 2>/dev/null)
EC95=$?
T95_VALID=$(echo "$STATUS95" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets'][0]
ok = (d['total_cached'] == 0 and
      d['total_uncached'] == 1 and
      d['store_size_bytes'] == 0 and
      t['cached'] == False and
      t['stale_entries'] == 0 and
      t['name'] == 'prog' and
      len(t['fingerprint']) == 64)
print('true' if ok else 'false')
" 2>/dev/null)
if [ $EC95 -eq 0 ] && [ "$T95_VALID" = "true" ]; then
    pass_test "T95: status with no store: uncached, stale_entries=0, store_size_bytes=0"
else
    fail_test "T95: status no store" "ec=$EC95 output=$STATUS95"
fi

# T96: Constraint error message specificity - exact format check
TEST_DIR96="$WORKDIR/t96"
mkdir -p "$TEST_DIR96"
cat > "$TEST_DIR96/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR96/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"debug":{"flags_append":["-g"]}},"targets":[{"name":"myapp","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","constraints":{"require_profiles":["release","staging"]}}]}
JEOF
# Build without profile - check exact error format
$BV build "$TEST_DIR96/manifest.json" >/dev/null 2>"$WORKDIR/t96a_stderr.txt"
EC96A=$?
# Exact format: "error: target '<name>' requires profile: <profile1>, <profile2>"
if [ $EC96A -eq 1 ] && grep -q "error: target 'myapp' requires profile: release, staging" "$WORKDIR/t96a_stderr.txt"; then
    pass_test "T96a: require_profiles error has exact format with target name and profile list"
else
    fail_test "T96a: require_profiles exact error format" "ec=$EC96A stderr=$(cat $WORKDIR/t96a_stderr.txt)"
fi
# Now test incompatible error format
cat > "$TEST_DIR96/manifest2.json" << 'JEOF'
{"store_root":"./store","profiles":{"debug":{"flags_append":["-g"]}},"targets":[{"name":"myapp","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","constraints":{"incompatible_profiles":["debug"]}}]}
JEOF
$BV build "$TEST_DIR96/manifest2.json" --profile debug >/dev/null 2>"$WORKDIR/t96b_stderr.txt"
EC96B=$?
# Exact format: "error: target '<name>' incompatible with profile: '<profile_name>'"
if [ $EC96B -eq 1 ] && grep -q "error: target 'myapp' incompatible with profile: 'debug'" "$WORKDIR/t96b_stderr.txt"; then
    pass_test "T96b: incompatible_profiles error has exact format with quoted profile name"
else
    fail_test "T96b: incompatible_profiles exact error format" "ec=$EC96B stderr=$(cat $WORKDIR/t96b_stderr.txt)"
fi

# T97: Lock with --targets produces lockfile with only selected targets
TEST_DIR97="$WORKDIR/t97"
mkdir -p "$TEST_DIR97"
cat > "$TEST_DIR97/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR97/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR97/c.c" << 'CEOF'
int main() { return 2; }
CEOF
cat > "$TEST_DIR97/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["a"]},{"name":"c","sources":["c.c"],"compiler":"gcc","flags":["-O0"],"output":"c_out"}]}
JEOF
# Lock only target b (should include a as transitive dep)
LOCK97=$($BV lock "$TEST_DIR97/manifest.json" --targets b 2>/dev/null)
EC97=$?
T97_VALID=$(echo "$LOCK97" | python3 -c "
import sys, json
d = json.load(sys.stdin)
target_names = sorted(d['targets'].keys())
# Should contain exactly a and b (b requested + a as dep), NOT c
ok = (target_names == ['a', 'b'] and
      'c' not in d['targets'] and
      len(d['targets']['a']['fingerprint']) == 64 and
      len(d['targets']['b']['fingerprint']) == 64)
print('true' if ok else 'false')
" 2>/dev/null)
if [ $EC97 -eq 0 ] && [ "$T97_VALID" = "true" ]; then
    pass_test "T97: lock --targets b produces lockfile with only {a,b}, excludes c"
else
    fail_test "T97: lock --targets selective" "ec=$EC97 output=$LOCK97"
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
