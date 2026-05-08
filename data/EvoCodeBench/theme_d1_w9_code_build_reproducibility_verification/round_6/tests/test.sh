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
{"version":1,"created":"2024-01-01T00:00:00Z","targets":{"prog":{"fingerprint":"aaaa000000000000000000000000000000000000000000000000000000000000","output_hash":"bbbb000000000000000000000000000000000000000000000000000000000000","source_hashes":{"prog.c":"cccc000000000000000000000000000000000000000000000000000000000000"},"dep_fingerprints":{},"env_values":{},"compiler":"gcc","flags":["-O0"],"pre_build":"","post_build":""}}}
LEOF
cat > "$WORKDIR/t37_lf_b.json" << 'LEOF'
{"version":1,"created":"2024-01-02T00:00:00Z","targets":{"prog":{"fingerprint":"dddd000000000000000000000000000000000000000000000000000000000000","output_hash":"eeee000000000000000000000000000000000000000000000000000000000000","source_hashes":{"prog.c":"cccc000000000000000000000000000000000000000000000000000000000000"},"dep_fingerprints":{},"env_values":{},"compiler":"g++","flags":["-O2","-Wall"],"pre_build":"","post_build":""}}}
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
# R4 Tests (T59-T68) - Verify changes + Audit chain_hash
# ============================================================

# T59: Verify output uses cached_hash/fresh_hash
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

# T67: Verify with deps uses cached_hash/fresh_hash format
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
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T67_CHECK" = "true" ]; then
    pass_test "T67: verify with deps all reproducible cached_hash/fresh_hash"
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

# ============================================================
# R5 Tests (T69-T82) - Selective builds, Status, Constraints
# ============================================================

# T69: Selective build - --targets builds only named targets + deps
TEST_DIR69="$WORKDIR/t69"
mkdir -p "$TEST_DIR69"
for name in base lib app extra; do
cat > "$TEST_DIR69/${name}.c" << CEOF
#include <stdio.h>
int main() { printf("$name\n"); return 0; }
CEOF
done
cat > "$TEST_DIR69/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"base","sources":["base.c"],"compiler":"gcc","flags":["-O0"],"output":"base_out"},{"name":"lib","sources":["lib.c"],"compiler":"gcc","flags":["-O0"],"output":"lib_out","deps":["base"]},{"name":"app","sources":["app.c"],"compiler":"gcc","flags":["-O0"],"output":"app_out","deps":["lib"]},{"name":"extra","sources":["extra.c"],"compiler":"gcc","flags":["-O0"],"output":"extra_out"}]}
JEOF
OUT69=$($BV build "$TEST_DIR69/manifest.json" --targets app 2>"$WORKDIR/t69_stderr.txt")
EC69=$?
T69_VALID=$(echo "$OUT69" | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [t['name'] for t in d['targets']]
ok = True
if 'app' not in names: ok = False
if 'lib' not in names: ok = False
if 'base' not in names: ok = False
if 'extra' in names: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ $EC69 -eq 0 ] && [ "$T69_VALID" = "true" ]; then
    pass_test "T69: selective build includes named target + deps, excludes others"
else
    fail_test "T69: selective build" "ec=$EC69 valid=$T69_VALID"
fi

# T70: Selective build - unknown target in --targets errors
$BV build "$TEST_DIR69/manifest.json" --targets nosuch >/dev/null 2>"$WORKDIR/t70_stderr.txt"
EC70=$?
if [ $EC70 -eq 1 ] && grep -q "unknown target: 'nosuch'" "$WORKDIR/t70_stderr.txt"; then
    pass_test "T70: unknown target in --targets errors"
else
    fail_test "T70: unknown target in --targets" "ec=$EC70"
fi

# T71: Selective lock - lockfile only contains selected targets
LOCK71=$($BV lock "$TEST_DIR69/manifest.json" --targets lib 2>/dev/null)
T71_VALID=$(echo "$LOCK71" | python3 -c "
import sys, json
d = json.load(sys.stdin)
keys = sorted(d['targets'].keys())
ok = keys == ['base', 'lib']
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T71_VALID" = "true" ]; then
    pass_test "T71: selective lock - lockfile only contains selected targets + deps"
else
    fail_test "T71: selective lock" "got wrong targets"
fi

# T72: Selective check - only checks selected targets
rm -rf "$TEST_DIR69/store"
LOCK72_FULL=$($BV lock "$TEST_DIR69/manifest.json" 2>/dev/null)
echo "$LOCK72_FULL" > "$TEST_DIR69/lockfile.json"
cat > "$TEST_DIR69/extra.c" << 'CEOF'
#include <stdio.h>
int main() { printf("extra_modified\n"); return 0; }
CEOF
rm -rf "$TEST_DIR69/store"
CHECK72=$($BV check "$TEST_DIR69/manifest.json" --targets base --lockfile "$TEST_DIR69/lockfile.json" 2>/dev/null)
T72_VALID=$(echo "$CHECK72" | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [t['name'] for t in d['targets']]
ok = True
if names != ['base']: ok = False
if d['all_match'] != True: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T72_VALID" = "true" ]; then
    pass_test "T72: selective check only checks selected targets"
else
    fail_test "T72: selective check" "wrong"
fi

# T73: Status command - basic output format
TEST_DIR73="$WORKDIR/t73"
mkdir -p "$TEST_DIR73"
cat > "$TEST_DIR73/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR73/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
STATUS73=$($BV status "$TEST_DIR73/manifest.json" 2>/dev/null)
EC73=$?
T73_VALID=$(echo "$STATUS73" | python3 -c "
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
if [ $EC73 -eq 0 ] && [ "$T73_VALID" = "true" ]; then
    pass_test "T73: status command basic output format"
else
    fail_test "T73: status output format" "ec=$EC73 valid=$T73_VALID"
fi

# T74: Status shows cached/uncached correctly after build
rm -rf "$TEST_DIR73/store"
$BV build "$TEST_DIR73/manifest.json" >/dev/null 2>/dev/null
STATUS74=$($BV status "$TEST_DIR73/manifest.json" 2>/dev/null)
T74_VALID=$(echo "$STATUS74" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['total_cached'] != 1: ok = False
if d['total_uncached'] != 0: ok = False
t = d['targets'][0]
if t['cached'] != True: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T74_VALID" = "true" ]; then
    pass_test "T74: status shows cached after build"
else
    fail_test "T74: status shows cached after build" "wrong"
fi

# T75: Status stale_entries count
TEST_DIR75="$WORKDIR/t75"
mkdir -p "$TEST_DIR75"
cat > "$TEST_DIR75/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR75/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
$BV build "$TEST_DIR75/manifest.json" >/dev/null 2>/dev/null
cat > "$TEST_DIR75/prog.c" << 'CEOF'
int main() { return 42; }
CEOF
$BV build "$TEST_DIR75/manifest.json" >/dev/null 2>/dev/null
STATUS75=$($BV status "$TEST_DIR75/manifest.json" 2>/dev/null)
STALE75=$(echo "$STATUS75" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(d['targets'][0]['stale_entries'])
" 2>/dev/null)
if [ "$STALE75" = "1" ]; then
    pass_test "T75: status stale_entries counts old cached versions"
else
    fail_test "T75: status stale_entries" "got $STALE75"
fi

# T76: Status store_size_bytes
T76_SIZE=$(echo "$STATUS75" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print('true' if d['store_size_bytes'] > 0 else 'false')
" 2>/dev/null)
if [ "$T76_SIZE" = "true" ]; then
    pass_test "T76: status store_size_bytes > 0"
else
    fail_test "T76: status store_size_bytes" "zero or negative"
fi

# T77: Status with profile
TEST_DIR77="$WORKDIR/t77"
mkdir -p "$TEST_DIR77"
cat > "$TEST_DIR77/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR77/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"rel":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
$BV build "$TEST_DIR77/manifest.json" >/dev/null 2>/dev/null
STATUS77=$($BV status "$TEST_DIR77/manifest.json" --profile rel 2>/dev/null)
T77_VALID=$(echo "$STATUS77" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets'][0]
ok = t['cached'] == False and d['total_uncached'] == 1
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T77_VALID" = "true" ]; then
    pass_test "T77: status with profile shows uncached (different fingerprint)"
else
    fail_test "T77: status with profile" "wrong"
fi

# T78: Constraint require_profiles - passes with correct profile
TEST_DIR78="$WORKDIR/t78"
mkdir -p "$TEST_DIR78"
cat > "$TEST_DIR78/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR78/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"release":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","constraints":{"require_profiles":["release"]}}]}
JEOF
OUT78=$($BV build "$TEST_DIR78/manifest.json" --profile release 2>/dev/null)
EC78=$?
if [ $EC78 -eq 0 ]; then
    pass_test "T78: constraint require_profiles passes with correct profile"
else
    fail_test "T78: constraint require_profiles passes" "exit $EC78"
fi

# T79: Constraint require_profiles - fails without profile
$BV build "$TEST_DIR78/manifest.json" >/dev/null 2>"$WORKDIR/t79_stderr.txt"
EC79=$?
if [ $EC79 -eq 1 ] && grep -q "target 'prog' requires profile:" "$WORKDIR/t79_stderr.txt"; then
    pass_test "T79: constraint require_profiles fails without profile"
else
    fail_test "T79: constraint require_profiles fails" "ec=$EC79"
fi

# T80: Constraint incompatible_profiles - fails with matching profile
TEST_DIR80="$WORKDIR/t80"
mkdir -p "$TEST_DIR80"
cat > "$TEST_DIR80/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR80/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"debug":{"flags_append":["-g"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","constraints":{"incompatible_profiles":["debug"]}}]}
JEOF
$BV build "$TEST_DIR80/manifest.json" --profile debug >/dev/null 2>"$WORKDIR/t80_stderr.txt"
EC80=$?
if [ $EC80 -eq 1 ] && grep -q "target 'prog' incompatible with profile: 'debug'" "$WORKDIR/t80_stderr.txt"; then
    pass_test "T80: constraint incompatible_profiles fails with matching profile"
else
    fail_test "T80: constraint incompatible_profiles fails" "ec=$EC80"
fi

# T81: Constraints with --targets - only checks constraints for build set
TEST_DIR81="$WORKDIR/t81"
mkdir -p "$TEST_DIR81"
cat > "$TEST_DIR81/safe.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR81/restricted.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR81/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"release":{"flags_append":["-O2"]}},"targets":[{"name":"safe","sources":["safe.c"],"compiler":"gcc","flags":["-O0"],"output":"safe_out"},{"name":"restricted","sources":["restricted.c"],"compiler":"gcc","flags":["-O0"],"output":"restricted_out","constraints":{"require_profiles":["release"]}}]}
JEOF
OUT81=$($BV build "$TEST_DIR81/manifest.json" --targets safe 2>/dev/null)
EC81=$?
if [ $EC81 -eq 0 ]; then
    pass_test "T81: constraints only checked for build set targets"
else
    fail_test "T81: constraints only checked for build set" "exit $EC81"
fi

# T82: --targets and --profile combined
TEST_DIR82="$WORKDIR/t82"
mkdir -p "$TEST_DIR82"
cat > "$TEST_DIR82/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR82/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR82/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"opt":{"flags_append":["-O2"]}},"targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["a"]}]}
JEOF
OUT82=$($BV build "$TEST_DIR82/manifest.json" --targets b --profile opt 2>/dev/null)
EC82=$?
T82_VALID=$(echo "$OUT82" | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = sorted([t['name'] for t in d['targets']])
ok = names == ['a', 'b']
print('true' if ok else 'false')
" 2>/dev/null)
if [ $EC82 -eq 0 ] && [ "$T82_VALID" = "true" ]; then
    pass_test "T82: --targets and --profile combined"
else
    fail_test "T82: --targets and --profile combined" "ec=$EC82 valid=$T82_VALID"
fi
rm -rf "$TEST_DIR82/store"
OUT82_NOPROF=$($BV build "$TEST_DIR82/manifest.json" --targets b 2>/dev/null)
FP82_PROF=$(echo "$OUT82" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='b']" 2>/dev/null)
FP82_NOPROF=$(echo "$OUT82_NOPROF" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='b']" 2>/dev/null)
if [ "$FP82_PROF" != "$FP82_NOPROF" ]; then
    pass_test "T82: --targets+--profile fingerprint differs from no profile"
else
    fail_test "T82: fingerprint differs" "same"
fi

# ============================================================
# R6 Tests (T83-T106) - Build Hooks + Export Command
# ============================================================

# T83: Build with pre_build hook runs the hook
TEST_DIR83="$WORKDIR/t83"
mkdir -p "$TEST_DIR83"
cat > "$TEST_DIR83/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR83/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"touch pre_marker.txt"}]}
JEOF
$BV build "$TEST_DIR83/manifest.json" >/dev/null 2>/dev/null
if [ -f "$TEST_DIR83/pre_marker.txt" ]; then
    pass_test "T83: pre_build hook executes"
else
    fail_test "T83: pre_build hook executes" "marker file not found"
fi

# T84: Build with post_build hook runs the hook
TEST_DIR84="$WORKDIR/t84"
mkdir -p "$TEST_DIR84"
cat > "$TEST_DIR84/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR84/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","post_build":"touch post_marker.txt"}]}
JEOF
$BV build "$TEST_DIR84/manifest.json" >/dev/null 2>/dev/null
if [ -f "$TEST_DIR84/post_marker.txt" ]; then
    pass_test "T84: post_build hook executes"
else
    fail_test "T84: post_build hook executes" "marker file not found"
fi

# T85: post_build receives OUTPUT env var
TEST_DIR85="$WORKDIR/t85"
mkdir -p "$TEST_DIR85"
cat > "$TEST_DIR85/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR85/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","post_build":"echo $OUTPUT > output_path.txt"}]}
JEOF
$BV build "$TEST_DIR85/manifest.json" >/dev/null 2>/dev/null
if [ -f "$TEST_DIR85/output_path.txt" ]; then
    OUTPUT_PATH=$(cat "$TEST_DIR85/output_path.txt" | tr -d '[:space:]')
    if [ -n "$OUTPUT_PATH" ] && [[ "$OUTPUT_PATH" = /* ]]; then
        pass_test "T85: post_build gets OUTPUT env var (absolute path)"
    else
        fail_test "T85: post_build gets OUTPUT env var" "got '$OUTPUT_PATH'"
    fi
else
    fail_test "T85: post_build gets OUTPUT env var" "output_path.txt not found"
fi

# T86: Hooks affect fingerprint - adding pre_build changes fingerprint
TEST_DIR86="$WORKDIR/t86"
mkdir -p "$TEST_DIR86"
cat > "$TEST_DIR86/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR86/manifest.json" << 'JEOF'
{"store_root":"./store_a","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
OUT86A=$($BV build "$TEST_DIR86/manifest.json" 2>/dev/null)
FP86A=$(json_field_raw "$OUT86A" '["targets"][0]["fingerprint"]')
cat > "$TEST_DIR86/manifest.json" << 'JEOF'
{"store_root":"./store_b","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo hello"}]}
JEOF
OUT86B=$($BV build "$TEST_DIR86/manifest.json" 2>/dev/null)
FP86B=$(json_field_raw "$OUT86B" '["targets"][0]["fingerprint"]')
if [ "$FP86A" != "$FP86B" ]; then
    pass_test "T86: adding pre_build changes fingerprint"
else
    fail_test "T86: adding pre_build changes fingerprint" "same"
fi

# T87: Hooks affect fingerprint - different post_build changes fingerprint
cat > "$TEST_DIR86/manifest.json" << 'JEOF'
{"store_root":"./store_c","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","post_build":"echo foo"}]}
JEOF
OUT87A=$($BV build "$TEST_DIR86/manifest.json" 2>/dev/null)
FP87A=$(json_field_raw "$OUT87A" '["targets"][0]["fingerprint"]')
cat > "$TEST_DIR86/manifest.json" << 'JEOF'
{"store_root":"./store_d","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","post_build":"echo bar"}]}
JEOF
OUT87B=$($BV build "$TEST_DIR86/manifest.json" 2>/dev/null)
FP87B=$(json_field_raw "$OUT87B" '["targets"][0]["fingerprint"]')
if [ "$FP87A" != "$FP87B" ]; then
    pass_test "T87: different post_build strings produce different fingerprints"
else
    fail_test "T87: different post_build strings" "same"
fi

# T88: pre_build failure exits 1 with correct error message
TEST_DIR88="$WORKDIR/t88"
mkdir -p "$TEST_DIR88"
cat > "$TEST_DIR88/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR88/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"exit 42"}]}
JEOF
$BV build "$TEST_DIR88/manifest.json" >/dev/null 2>"$WORKDIR/t88_stderr.txt"
EC88=$?
if [ $EC88 -eq 1 ]; then
    pass_test "T88: pre_build failure exits 1"
else
    fail_test "T88: pre_build failure exits 1" "exit $EC88"
fi
if grep -q "\[hook failed\] prog: pre_build exited with code 42" "$WORKDIR/t88_stderr.txt"; then
    pass_test "T88: pre_build failure stderr message"
else
    fail_test "T88: pre_build failure stderr message" "$(cat $WORKDIR/t88_stderr.txt)"
fi

# T89: post_build failure exits 1 with correct error message
TEST_DIR89="$WORKDIR/t89"
mkdir -p "$TEST_DIR89"
cat > "$TEST_DIR89/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR89/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","post_build":"exit 7"}]}
JEOF
$BV build "$TEST_DIR89/manifest.json" >/dev/null 2>"$WORKDIR/t89_stderr.txt"
EC89=$?
if [ $EC89 -eq 1 ]; then
    pass_test "T89: post_build failure exits 1"
else
    fail_test "T89: post_build failure exits 1" "exit $EC89"
fi
if grep -q "\[hook failed\] prog: post_build exited with code 7" "$WORKDIR/t89_stderr.txt"; then
    pass_test "T89: post_build failure stderr message"
else
    fail_test "T89: post_build failure stderr message" "$(cat $WORKDIR/t89_stderr.txt)"
fi

# T90: Hooks don't run on cache hit
TEST_DIR90="$WORKDIR/t90"
mkdir -p "$TEST_DIR90"
cat > "$TEST_DIR90/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR90/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"touch hook_ran.txt"}]}
JEOF
$BV build "$TEST_DIR90/manifest.json" >/dev/null 2>/dev/null
rm -f "$TEST_DIR90/hook_ran.txt"
# Second build should be cache hit, so hook should NOT run
$BV build "$TEST_DIR90/manifest.json" >/dev/null 2>/dev/null
if [ ! -f "$TEST_DIR90/hook_ran.txt" ]; then
    pass_test "T90: hooks don't run on cache hit"
else
    fail_test "T90: hooks don't run on cache hit" "hook ran"
fi

# T91: Lockfile includes pre_build and post_build fields
TEST_DIR91="$WORKDIR/t91"
mkdir -p "$TEST_DIR91"
cat > "$TEST_DIR91/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR91/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo pre","post_build":"echo post"}]}
JEOF
LOCK91=$($BV lock "$TEST_DIR91/manifest.json" 2>/dev/null)
T91_VALID=$(echo "$LOCK91" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets']['prog']
ok = True
if t.get('pre_build') != 'echo pre': ok = False
if t.get('post_build') != 'echo post': ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T91_VALID" = "true" ]; then
    pass_test "T91: lockfile includes pre_build and post_build fields"
else
    fail_test "T91: lockfile hook fields" "wrong"
fi

# T92: Lockfile has empty hooks when absent in manifest
TEST_DIR92="$WORKDIR/t92"
mkdir -p "$TEST_DIR92"
cat > "$TEST_DIR92/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR92/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
LOCK92=$($BV lock "$TEST_DIR92/manifest.json" 2>/dev/null)
T92_VALID=$(echo "$LOCK92" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets']['prog']
ok = True
if 'pre_build' not in t: ok = False
if 'post_build' not in t: ok = False
if t['pre_build'] != '': ok = False
if t['post_build'] != '': ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T92_VALID" = "true" ]; then
    pass_test "T92: lockfile has empty hook strings when absent in manifest"
else
    fail_test "T92: lockfile empty hook strings" "wrong"
fi

# T93: Check detects hooks_changed
TEST_DIR93="$WORKDIR/t93"
mkdir -p "$TEST_DIR93"
cat > "$TEST_DIR93/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR93/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
LOCK93=$($BV lock "$TEST_DIR93/manifest.json" 2>/dev/null)
echo "$LOCK93" > "$TEST_DIR93/lockfile.json"
# Now add a pre_build hook
cat > "$TEST_DIR93/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo changed"}]}
JEOF
rm -rf "$TEST_DIR93/store"
CHECK93=$($BV check "$TEST_DIR93/manifest.json" --lockfile "$TEST_DIR93/lockfile.json" 2>/dev/null)
CHECK93_VALID=$(echo "$CHECK93" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['all_match'] != False: ok = False
t = d['targets'][0]
if 'hooks_changed' not in t['change_reasons']: ok = False
# Should not have source_changed, compiler_changed, flags_changed, etc.
for r in t['change_reasons']:
    if r not in ('hooks_changed',):
        ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$CHECK93_VALID" = "true" ]; then
    pass_test "T93: check detects hooks_changed"
else
    fail_test "T93: check detects hooks_changed" "wrong"
fi

# T94: hooks_changed is sorted correctly in change_reasons
# hooks_changed should be between flags_changed and source_changed
TEST_DIR94="$WORKDIR/t94"
mkdir -p "$TEST_DIR94"
cat > "$TEST_DIR94/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR94/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
LOCK94=$($BV lock "$TEST_DIR94/manifest.json" 2>/dev/null)
echo "$LOCK94" > "$TEST_DIR94/lockfile.json"
# Change flags AND hooks AND source
cat > "$TEST_DIR94/prog.c" << 'CEOF'
int main() { return 42; }
CEOF
cat > "$TEST_DIR94/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O2"],"output":"prog","pre_build":"echo hi"}]}
JEOF
rm -rf "$TEST_DIR94/store"
CHECK94=$($BV check "$TEST_DIR94/manifest.json" --lockfile "$TEST_DIR94/lockfile.json" 2>/dev/null)
CHECK94_VALID=$(echo "$CHECK94" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets'][0]
ok = True
reasons = t['change_reasons']
if reasons != sorted(reasons): ok = False
if 'flags_changed' not in reasons: ok = False
if 'hooks_changed' not in reasons: ok = False
if 'source_changed' not in reasons: ok = False
# Verify alphabetical: flags_changed < hooks_changed < source_changed
fi = reasons.index('flags_changed')
hi = reasons.index('hooks_changed')
si = reasons.index('source_changed')
if not (fi < hi < si): ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$CHECK94_VALID" = "true" ]; then
    pass_test "T94: hooks_changed sorted correctly among change_reasons"
else
    fail_test "T94: hooks_changed sorting" "wrong"
fi

# T95: lock-diff detects hooks_changed
cat > "$WORKDIR/t95_lf_a.json" << 'LEOF'
{"version":1,"created":"2024-01-01T00:00:00Z","targets":{"prog":{"fingerprint":"aaaa000000000000000000000000000000000000000000000000000000000000","output_hash":"bbbb000000000000000000000000000000000000000000000000000000000000","source_hashes":{"prog.c":"cccc000000000000000000000000000000000000000000000000000000000000"},"dep_fingerprints":{},"env_values":{},"compiler":"gcc","flags":["-O0"],"pre_build":"","post_build":""}}}
LEOF
cat > "$WORKDIR/t95_lf_b.json" << 'LEOF'
{"version":1,"created":"2024-01-02T00:00:00Z","targets":{"prog":{"fingerprint":"dddd000000000000000000000000000000000000000000000000000000000000","output_hash":"eeee000000000000000000000000000000000000000000000000000000000000","source_hashes":{"prog.c":"cccc000000000000000000000000000000000000000000000000000000000000"},"dep_fingerprints":{},"env_values":{},"compiler":"gcc","flags":["-O0"],"pre_build":"echo hello","post_build":""}}}
LEOF
DIFF95=$($BV lock-diff "$WORKDIR/t95_lf_a.json" "$WORKDIR/t95_lf_b.json" 2>/dev/null)
DIFF95_VALID=$(echo "$DIFF95" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if len(d['changed']) != 1: ok = False
c = d['changed'][0]
if 'hooks_changed' not in c['reasons']: ok = False
if 'source_changed' in c['reasons']: ok = False
if 'compiler_changed' in c['reasons']: ok = False
if 'flags_changed' in c['reasons']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$DIFF95_VALID" = "true" ]; then
    pass_test "T95: lock-diff detects hooks_changed"
else
    fail_test "T95: lock-diff hooks_changed" "wrong"
fi

# T96: Inspect includes hooks in fingerprint
TEST_DIR96="$WORKDIR/t96"
mkdir -p "$TEST_DIR96"
cat > "$TEST_DIR96/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR96/manifest_a.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
cat > "$TEST_DIR96/manifest_b.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo hi"}]}
JEOF
OUT96A=$($BV inspect "$TEST_DIR96/manifest_a.json" 2>/dev/null)
OUT96B=$($BV inspect "$TEST_DIR96/manifest_b.json" 2>/dev/null)
FP96A=$(json_field_raw "$OUT96A" '["targets"][0]["fingerprint"]')
FP96B=$(json_field_raw "$OUT96B" '["targets"][0]["fingerprint"]')
if [ "$FP96A" != "$FP96B" ]; then
    pass_test "T96: inspect fingerprint includes hooks"
else
    fail_test "T96: inspect fingerprint includes hooks" "same"
fi

# T97: post_build can modify the artifact (strip-like behavior)
TEST_DIR97="$WORKDIR/t97"
mkdir -p "$TEST_DIR97"
cat > "$TEST_DIR97/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("strip test\n"); return 0; }
CEOF
# Build without post_build
cat > "$TEST_DIR97/manifest.json" << 'JEOF'
{"store_root":"./store_a","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
OUT97A=$($BV build "$TEST_DIR97/manifest.json" 2>/dev/null)
OH97A=$(json_field_raw "$OUT97A" '["targets"][0]["output_hash"]')
# Build with post_build that modifies artifact (strip it)
cat > "$TEST_DIR97/manifest.json" << 'JEOF'
{"store_root":"./store_b","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","post_build":"strip ${OUTPUT}"}]}
JEOF
OUT97B=$($BV build "$TEST_DIR97/manifest.json" 2>/dev/null)
EC97=$?
OH97B=$(json_field_raw "$OUT97B" '["targets"][0]["output_hash"]')
if [ $EC97 -eq 0 ] && [ "$OH97A" != "$OH97B" ]; then
    pass_test "T97: post_build can modify artifact (different output_hash after strip)"
else
    fail_test "T97: post_build modifies artifact" "ec=$EC97 same_hash=$([ \"$OH97A\" = \"$OH97B\" ] && echo yes || echo no)"
fi

# T98: Export command - basic
TEST_DIR98="$WORKDIR/t98"
mkdir -p "$TEST_DIR98"
cat > "$TEST_DIR98/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("export test\n"); return 0; }
CEOF
cat > "$TEST_DIR98/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
EXPORT98=$($BV export "$TEST_DIR98/manifest.json" --output-dir "$TEST_DIR98/export_out" 2>/dev/null)
EC98=$?
if [ $EC98 -eq 0 ]; then
    pass_test "T98: export exits 0"
else
    fail_test "T98: export exits 0" "exit $EC98"
fi

# T99: Export output JSON has correct fields
T99_VALID=$(echo "$EXPORT98" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if 'exported' not in d or d['exported'] != 1: ok = False
if 'total_bytes' not in d or d['total_bytes'] <= 0: ok = False
if 'output_dir' not in d: ok = False
# output_dir should be absolute
if not d['output_dir'].startswith('/'): ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T99_VALID" = "true" ]; then
    pass_test "T99: export JSON output has correct fields"
else
    fail_test "T99: export JSON output" "wrong fields"
fi

# T100: Export creates artifact files and manifest.json
if [ -f "$TEST_DIR98/export_out/prog" ] && [ -f "$TEST_DIR98/export_out/manifest.json" ]; then
    pass_test "T100: export creates artifact and manifest.json"
else
    fail_test "T100: export creates artifact and manifest.json" "files missing"
fi

# T101: Export manifest.json has correct structure
T101_VALID=$(python3 -c "
import json
with open('$TEST_DIR98/export_out/manifest.json') as f:
    d = json.load(f)
ok = True
if 'targets' not in d: ok = False
if 'chain_hash' not in d or len(d['chain_hash']) != 64: ok = False
if len(d['targets']) != 1: ok = False
t = d['targets'][0]
if t['name'] != 'prog': ok = False
if len(t['fingerprint']) != 64: ok = False
if len(t['output_hash']) != 64: ok = False
if t['output_file'] != 'prog': ok = False
# no profile used, so profile should be absent
if 'profile' in d and d['profile'] != '': ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T101_VALID" = "true" ]; then
    pass_test "T101: export manifest.json has correct structure"
else
    fail_test "T101: export manifest.json structure" "wrong"
fi

# T102: Export --output-dir required
$BV export "$TEST_DIR98/manifest.json" >/dev/null 2>"$WORKDIR/t102_stderr.txt"
EC102=$?
if [ $EC102 -eq 1 ] && grep -q "\-\-output-dir is required for export" "$WORKDIR/t102_stderr.txt"; then
    pass_test "T102: export requires --output-dir"
else
    fail_test "T102: export requires --output-dir" "ec=$EC102"
fi

# T103: Export with multiple targets in topo order
TEST_DIR103="$WORKDIR/t103"
mkdir -p "$TEST_DIR103"
cat > "$TEST_DIR103/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR103/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR103/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["a"]}]}
JEOF
EXPORT103=$($BV export "$TEST_DIR103/manifest.json" --output-dir "$TEST_DIR103/export_out" 2>/dev/null)
EC103=$?
T103_VALID=$(echo "$EXPORT103" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['exported'] != 2: ok = False
if d['total_bytes'] <= 0: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ $EC103 -eq 0 ] && [ "$T103_VALID" = "true" ]; then
    pass_test "T103: export multi-target"
else
    fail_test "T103: export multi-target" "ec=$EC103 valid=$T103_VALID"
fi

# T104: Export manifest.json targets in topo order
T104_VALID=$(python3 -c "
import json
with open('$TEST_DIR103/export_out/manifest.json') as f:
    d = json.load(f)
ok = True
names = [t['name'] for t in d['targets']]
# a comes before b (topo order)
if names != ['a', 'b']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T104_VALID" = "true" ]; then
    pass_test "T104: export manifest.json targets in topo order"
else
    fail_test "T104: export manifest.json topo order" "wrong"
fi

# T105: Export with profile sets profile in manifest.json
TEST_DIR105="$WORKDIR/t105"
mkdir -p "$TEST_DIR105"
cat > "$TEST_DIR105/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR105/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"rel":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
EXPORT105=$($BV export "$TEST_DIR105/manifest.json" --profile rel --output-dir "$TEST_DIR105/export_out" 2>/dev/null)
EC105=$?
T105_VALID=$(python3 -c "
import json
with open('$TEST_DIR105/export_out/manifest.json') as f:
    d = json.load(f)
ok = d.get('profile') == 'rel'
print('true' if ok else 'false')
" 2>/dev/null)
if [ $EC105 -eq 0 ] && [ "$T105_VALID" = "true" ]; then
    pass_test "T105: export with --profile sets profile in manifest.json"
else
    fail_test "T105: export profile" "ec=$EC105 valid=$T105_VALID"
fi

# T106: Export chain_hash matches audit chain_hash
TEST_DIR106="$WORKDIR/t106"
mkdir -p "$TEST_DIR106"
cat > "$TEST_DIR106/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR106/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR106/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["a"]}]}
JEOF
# Build first
BUILD106=$($BV build "$TEST_DIR106/manifest.json" 2>/dev/null)
FP106A=$(echo "$BUILD106" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='a']" 2>/dev/null)
FP106B=$(echo "$BUILD106" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='b']" 2>/dev/null)
OH106A=$(echo "$BUILD106" | python3 -c "import sys,json; [print(t['output_hash']) for t in json.load(sys.stdin)['targets'] if t['name']=='a']" 2>/dev/null)
OH106B=$(echo "$BUILD106" | python3 -c "import sys,json; [print(t['output_hash']) for t in json.load(sys.stdin)['targets'] if t['name']=='b']" 2>/dev/null)
cat > "$TEST_DIR106/baseline.json" << BEOF
{"targets":{"a":{"fingerprint":"$FP106A","output_hash":"$OH106A"},"b":{"fingerprint":"$FP106B","output_hash":"$OH106B"}}}
BEOF
AUDIT106=$($BV audit "$TEST_DIR106/manifest.json" --baseline "$TEST_DIR106/baseline.json" 2>/dev/null)
AUDIT_CH106=$(json_field_raw "$AUDIT106" '["chain_hash"]')
# Export
EXPORT106=$($BV export "$TEST_DIR106/manifest.json" --output-dir "$TEST_DIR106/export_out" 2>/dev/null)
EXPORT_CH106=$(python3 -c "
import json
with open('$TEST_DIR106/export_out/manifest.json') as f:
    d = json.load(f)
print(d['chain_hash'])
" 2>/dev/null)
if [ "$AUDIT_CH106" = "$EXPORT_CH106" ]; then
    pass_test "T106: export chain_hash matches audit chain_hash"
else
    fail_test "T106: export chain_hash" "audit=$AUDIT_CH106 export=$EXPORT_CH106"
fi

# T107: Export with --targets flag
EXPORT107=$($BV export "$TEST_DIR103/manifest.json" --targets a --output-dir "$WORKDIR/t107_export" 2>/dev/null)
T107_VALID=$(echo "$EXPORT107" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = d['exported'] == 1
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T107_VALID" = "true" ]; then
    pass_test "T107: export with --targets limits exported targets"
else
    fail_test "T107: export with --targets" "wrong"
fi

# T108: Export creates output directory if it doesn't exist
EXPORT108=$($BV export "$TEST_DIR98/manifest.json" --output-dir "$WORKDIR/t108_new_dir/sub" 2>/dev/null)
EC108=$?
if [ $EC108 -eq 0 ] && [ -d "$WORKDIR/t108_new_dir/sub" ]; then
    pass_test "T108: export creates output directory if missing"
else
    fail_test "T108: export creates dir" "ec=$EC108"
fi

# ============================================================
# R4 Regression Tests (T109-T123) - Verify sizes/fingerprint_stable/chain_hash + Audit partial baselines
# ============================================================

# T109: Verify has cached_size and fresh_size fields > 0
OUT109=$($BV verify "$TEST_DIR10/manifest.json" 2>/dev/null)
T109_SIZES=$(echo "$OUT109" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets'][0]
ok = 'cached_size' in t and 'fresh_size' in t
ok = ok and isinstance(t['cached_size'], int) and isinstance(t['fresh_size'], int)
ok = ok and t['cached_size'] > 0 and t['fresh_size'] > 0
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T109_SIZES" = "true" ]; then
    pass_test "T109: verify has cached_size and fresh_size > 0"
else
    fail_test "T109: verify cached_size/fresh_size" "missing or zero"
fi

# T110: Verify has chain_hash field (64 hex chars)
T110_CH=$(echo "$OUT109" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = 'chain_hash' in d and len(d['chain_hash']) == 64
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T110_CH" = "true" ]; then
    pass_test "T110: verify has chain_hash (64 hex chars)"
else
    fail_test "T110: verify chain_hash" "missing or wrong length"
fi

# T111: Verify has fingerprint_stable field
T111_FPS=$(echo "$OUT109" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = 'fingerprint_stable' in d and isinstance(d['fingerprint_stable'], bool)
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T111_FPS" = "true" ]; then
    pass_test "T111: verify has fingerprint_stable boolean field"
else
    fail_test "T111: verify fingerprint_stable" "missing or wrong type"
fi

# T112: Verify fingerprint_stable is true for deterministic build
T112_FPS=$(json_field_raw "$OUT109" '["fingerprint_stable"]')
if [ "$T112_FPS" = "true" ]; then
    pass_test "T112: verify fingerprint_stable is true for deterministic build"
else
    fail_test "T112: verify fingerprint_stable true" "got $T112_FPS"
fi

# T113: Verify with deps has cached_size/fresh_size and chain_hash
OUT113=$($BV verify "$TEST_DIR4/manifest.json" 2>/dev/null)
T113_CHECK=$(echo "$OUT113" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
for t in d['targets']:
    if 'cached_size' not in t or 'fresh_size' not in t:
        ok = False
    if not isinstance(t.get('cached_size', 0), int) or not isinstance(t.get('fresh_size', 0), int):
        ok = False
    if t.get('cached_size', 0) <= 0 or t.get('fresh_size', 0) <= 0:
        ok = False
if 'chain_hash' not in d or len(d['chain_hash']) != 64:
    ok = False
if 'fingerprint_stable' not in d:
    ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T113_CHECK" = "true" ]; then
    pass_test "T113: verify with deps has cached_size/fresh_size/chain_hash/fingerprint_stable"
else
    fail_test "T113: verify with deps R4 fields" "missing fields"
fi

# T114: Audit extra_in_baseline as object array - baseline has targets not in current manifest
TEST_DIR114="$WORKDIR/t114"
mkdir -p "$TEST_DIR114"
cat > "$TEST_DIR114/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR114/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"}]}
JEOF
BUILD114=$($BV build "$TEST_DIR114/manifest.json" 2>/dev/null)
FP114=$(json_field_raw "$BUILD114" '["targets"][0]["fingerprint"]')
OH114=$(json_field_raw "$BUILD114" '["targets"][0]["output_hash"]')
# Baseline has "a" and "removed_target"
cat > "$TEST_DIR114/baseline.json" << BEOF
{"targets":{"a":{"fingerprint":"$FP114","output_hash":"$OH114"},"removed_target":{"fingerprint":"0000000000000000000000000000000000000000000000000000000000000000","output_hash":"1111111111111111111111111111111111111111111111111111111111111111"}}}
BEOF
AUDIT114=$($BV audit "$TEST_DIR114/manifest.json" --baseline "$TEST_DIR114/baseline.json" 2>/dev/null)
T114_VALID=$(echo "$AUDIT114" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['matches'] != False: ok = False
# extra_in_baseline must be array of objects
eib = d.get('extra_in_baseline', [])
if len(eib) != 1: ok = False
elif not isinstance(eib[0], dict): ok = False
elif eib[0].get('name') != 'removed_target': ok = False
elif 'fingerprint' not in eib[0] or 'output_hash' not in eib[0]: ok = False
elif eib[0]['fingerprint'] != '0000000000000000000000000000000000000000000000000000000000000000': ok = False
elif eib[0]['output_hash'] != '1111111111111111111111111111111111111111111111111111111111111111': ok = False
# extra_in_current must be empty array
eic = d.get('extra_in_current', None)
if eic != []: ok = False
# Only common targets (a) should be in per-target array
names = [t['name'] for t in d['targets']]
if names != ['a']: ok = False
# a should match
if not d['targets'][0]['fingerprint_match']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T114_VALID" = "true" ]; then
    pass_test "T114: audit extra_in_baseline as object array"
else
    fail_test "T114: audit extra_in_baseline objects" "wrong format"
fi

# T115: Audit extra_in_current as object array - current has targets not in baseline
TEST_DIR115="$WORKDIR/t115"
mkdir -p "$TEST_DIR115"
cat > "$TEST_DIR115/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR115/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR115/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out"}]}
JEOF
BUILD115=$($BV build "$TEST_DIR115/manifest.json" 2>/dev/null)
FP115A=$(echo "$BUILD115" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='a']" 2>/dev/null)
OH115A=$(echo "$BUILD115" | python3 -c "import sys,json; [print(t['output_hash']) for t in json.load(sys.stdin)['targets'] if t['name']=='a']" 2>/dev/null)
FP115B=$(echo "$BUILD115" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='b']" 2>/dev/null)
OH115B=$(echo "$BUILD115" | python3 -c "import sys,json; [print(t['output_hash']) for t in json.load(sys.stdin)['targets'] if t['name']=='b']" 2>/dev/null)
# Baseline only has "a"
cat > "$TEST_DIR115/baseline.json" << BEOF
{"targets":{"a":{"fingerprint":"$FP115A","output_hash":"$OH115A"}}}
BEOF
AUDIT115=$($BV audit "$TEST_DIR115/manifest.json" --baseline "$TEST_DIR115/baseline.json" 2>/dev/null)
T115_VALID=$(echo "$AUDIT115" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['matches'] != False: ok = False
# extra_in_baseline must be empty
if d.get('extra_in_baseline') != []: ok = False
# extra_in_current must be array of objects with b's details
eic = d.get('extra_in_current', [])
if len(eic) != 1: ok = False
elif not isinstance(eic[0], dict): ok = False
elif eic[0].get('name') != 'b': ok = False
elif 'fingerprint' not in eic[0] or 'output_hash' not in eic[0]: ok = False
# Only common target (a) in per-target array
names = [t['name'] for t in d['targets']]
if names != ['a']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T115_VALID" = "true" ]; then
    pass_test "T115: audit extra_in_current as object array"
else
    fail_test "T115: audit extra_in_current objects" "wrong format"
fi

# T116: Audit has extra_in_baseline and extra_in_current as empty arrays when all match
T116_VALID=$(echo "$AUDIT61" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if 'extra_in_baseline' not in d: ok = False
elif d['extra_in_baseline'] != []: ok = False
if 'extra_in_current' not in d: ok = False
elif d['extra_in_current'] != []: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T116_VALID" = "true" ]; then
    pass_test "T116: audit has empty extra arrays when all match"
else
    fail_test "T116: audit empty extra arrays" "missing or non-empty"
fi

# T117: Audit extra_in_current objects have correct fingerprint and output_hash values
T117_VALID=$(echo "$AUDIT115" | python3 -c "
import sys, json
d = json.load(sys.stdin)
eic = d.get('extra_in_current', [])
ok = True
if len(eic) != 1: ok = False
else:
    obj = eic[0]
    # fingerprint and output_hash should be 64 hex chars
    if len(obj.get('fingerprint', '')) != 64: ok = False
    if len(obj.get('output_hash', '')) != 64: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T117_VALID" = "true" ]; then
    pass_test "T117: audit extra_in_current objects have valid fingerprint/output_hash"
else
    fail_test "T117: extra_in_current object values" "wrong"
fi

# T118: Audit extra_in_baseline objects have correct values from baseline
T118_VALID=$(echo "$AUDIT114" | python3 -c "
import sys, json
d = json.load(sys.stdin)
eib = d.get('extra_in_baseline', [])
ok = True
if len(eib) != 1: ok = False
else:
    obj = eib[0]
    if obj.get('name') != 'removed_target': ok = False
    if len(obj.get('fingerprint', '')) != 64: ok = False
    if len(obj.get('output_hash', '')) != 64: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T118_VALID" = "true" ]; then
    pass_test "T118: audit extra_in_baseline objects have valid values from baseline"
else
    fail_test "T118: extra_in_baseline object values" "wrong"
fi

# T119: Audit extra_in_baseline sorted alphabetically by name
TEST_DIR119="$WORKDIR/t119"
mkdir -p "$TEST_DIR119"
cat > "$TEST_DIR119/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR119/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"}]}
JEOF
BUILD119=$($BV build "$TEST_DIR119/manifest.json" 2>/dev/null)
FP119=$(json_field_raw "$BUILD119" '["targets"][0]["fingerprint"]')
OH119=$(json_field_raw "$BUILD119" '["targets"][0]["output_hash"]')
# Baseline has "a", "zz_target", "aa_target" (extras should sort: aa_target, zz_target)
cat > "$TEST_DIR119/baseline.json" << BEOF
{"targets":{"a":{"fingerprint":"$FP119","output_hash":"$OH119"},"zz_target":{"fingerprint":"aaaa000000000000000000000000000000000000000000000000000000000000","output_hash":"bbbb000000000000000000000000000000000000000000000000000000000000"},"aa_target":{"fingerprint":"cccc000000000000000000000000000000000000000000000000000000000000","output_hash":"dddd000000000000000000000000000000000000000000000000000000000000"}}}
BEOF
AUDIT119=$($BV audit "$TEST_DIR119/manifest.json" --baseline "$TEST_DIR119/baseline.json" 2>/dev/null)
T119_VALID=$(echo "$AUDIT119" | python3 -c "
import sys, json
d = json.load(sys.stdin)
eib = d.get('extra_in_baseline', [])
ok = True
if len(eib) != 2: ok = False
elif eib[0]['name'] != 'aa_target': ok = False
elif eib[1]['name'] != 'zz_target': ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T119_VALID" = "true" ]; then
    pass_test "T119: audit extra_in_baseline sorted alphabetically"
else
    fail_test "T119: extra_in_baseline sort order" "wrong"
fi

# T120: Verify chain_hash matches audit chain_hash (cross-verification)
OUT120=$($BV verify "$TEST_DIR61/manifest.json" 2>/dev/null)
VER_CH120=$(json_field_raw "$OUT120" '["chain_hash"]')
AUD_CH120=$(json_field_raw "$AUDIT61" '["chain_hash"]')
if [ "$VER_CH120" = "$AUD_CH120" ] && [ ${#VER_CH120} -eq 64 ]; then
    pass_test "T120: verify chain_hash matches audit chain_hash"
else
    fail_test "T120: verify/audit chain_hash match" "v=$VER_CH120 a=$AUD_CH120"
fi

# T121: Audit with both extra_in_baseline and extra_in_current
TEST_DIR121="$WORKDIR/t121"
mkdir -p "$TEST_DIR121"
cat > "$TEST_DIR121/x.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR121/y.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR121/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"x","sources":["x.c"],"compiler":"gcc","flags":["-O0"],"output":"x_out"},{"name":"y","sources":["y.c"],"compiler":"gcc","flags":["-O0"],"output":"y_out"}]}
JEOF
BUILD121=$($BV build "$TEST_DIR121/manifest.json" 2>/dev/null)
FP121X=$(echo "$BUILD121" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='x']" 2>/dev/null)
OH121X=$(echo "$BUILD121" | python3 -c "import sys,json; [print(t['output_hash']) for t in json.load(sys.stdin)['targets'] if t['name']=='x']" 2>/dev/null)
# Baseline has "x" and "old_target" (but not "y")
cat > "$TEST_DIR121/baseline.json" << BEOF
{"targets":{"x":{"fingerprint":"$FP121X","output_hash":"$OH121X"},"old_target":{"fingerprint":"0000000000000000000000000000000000000000000000000000000000000000","output_hash":"1111111111111111111111111111111111111111111111111111111111111111"}}}
BEOF
AUDIT121=$($BV audit "$TEST_DIR121/manifest.json" --baseline "$TEST_DIR121/baseline.json" 2>/dev/null)
T121_VALID=$(echo "$AUDIT121" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['matches'] != False: ok = False
eib = d.get('extra_in_baseline', [])
eic = d.get('extra_in_current', [])
if len(eib) != 1 or eib[0]['name'] != 'old_target': ok = False
if len(eic) != 1 or eic[0]['name'] != 'y': ok = False
# Only x is common
names = [t['name'] for t in d['targets']]
if names != ['x']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T121_VALID" = "true" ]; then
    pass_test "T121: audit with both extra_in_baseline and extra_in_current"
else
    fail_test "T121: audit both extras" "wrong"
fi

# T122: Verify cached_size equals fresh_size for deterministic builds
T122_CHECK=$(echo "$OUT109" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets'][0]
ok = t['cached_size'] == t['fresh_size'] and t['cached_size'] > 0
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T122_CHECK" = "true" ]; then
    pass_test "T122: verify cached_size equals fresh_size for deterministic build"
else
    fail_test "T122: cached_size == fresh_size" "differ"
fi

# T123: Audit chain_hash present with partial baseline
T123_CH=$(json_field_raw "$AUDIT114" '["chain_hash"]')
if [ ${#T123_CH} -eq 64 ]; then
    pass_test "T123: audit chain_hash present even with partial baseline"
else
    fail_test "T123: audit chain_hash with partial baseline" "got ${#T123_CH} chars"
fi

# ============================================================
# R5 Hard Tests (T124-T130) - Discriminating tests for R5 features (renumbered from R5 T91-T97)
# ============================================================

# T124: Diamond dependency --targets closure - exact target sets
# A->B, A->C, B->D, C->D (diamond). --targets A => {A,B,C,D}; --targets B => {B,D}
TEST_DIR124="$WORKDIR/t124"
mkdir -p "$TEST_DIR124"
for name in a b c d; do
cat > "$TEST_DIR124/${name}.c" << CEOF
#include <stdio.h>
int main() { printf("$name\n"); return 0; }
CEOF
done
cat > "$TEST_DIR124/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out","deps":["b","c"]},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["d"]},{"name":"c","sources":["c.c"],"compiler":"gcc","flags":["-O0"],"output":"c_out","deps":["d"]},{"name":"d","sources":["d.c"],"compiler":"gcc","flags":["-O0"],"output":"d_out"}]}
JEOF
# Case 1: --targets a should build all 4 in topo order
OUT124A=$($BV build "$TEST_DIR124/manifest.json" --targets a 2>"$WORKDIR/t124a_stderr.txt")
EC124A=$?
T124A_NAMES=$(echo "$OUT124A" | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [t['name'] for t in d['targets']]
print(','.join(sorted(names)))
" 2>/dev/null)
T124A_COUNT=$(echo "$OUT124A" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(len(d['targets']))
" 2>/dev/null)
if [ $EC124A -eq 0 ] && [ "$T124A_NAMES" = "a,b,c,d" ] && [ "$T124A_COUNT" = "4" ]; then
    pass_test "T124a: --targets a includes full diamond closure {a,b,c,d}"
else
    fail_test "T124a: --targets a diamond closure" "ec=$EC124A names=$T124A_NAMES count=$T124A_COUNT"
fi
# Verify topological order: d must appear before b AND c, b and c before a
T124A_ORDER=$(echo "$OUT124A" | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [t['name'] for t in d['targets']]
idx = {n: i for i, n in enumerate(names)}
ok = idx['d'] < idx['b'] and idx['d'] < idx['c'] and idx['b'] < idx['a'] and idx['c'] < idx['a']
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T124A_ORDER" = "true" ]; then
    pass_test "T124b: --targets a builds in correct topo order (d before b,c before a)"
else
    fail_test "T124b: --targets a topo order" "wrong order"
fi
# Case 2: --targets b should build only {b,d}
rm -rf "$TEST_DIR124/store"
OUT124B=$($BV build "$TEST_DIR124/manifest.json" --targets b 2>"$WORKDIR/t124b_stderr.txt")
EC124B=$?
T124B_NAMES=$(echo "$OUT124B" | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [t['name'] for t in d['targets']]
print(','.join(sorted(names)))
" 2>/dev/null)
T124B_COUNT=$(echo "$OUT124B" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(len(d['targets']))
" 2>/dev/null)
if [ $EC124B -eq 0 ] && [ "$T124B_NAMES" = "b,d" ] && [ "$T124B_COUNT" = "2" ]; then
    pass_test "T124c: --targets b includes only {b,d}, not a or c"
else
    fail_test "T124c: --targets b closure" "ec=$EC124B names=$T124B_NAMES count=$T124B_COUNT"
fi

# T125: Status store_size_bytes matches actual file size sum under objects/
TEST_DIR125="$WORKDIR/t125"
mkdir -p "$TEST_DIR125"
cat > "$TEST_DIR125/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("size test\n"); return 0; }
CEOF
cat > "$TEST_DIR125/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
$BV build "$TEST_DIR125/manifest.json" >/dev/null 2>/dev/null
STATUS125=$($BV status "$TEST_DIR125/manifest.json" 2>/dev/null)
REPORTED_SIZE=$(echo "$STATUS125" | python3 -c "import sys,json; print(json.load(sys.stdin)['store_size_bytes'])" 2>/dev/null)
# Compute actual size same way as Oracle: sum of file sizes (not du -sb which counts blocks)
ACTUAL_SIZE=$(python3 -c "
import os
total = 0
objects_dir = '$TEST_DIR125/store/objects'
for root, dirs, files in os.walk(objects_dir):
    for f in files:
        total += os.path.getsize(os.path.join(root, f))
print(total)
" 2>/dev/null)
if [ -n "$REPORTED_SIZE" ] && [ -n "$ACTUAL_SIZE" ] && [ "$REPORTED_SIZE" = "$ACTUAL_SIZE" ]; then
    pass_test "T125: store_size_bytes matches actual file size sum"
else
    fail_test "T125: store_size_bytes accuracy" "reported=$REPORTED_SIZE actual=$ACTUAL_SIZE"
fi

# T126: Selective check --targets reports correct change_reasons
TEST_DIR126="$WORKDIR/t126"
mkdir -p "$TEST_DIR126"
cat > "$TEST_DIR126/lib.c" << 'CEOF'
int lib_func() { return 1; }
int main() { return lib_func(); }
CEOF
cat > "$TEST_DIR126/app.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR126/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"lib","sources":["lib.c"],"compiler":"gcc","flags":["-O0"],"output":"lib_out"},{"name":"app","sources":["app.c"],"compiler":"gcc","flags":["-O0"],"output":"app_out","deps":["lib"]}]}
JEOF
# Lock the initial state
$BV lock "$TEST_DIR126/manifest.json" > "$TEST_DIR126/lock.json" 2>/dev/null
# Change lib source
cat > "$TEST_DIR126/lib.c" << 'CEOF'
int lib_func() { return 42; }
int main() { return lib_func(); }
CEOF
# Check only --targets lib
CHECK126=$($BV check "$TEST_DIR126/manifest.json" --lockfile "$TEST_DIR126/lock.json" --targets lib 2>/dev/null)
T126_VALID=$(echo "$CHECK126" | python3 -c "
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
if [ "$T126_VALID" = "true" ]; then
    pass_test "T126: selective check --targets reports source_changed for modified target"
else
    fail_test "T126: selective check change_reasons" "got: $CHECK126"
fi

# T127: Multiple constraints on same target - require_profiles AND incompatible_profiles
TEST_DIR127="$WORKDIR/t127"
mkdir -p "$TEST_DIR127"
cat > "$TEST_DIR127/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR127/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"release":{"flags_append":["-O2"]},"debug":{"flags_append":["-g"]},"fast":{"flags_append":["-O3"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","constraints":{"require_profiles":["release","fast"],"incompatible_profiles":["debug"]}}]}
JEOF
# Case 1: profile=release satisfies require, not in incompatible -> should PASS
OUT127A=$($BV build "$TEST_DIR127/manifest.json" --profile release 2>/dev/null)
EC127A=$?
if [ $EC127A -eq 0 ]; then
    pass_test "T127a: dual constraints - release satisfies require and not in incompatible"
else
    fail_test "T127a: dual constraints release" "exit $EC127A"
fi
# Case 2: profile=debug is NOT in require_profiles -> should FAIL with require error
$BV build "$TEST_DIR127/manifest.json" --profile debug >/dev/null 2>"$WORKDIR/t127b_stderr.txt"
EC127B=$?
if [ $EC127B -eq 1 ] && grep -q "target 'prog' requires profile:" "$WORKDIR/t127b_stderr.txt"; then
    pass_test "T127b: dual constraints - debug fails require_profiles check (checked before incompatible)"
else
    fail_test "T127b: dual constraints debug fails require" "ec=$EC127B stderr=$(cat $WORKDIR/t127b_stderr.txt)"
fi
# Case 3: no profile at all -> should FAIL require
$BV build "$TEST_DIR127/manifest.json" >/dev/null 2>"$WORKDIR/t127c_stderr.txt"
EC127C=$?
if [ $EC127C -eq 1 ] && grep -q "target 'prog' requires profile:" "$WORKDIR/t127c_stderr.txt"; then
    pass_test "T127c: dual constraints - no profile fails require_profiles"
else
    fail_test "T127c: dual constraints no profile" "ec=$EC127C"
fi

# T128: Status with no store directory - all uncached, stale_entries=0, store_size_bytes=0
TEST_DIR128="$WORKDIR/t128"
mkdir -p "$TEST_DIR128"
cat > "$TEST_DIR128/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR128/manifest.json" << 'JEOF'
{"store_root":"./nonexistent_store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
# Ensure the store directory does NOT exist
rm -rf "$TEST_DIR128/nonexistent_store"
STATUS128=$($BV status "$TEST_DIR128/manifest.json" 2>/dev/null)
EC128=$?
T128_VALID=$(echo "$STATUS128" | python3 -c "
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
if [ $EC128 -eq 0 ] && [ "$T128_VALID" = "true" ]; then
    pass_test "T128: status with no store: uncached, stale_entries=0, store_size_bytes=0"
else
    fail_test "T128: status no store" "ec=$EC128 output=$STATUS128"
fi

# T129: Constraint error message specificity - exact format check
TEST_DIR129="$WORKDIR/t129"
mkdir -p "$TEST_DIR129"
cat > "$TEST_DIR129/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR129/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"debug":{"flags_append":["-g"]}},"targets":[{"name":"myapp","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","constraints":{"require_profiles":["release","staging"]}}]}
JEOF
# Build without profile - check exact error format
$BV build "$TEST_DIR129/manifest.json" >/dev/null 2>"$WORKDIR/t129a_stderr.txt"
EC129A=$?
# Exact format: "error: target '<name>' requires profile: <profile1>, <profile2>"
if [ $EC129A -eq 1 ] && grep -q "error: target 'myapp' requires profile: release, staging" "$WORKDIR/t129a_stderr.txt"; then
    pass_test "T129a: require_profiles error has exact format with target name and profile list"
else
    fail_test "T129a: require_profiles exact error format" "ec=$EC129A stderr=$(cat $WORKDIR/t129a_stderr.txt)"
fi
# Now test incompatible error format
cat > "$TEST_DIR129/manifest2.json" << 'JEOF'
{"store_root":"./store","profiles":{"debug":{"flags_append":["-g"]}},"targets":[{"name":"myapp","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","constraints":{"incompatible_profiles":["debug"]}}]}
JEOF
$BV build "$TEST_DIR129/manifest2.json" --profile debug >/dev/null 2>"$WORKDIR/t129b_stderr.txt"
EC129B=$?
# Exact format: "error: target '<name>' incompatible with profile: '<profile_name>'"
if [ $EC129B -eq 1 ] && grep -q "error: target 'myapp' incompatible with profile: 'debug'" "$WORKDIR/t129b_stderr.txt"; then
    pass_test "T129b: incompatible_profiles error has exact format with quoted profile name"
else
    fail_test "T129b: incompatible_profiles exact error format" "ec=$EC129B stderr=$(cat $WORKDIR/t129b_stderr.txt)"
fi

# T130: Lock with --targets produces lockfile with only selected targets
TEST_DIR130="$WORKDIR/t130"
mkdir -p "$TEST_DIR130"
cat > "$TEST_DIR130/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR130/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR130/c.c" << 'CEOF'
int main() { return 2; }
CEOF
cat > "$TEST_DIR130/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["a"]},{"name":"c","sources":["c.c"],"compiler":"gcc","flags":["-O0"],"output":"c_out"}]}
JEOF
# Lock only target b (should include a as transitive dep)
LOCK130=$($BV lock "$TEST_DIR130/manifest.json" --targets b 2>/dev/null)
EC130=$?
T130_VALID=$(echo "$LOCK130" | python3 -c "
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
if [ $EC130 -eq 0 ] && [ "$T130_VALID" = "true" ]; then
    pass_test "T130: lock --targets b produces lockfile with only {a,b}, excludes c"
else
    fail_test "T130: lock --targets selective" "ec=$EC130 output=$LOCK130"
fi

# ============================================================
# R6 Hardened Tests (T131-T142) - Hook/Export/Audit edge cases
# ============================================================

# T131: Export total_bytes matches actual sum of exported file sizes
TEST_DIR131="$WORKDIR/t131"
mkdir -p "$TEST_DIR131"
cat > "$TEST_DIR131/a.c" << 'CEOF'
#include <stdio.h>
int main() { printf("aaa\n"); return 0; }
CEOF
cat > "$TEST_DIR131/b.c" << 'CEOF'
#include <stdio.h>
int main() { printf("bbb\n"); return 0; }
CEOF
cat > "$TEST_DIR131/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["a"]}]}
JEOF
EXPORT131=$($BV export "$TEST_DIR131/manifest.json" --output-dir "$TEST_DIR131/exp" 2>/dev/null)
EC131=$?
T131_VALID=$(echo "$EXPORT131" | python3 -c "
import sys, json, os
d = json.load(sys.stdin)
total = d['total_bytes']
# Compute actual sum of exported artifacts (NOT manifest.json)
actual = 0
exp_dir = '$TEST_DIR131/exp'
for name in ['a_out', 'b_out']:
    fp = os.path.join(exp_dir, name)
    if os.path.exists(fp):
        actual += os.path.getsize(fp)
ok = total == actual and total > 0
print('true' if ok else 'false')
" 2>/dev/null)
if [ $EC131 -eq 0 ] && [ "$T131_VALID" = "true" ]; then
    pass_test "T131: export total_bytes matches actual sum of exported file sizes"
else
    fail_test "T131: export total_bytes accuracy" "ec=$EC131 valid=$T131_VALID"
fi

# T132: Export with post_build hook - exported artifact reflects post_build modification
TEST_DIR132="$WORKDIR/t132"
mkdir -p "$TEST_DIR132"
cat > "$TEST_DIR132/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("hook export test\n"); return 0; }
CEOF
cat > "$TEST_DIR132/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","post_build":"strip ${OUTPUT}"}]}
JEOF
# Build first to populate cache with stripped artifact
BUILD132=$($BV build "$TEST_DIR132/manifest.json" 2>/dev/null)
OH132=$(json_field_raw "$BUILD132" '["targets"][0]["output_hash"]')
# Now export
EXPORT132=$($BV export "$TEST_DIR132/manifest.json" --output-dir "$TEST_DIR132/exp" 2>/dev/null)
# Hash the exported file
EXPORT_HASH132=$(sha256sum "$TEST_DIR132/exp/prog" 2>/dev/null | awk '{print $1}')
if [ "$EXPORT_HASH132" = "$OH132" ]; then
    pass_test "T132: export artifact reflects post_build modification (hash matches output_hash)"
else
    fail_test "T132: export with post_build" "export_hash=$EXPORT_HASH132 output_hash=$OH132"
fi

# T133: Hook working directory is manifest directory (pre_build creates file relative to manifest)
TEST_DIR133="$WORKDIR/t133"
mkdir -p "$TEST_DIR133/sub"
cat > "$TEST_DIR133/sub/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR133/sub/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo hookdir > hook_cwd_marker.txt"}]}
JEOF
$BV build "$TEST_DIR133/sub/manifest.json" >/dev/null 2>/dev/null
# Marker file should be in manifest's directory (sub/), not cwd
if [ -f "$TEST_DIR133/sub/hook_cwd_marker.txt" ]; then
    pass_test "T133: hook working directory is manifest directory"
else
    fail_test "T133: hook working directory" "marker not in manifest dir"
fi

# T134: Verify with hooks - hooks run during fresh rebuild (marker file recreated after clear)
TEST_DIR134="$WORKDIR/t134"
mkdir -p "$TEST_DIR134"
cat > "$TEST_DIR134/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR134/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo verify_hook_ran >> hook_verify_log.txt"}]}
JEOF
# Build first (hook runs once)
$BV build "$TEST_DIR134/manifest.json" >/dev/null 2>/dev/null
# Remove the log to track verify's fresh build
rm -f "$TEST_DIR134/hook_verify_log.txt"
# Verify: cache hit (no hook) then clean rebuild (hook should run)
$BV verify "$TEST_DIR134/manifest.json" >/dev/null 2>/dev/null
if [ -f "$TEST_DIR134/hook_verify_log.txt" ]; then
    pass_test "T134: verify fresh rebuild runs hooks"
else
    fail_test "T134: verify fresh rebuild hooks" "hook log not found"
fi

# T135a/b: Audit extra_in_current sorted alphabetically (multiple extras)
TEST_DIR135="$WORKDIR/t135"
mkdir -p "$TEST_DIR135"
cat > "$TEST_DIR135/m.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR135/z.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR135/a.c" << 'CEOF'
int main() { return 2; }
CEOF
cat > "$TEST_DIR135/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"common","sources":["m.c"],"compiler":"gcc","flags":["-O0"],"output":"m_out"},{"name":"zz_new","sources":["z.c"],"compiler":"gcc","flags":["-O0"],"output":"z_out"},{"name":"aa_new","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"}]}
JEOF
BUILD135=$($BV build "$TEST_DIR135/manifest.json" 2>/dev/null)
FP135=$(echo "$BUILD135" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='common']" 2>/dev/null)
OH135=$(echo "$BUILD135" | python3 -c "import sys,json; [print(t['output_hash']) for t in json.load(sys.stdin)['targets'] if t['name']=='common']" 2>/dev/null)
# Baseline only has "common"
cat > "$TEST_DIR135/baseline.json" << BEOF
{"targets":{"common":{"fingerprint":"$FP135","output_hash":"$OH135"}}}
BEOF
AUDIT135=$($BV audit "$TEST_DIR135/manifest.json" --baseline "$TEST_DIR135/baseline.json" 2>/dev/null)
T135A_VALID=$(echo "$AUDIT135" | python3 -c "
import sys, json
d = json.load(sys.stdin)
eic = d.get('extra_in_current', [])
ok = True
if len(eic) != 2: ok = False
elif eic[0]['name'] != 'aa_new': ok = False
elif eic[1]['name'] != 'zz_new': ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T135A_VALID" = "true" ]; then
    pass_test "T135a: audit extra_in_current sorted alphabetically"
else
    fail_test "T135a: extra_in_current sort" "wrong order"
fi
# T135b: Verify extra_in_current objects have all required fields
T135B_VALID=$(echo "$AUDIT135" | python3 -c "
import sys, json
d = json.load(sys.stdin)
eic = d.get('extra_in_current', [])
ok = True
for obj in eic:
    if not isinstance(obj, dict): ok = False; break
    if set(obj.keys()) != {'name', 'fingerprint', 'output_hash'}: ok = False; break
    if len(obj['fingerprint']) != 64: ok = False; break
    if len(obj['output_hash']) != 64: ok = False; break
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T135B_VALID" = "true" ]; then
    pass_test "T135b: extra_in_current objects have exactly {name, fingerprint, output_hash}"
else
    fail_test "T135b: extra_in_current object fields" "wrong"
fi

# T136: Export manifest.json targets have exactly the right fields
TEST_DIR136="$WORKDIR/t136"
mkdir -p "$TEST_DIR136"
cat > "$TEST_DIR136/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR136/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
$BV export "$TEST_DIR136/manifest.json" --output-dir "$TEST_DIR136/exp" >/dev/null 2>/dev/null
T136_VALID=$(python3 -c "
import json
with open('$TEST_DIR136/exp/manifest.json') as f:
    d = json.load(f)
ok = True
# Top-level keys must include targets and chain_hash
if 'targets' not in d or 'chain_hash' not in d: ok = False
t = d['targets'][0]
# Each target must have exactly: name, fingerprint, output_hash, output_file
required = {'name', 'fingerprint', 'output_hash', 'output_file'}
if set(t.keys()) != required: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T136_VALID" = "true" ]; then
    pass_test "T136: export manifest target has exactly {name, fingerprint, output_hash, output_file}"
else
    fail_test "T136: export manifest target fields" "wrong"
fi

# T137: Export overwrites existing artifact files in output dir
TEST_DIR137="$WORKDIR/t137"
mkdir -p "$TEST_DIR137/exp"
cat > "$TEST_DIR137/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR137/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
# Place a dummy file at the export destination
echo "STALE_DATA" > "$TEST_DIR137/exp/prog"
echo '{"old":"data"}' > "$TEST_DIR137/exp/manifest.json"
$BV export "$TEST_DIR137/manifest.json" --output-dir "$TEST_DIR137/exp" >/dev/null 2>/dev/null
EC137=$?
# The "prog" file should no longer contain "STALE_DATA"
if [ $EC137 -eq 0 ] && ! grep -q "STALE_DATA" "$TEST_DIR137/exp/prog" 2>/dev/null; then
    pass_test "T137: export overwrites existing files in output dir"
else
    fail_test "T137: export overwrite" "ec=$EC137"
fi

# T138: Pre_build failure prevents artifact from being stored
TEST_DIR138="$WORKDIR/t138"
mkdir -p "$TEST_DIR138"
cat > "$TEST_DIR138/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR138/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"exit 1"}]}
JEOF
$BV build "$TEST_DIR138/manifest.json" >/dev/null 2>/dev/null
EC138=$?
# Store should be empty or not contain the artifact
STORE_COUNT138=$(find "$TEST_DIR138/store/objects" -type f 2>/dev/null | wc -l)
if [ $EC138 -eq 1 ] && [ "$STORE_COUNT138" = "0" ]; then
    pass_test "T138: pre_build failure prevents artifact storage"
else
    fail_test "T138: pre_build failure no artifact" "ec=$EC138 files=$STORE_COUNT138"
fi

# T139: Check with hooks_changed ONLY (no other change reasons) - verify isolation
TEST_DIR139="$WORKDIR/t139"
mkdir -p "$TEST_DIR139"
cat > "$TEST_DIR139/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR139/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","post_build":"echo first"}]}
JEOF
LOCK139=$($BV lock "$TEST_DIR139/manifest.json" 2>/dev/null)
echo "$LOCK139" > "$TEST_DIR139/lockfile.json"
# Change ONLY the post_build hook
cat > "$TEST_DIR139/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","post_build":"echo second"}]}
JEOF
rm -rf "$TEST_DIR139/store"
CHECK139=$($BV check "$TEST_DIR139/manifest.json" --lockfile "$TEST_DIR139/lockfile.json" 2>/dev/null)
T139_VALID=$(echo "$CHECK139" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets'][0]
ok = True
if t['change_reasons'] != ['hooks_changed']: ok = False
if t['fingerprint_match'] != False: ok = False
if d['all_match'] != False: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T139_VALID" = "true" ]; then
    pass_test "T139: check with only post_build change reports exactly ['hooks_changed']"
else
    fail_test "T139: hooks_changed isolation" "got: $(echo $CHECK139 | python3 -c 'import sys,json; print(json.load(sys.stdin)["targets"][0].get("change_reasons","?"))' 2>/dev/null)"
fi

# T140: Export with --targets selective exports only closure, manifest reflects subset
TEST_DIR140="$WORKDIR/t140"
mkdir -p "$TEST_DIR140"
cat > "$TEST_DIR140/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR140/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR140/c.c" << 'CEOF'
int main() { return 2; }
CEOF
cat > "$TEST_DIR140/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["a"]},{"name":"c","sources":["c.c"],"compiler":"gcc","flags":["-O0"],"output":"c_out"}]}
JEOF
EXPORT140=$($BV export "$TEST_DIR140/manifest.json" --targets b --output-dir "$TEST_DIR140/exp" 2>/dev/null)
EC140=$?
# Should export only a and b (not c)
T140A_VALID=$(echo "$EXPORT140" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = d['exported'] == 2
print('true' if ok else 'false')
" 2>/dev/null)
if [ $EC140 -eq 0 ] && [ "$T140A_VALID" = "true" ]; then
    pass_test "T140a: export --targets b exports 2 targets (a+b closure)"
else
    fail_test "T140a: export --targets closure" "ec=$EC140 valid=$T140A_VALID"
fi
# Verify manifest.json has only a and b
T140B_VALID=$(python3 -c "
import json
with open('$TEST_DIR140/exp/manifest.json') as f:
    d = json.load(f)
names = [t['name'] for t in d['targets']]
ok = names == ['a', 'b']  # topo order
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T140B_VALID" = "true" ]; then
    pass_test "T140b: export manifest.json contains only closure targets in topo order"
else
    fail_test "T140b: export manifest targets" "wrong"
fi
# Verify c_out file was NOT exported
if [ ! -f "$TEST_DIR140/exp/c_out" ]; then
    pass_test "T140c: export --targets b does not export c_out file"
else
    fail_test "T140c: export extra file" "c_out exists"
fi

# T141: Adding both pre_build and post_build produces a different fingerprint than either alone
TEST_DIR141="$WORKDIR/t141"
mkdir -p "$TEST_DIR141"
cat > "$TEST_DIR141/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR141/m_none.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
cat > "$TEST_DIR141/m_pre.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo PRE"}]}
JEOF
cat > "$TEST_DIR141/m_both.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo PRE","post_build":"echo POST"}]}
JEOF
FP141_NONE=$(json_field_raw "$($BV inspect "$TEST_DIR141/m_none.json" 2>/dev/null)" '["targets"][0]["fingerprint"]')
FP141_PRE=$(json_field_raw "$($BV inspect "$TEST_DIR141/m_pre.json" 2>/dev/null)" '["targets"][0]["fingerprint"]')
FP141_BOTH=$(json_field_raw "$($BV inspect "$TEST_DIR141/m_both.json" 2>/dev/null)" '["targets"][0]["fingerprint"]')
T141_OK="true"
# no hooks vs pre_build only should differ
if [ "$FP141_NONE" = "$FP141_PRE" ]; then T141_OK="false"; fi
# pre_build only vs both hooks should differ (post_build adds data to hash)
if [ "$FP141_PRE" = "$FP141_BOTH" ]; then T141_OK="false"; fi
# no hooks vs both should differ
if [ "$FP141_NONE" = "$FP141_BOTH" ]; then T141_OK="false"; fi
if [ "$T141_OK" = "true" ]; then
    pass_test "T141: fingerprints differ for no-hooks vs pre_build vs both-hooks"
else
    fail_test "T141: hook fingerprint combinations" "none=$FP141_NONE pre=$FP141_PRE both=$FP141_BOTH"
fi

# T142: Export chain_hash for selective targets uses only the selected closure
TEST_DIR142="$WORKDIR/t142"
mkdir -p "$TEST_DIR142"
cat > "$TEST_DIR142/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR142/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR142/c.c" << 'CEOF'
int main() { return 2; }
CEOF
cat > "$TEST_DIR142/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["a"]},{"name":"c","sources":["c.c"],"compiler":"gcc","flags":["-O0"],"output":"c_out"}]}
JEOF
# Export all targets
EXPORT142_ALL=$($BV export "$TEST_DIR142/manifest.json" --output-dir "$TEST_DIR142/exp_all" 2>/dev/null)
CH142_ALL=$(python3 -c "import json; print(json.load(open('$TEST_DIR142/exp_all/manifest.json'))['chain_hash'])" 2>/dev/null)
# Export only target b (closure: a+b)
EXPORT142_B=$($BV export "$TEST_DIR142/manifest.json" --targets b --output-dir "$TEST_DIR142/exp_b" 2>/dev/null)
CH142_B=$(python3 -c "import json; print(json.load(open('$TEST_DIR142/exp_b/manifest.json'))['chain_hash'])" 2>/dev/null)
# Chain hashes should differ because they cover different target sets
if [ ${#CH142_ALL} -eq 64 ] && [ ${#CH142_B} -eq 64 ] && [ "$CH142_ALL" != "$CH142_B" ]; then
    pass_test "T142: export chain_hash differs for different target selections"
else
    fail_test "T142: export selective chain_hash" "all=$CH142_ALL b=$CH142_B"
fi

# ============================================================
# R6 Extra Hard Tests (T143-T152) - Subtle implementation gotchas
# ============================================================

# T143: Hook stdout must NOT corrupt buildvault JSON stdout
# Hooks that produce stdout should NOT appear in buildvault's JSON output
TEST_DIR143="$WORKDIR/t143"
mkdir -p "$TEST_DIR143"
cat > "$TEST_DIR143/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR143/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo HOOK_NOISE_PRE","post_build":"echo HOOK_NOISE_POST"}]}
JEOF
OUT143=$($BV build "$TEST_DIR143/manifest.json" 2>/dev/null)
EC143=$?
# The stdout must be valid JSON and must NOT contain hook output
T143_VALID=$(echo "$OUT143" | python3 -c "
import sys, json
raw = sys.stdin.read()
if 'HOOK_NOISE' in raw:
    print('false')
else:
    try:
        d = json.loads(raw)
        print('true' if 'targets' in d else 'false')
    except:
        print('false')
" 2>/dev/null)
if [ $EC143 -eq 0 ] && [ "$T143_VALID" = "true" ]; then
    pass_test "T143: hook stdout does not corrupt buildvault JSON output"
else
    fail_test "T143: hook stdout isolation" "ec=$EC143 valid=$T143_VALID"
fi

# T144: Export exported count matches actual number of artifact files in export dir
TEST_DIR144="$WORKDIR/t144"
mkdir -p "$TEST_DIR144"
cat > "$TEST_DIR144/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR144/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR144/c.c" << 'CEOF'
int main() { return 2; }
CEOF
cat > "$TEST_DIR144/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_bin"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_bin","deps":["a"]},{"name":"c","sources":["c.c"],"compiler":"gcc","flags":["-O0"],"output":"c_bin"}]}
JEOF
EXPORT144=$($BV export "$TEST_DIR144/manifest.json" --output-dir "$TEST_DIR144/exp" 2>/dev/null)
EC144=$?
T144_VALID=$(echo "$EXPORT144" | python3 -c "
import sys, json, os
d = json.load(sys.stdin)
ok = True
exp_dir = '$TEST_DIR144/exp'
# exported count should be 3
if d['exported'] != 3: ok = False
# There should be exactly 3 artifact files + 1 manifest.json = 4 files total
files = [f for f in os.listdir(exp_dir) if f != 'manifest.json']
if len(files) != 3: ok = False
# Each artifact should exist
for name in ['a_bin', 'b_bin', 'c_bin']:
    if not os.path.isfile(os.path.join(exp_dir, name)): ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ $EC144 -eq 0 ] && [ "$T144_VALID" = "true" ]; then
    pass_test "T144: export creates exactly 3 artifact files + manifest.json"
else
    fail_test "T144: export file count" "ec=$EC144 valid=$T144_VALID"
fi

# T145: pre_build does NOT receive OUTPUT env var (only post_build does)
TEST_DIR145="$WORKDIR/t145"
mkdir -p "$TEST_DIR145"
cat > "$TEST_DIR145/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR145/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo \"PRE_OUTPUT=${OUTPUT}\" > pre_env_check.txt","post_build":"echo \"POST_OUTPUT=${OUTPUT}\" > post_env_check.txt"}]}
JEOF
$BV build "$TEST_DIR145/manifest.json" >/dev/null 2>/dev/null
# post_build should have OUTPUT set to an absolute path
POST_CHECK=$(cat "$TEST_DIR145/post_env_check.txt" 2>/dev/null)
POST_HAS_PATH=$(echo "$POST_CHECK" | grep -c "POST_OUTPUT=/")
# pre_build should have OUTPUT empty (not set by buildvault)
PRE_CHECK=$(cat "$TEST_DIR145/pre_env_check.txt" 2>/dev/null)
PRE_OUTPUT_VAL=$(echo "$PRE_CHECK" | sed 's/PRE_OUTPUT=//')
if [ "$POST_HAS_PATH" = "1" ] && [ -z "$PRE_OUTPUT_VAL" ]; then
    pass_test "T145: pre_build has no OUTPUT env, post_build has absolute OUTPUT path"
else
    fail_test "T145: hook OUTPUT env" "pre='$PRE_CHECK' post='$POST_CHECK'"
fi

# T146: post_build failure prevents artifact from being stored (even though compilation succeeded)
TEST_DIR146="$WORKDIR/t146"
mkdir -p "$TEST_DIR146"
cat > "$TEST_DIR146/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR146/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","post_build":"exit 3"}]}
JEOF
$BV build "$TEST_DIR146/manifest.json" >/dev/null 2>"$WORKDIR/t146_stderr.txt"
EC146=$?
STORE_COUNT146=$(find "$TEST_DIR146/store/objects" -type f 2>/dev/null | wc -l)
if [ $EC146 -eq 1 ] && [ "$STORE_COUNT146" = "0" ]; then
    pass_test "T146a: post_build failure prevents artifact storage"
else
    fail_test "T146a: post_build failure no store" "ec=$EC146 files=$STORE_COUNT146"
fi
# Also verify the error message format
if grep -q "\[hook failed\] prog: post_build exited with code 3" "$WORKDIR/t146_stderr.txt"; then
    pass_test "T146b: post_build failure error message has correct exit code"
else
    fail_test "T146b: post_build error msg" "$(cat $WORKDIR/t146_stderr.txt)"
fi

# T147: GC after hook change correctly identifies stale entries
TEST_DIR147="$WORKDIR/t147"
mkdir -p "$TEST_DIR147"
cat > "$TEST_DIR147/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
# Build without hooks
cat > "$TEST_DIR147/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
$BV build "$TEST_DIR147/manifest.json" >/dev/null 2>/dev/null
# Now change to have a hook (different fingerprint)
cat > "$TEST_DIR147/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo hook"}]}
JEOF
$BV build "$TEST_DIR147/manifest.json" >/dev/null 2>/dev/null
# Store should now have 2 artifacts (old no-hook + new with-hook)
# GC should remove the old one
GC147=$($BV gc --manifest "$TEST_DIR147/manifest.json" "$TEST_DIR147/store" 2>/dev/null)
T147_VALID=$(echo "$GC147" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = d.get('removed', 0) == 1 and d.get('retained', 0) == 1
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T147_VALID" = "true" ]; then
    pass_test "T147: gc removes stale entry after hook change"
else
    fail_test "T147: gc after hook change" "got: $GC147"
fi

# T148: Status fingerprint includes hooks (matches build fingerprint)
TEST_DIR148="$WORKDIR/t148"
mkdir -p "$TEST_DIR148"
cat > "$TEST_DIR148/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR148/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo status_test"}]}
JEOF
BUILD148=$($BV build "$TEST_DIR148/manifest.json" 2>/dev/null)
FP_BUILD148=$(json_field_raw "$BUILD148" '["targets"][0]["fingerprint"]')
STATUS148=$($BV status "$TEST_DIR148/manifest.json" 2>/dev/null)
FP_STATUS148=$(echo "$STATUS148" | python3 -c "import sys,json; print(json.load(sys.stdin)['targets'][0]['fingerprint'])" 2>/dev/null)
if [ "$FP_BUILD148" = "$FP_STATUS148" ] && [ ${#FP_BUILD148} -eq 64 ]; then
    pass_test "T148: status fingerprint matches build fingerprint with hooks"
else
    fail_test "T148: status/build fingerprint match" "build=$FP_BUILD148 status=$FP_STATUS148"
fi

# T149: Lock-diff detects hooks_changed alongside source_changed (combined, sorted)
cat > "$WORKDIR/t149_lf_a.json" << 'LEOF'
{"version":1,"created":"2024-01-01T00:00:00Z","targets":{"prog":{"fingerprint":"aaaa000000000000000000000000000000000000000000000000000000000000","output_hash":"bbbb000000000000000000000000000000000000000000000000000000000000","source_hashes":{"prog.c":"cccc000000000000000000000000000000000000000000000000000000000000"},"dep_fingerprints":{},"env_values":{},"compiler":"gcc","flags":["-O0"],"pre_build":"","post_build":""}}}
LEOF
cat > "$WORKDIR/t149_lf_b.json" << 'LEOF'
{"version":1,"created":"2024-01-02T00:00:00Z","targets":{"prog":{"fingerprint":"dddd000000000000000000000000000000000000000000000000000000000000","output_hash":"eeee000000000000000000000000000000000000000000000000000000000000","source_hashes":{"prog.c":"ffff000000000000000000000000000000000000000000000000000000000000"},"dep_fingerprints":{},"env_values":{},"compiler":"gcc","flags":["-O0"],"pre_build":"echo new","post_build":""}}}
LEOF
DIFF149=$($BV lock-diff "$WORKDIR/t149_lf_a.json" "$WORKDIR/t149_lf_b.json" 2>/dev/null)
T149_VALID=$(echo "$DIFF149" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
c = d['changed'][0]
reasons = c['reasons']
# Must have both and be sorted alphabetically
if reasons != ['hooks_changed', 'source_changed']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T149_VALID" = "true" ]; then
    pass_test "T149: lock-diff reports hooks_changed + source_changed sorted alphabetically"
else
    fail_test "T149: lock-diff combined reasons" "got: $DIFF149"
fi

# T150: Export with hooks - chain_hash is computed from fingerprints that include hooks
TEST_DIR150="$WORKDIR/t150"
mkdir -p "$TEST_DIR150"
cat > "$TEST_DIR150/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
# Export without hooks
cat > "$TEST_DIR150/manifest_nohook.json" << 'JEOF'
{"store_root":"./store_a","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
$BV export "$TEST_DIR150/manifest_nohook.json" --output-dir "$TEST_DIR150/exp_nohook" >/dev/null 2>/dev/null
# Export with hooks
cat > "$TEST_DIR150/manifest_hook.json" << 'JEOF'
{"store_root":"./store_b","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo marker"}]}
JEOF
$BV export "$TEST_DIR150/manifest_hook.json" --output-dir "$TEST_DIR150/exp_hook" >/dev/null 2>/dev/null
CH150_NOHOOK=$(python3 -c "import json; print(json.load(open('$TEST_DIR150/exp_nohook/manifest.json'))['chain_hash'])" 2>/dev/null)
CH150_HOOK=$(python3 -c "import json; print(json.load(open('$TEST_DIR150/exp_hook/manifest.json'))['chain_hash'])" 2>/dev/null)
if [ ${#CH150_NOHOOK} -eq 64 ] && [ ${#CH150_HOOK} -eq 64 ] && [ "$CH150_NOHOOK" != "$CH150_HOOK" ]; then
    pass_test "T150: export chain_hash differs when hooks are added"
else
    fail_test "T150: export chain_hash with hooks" "nohook=$CH150_NOHOOK hook=$CH150_HOOK"
fi

# T151: Inspect build_order correct with hooks (hooks don't affect topo sort)
TEST_DIR151="$WORKDIR/t151"
mkdir -p "$TEST_DIR151"
cat > "$TEST_DIR151/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR151/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR151/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out","pre_build":"echo a_pre"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["a"],"post_build":"echo b_post"}]}
JEOF
INSPECT151=$($BV inspect "$TEST_DIR151/manifest.json" 2>/dev/null)
T151_VALID=$(echo "$INSPECT151" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
# build_order should be [a, b] (a has no deps, b depends on a)
if d['build_order'] != ['a', 'b']: ok = False
# Both targets should have 64-char fingerprints
for t in d['targets']:
    if len(t['fingerprint']) != 64: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T151_VALID" = "true" ]; then
    pass_test "T151: inspect build_order and fingerprints correct with hooks"
else
    fail_test "T151: inspect with hooks" "got: $INSPECT151"
fi

# T152: Verify with hooked target - output_hash reflects post_build modification
TEST_DIR152="$WORKDIR/t152"
mkdir -p "$TEST_DIR152"
cat > "$TEST_DIR152/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("verify hook test\n"); return 0; }
CEOF
cat > "$TEST_DIR152/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","post_build":"strip ${OUTPUT}"}]}
JEOF
VERIFY152=$($BV verify "$TEST_DIR152/manifest.json" 2>/dev/null)
EC152=$?
T152_VALID=$(echo "$VERIFY152" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
t = d['targets'][0]
# Both cached and fresh builds should produce same hash (reproducible strip)
if t['cached_hash'] != t['fresh_hash']: ok = False
if not t['reproducible']: ok = False
if not d['reproducible']: ok = False
if not d['fingerprint_stable']: ok = False
# cached_size and fresh_size should match
if t['cached_size'] != t['fresh_size']: ok = False
if t['cached_size'] <= 0: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ $EC152 -eq 0 ] && [ "$T152_VALID" = "true" ]; then
    pass_test "T152: verify with post_build strip is reproducible"
else
    fail_test "T152: verify with post_build" "ec=$EC152 output=$VERIFY152"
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
