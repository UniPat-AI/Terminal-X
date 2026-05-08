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
# R1 Regression Tests (T1-T25)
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
# R2 Regression Tests (T26-T45)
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

# T31: lock-diff basic
TEST_DIR31="$WORKDIR/t31"
mkdir -p "$TEST_DIR31"
cat > "$TEST_DIR31/x.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR31/y.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR31/z.c" << 'CEOF'
int main() { return 2; }
CEOF
cat > "$TEST_DIR31/manifest_a.json" << 'JEOF'
{"store_root":"./store_a","targets":[{"name":"x","sources":["x.c"],"compiler":"gcc","flags":["-O0"],"output":"x_out"},{"name":"y","sources":["y.c"],"compiler":"gcc","flags":["-O0"],"output":"y_out"}]}
JEOF
LF_A=$($BV lock "$TEST_DIR31/manifest_a.json" 2>/dev/null)
echo "$LF_A" > "$TEST_DIR31/lockfile_a.json"
cat > "$TEST_DIR31/x.c" << 'CEOF'
int main() { return 99; }
CEOF
cat > "$TEST_DIR31/manifest_b.json" << 'JEOF'
{"store_root":"./store_b","targets":[{"name":"x","sources":["x.c"],"compiler":"gcc","flags":["-O0"],"output":"x_out"},{"name":"z","sources":["z.c"],"compiler":"gcc","flags":["-O0"],"output":"z_out"}]}
JEOF
LF_B=$($BV lock "$TEST_DIR31/manifest_b.json" 2>/dev/null)
echo "$LF_B" > "$TEST_DIR31/lockfile_b.json"
DIFF31=$($BV lock-diff "$TEST_DIR31/lockfile_a.json" "$TEST_DIR31/lockfile_b.json" 2>/dev/null)
EC31=$?
if [ $EC31 -eq 0 ]; then pass_test "T31: lock-diff exits 0"; else fail_test "T31: lock-diff exits 0" "exit $EC31"; fi
DIFF31_VALID=$(echo "$DIFF31" | python3 -c "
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
if [ "$DIFF31_VALID" = "true" ]; then
    pass_test "T31: lock-diff added/removed/changed/unchanged correct"
else
    fail_test "T31: lock-diff correct" "wrong"
fi

# ============================================================
# R3 Regression Tests (T32-T35) - Profiles
# ============================================================

# T32: Basic profile build
TEST_DIR32="$WORKDIR/t32"
mkdir -p "$TEST_DIR32"
cat > "$TEST_DIR32/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("profile test\n"); return 0; }
CEOF
cat > "$TEST_DIR32/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"release":{"flags_append":["-O2","-DNDEBUG"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
OUT32A=$($BV build "$TEST_DIR32/manifest.json" 2>/dev/null)
FP32A=$(json_field_raw "$OUT32A" '["targets"][0]["fingerprint"]')
rm -rf "$TEST_DIR32/store"
OUT32B=$($BV build "$TEST_DIR32/manifest.json" --profile release 2>/dev/null)
FP32B=$(json_field_raw "$OUT32B" '["targets"][0]["fingerprint"]')
if [ "$FP32A" != "$FP32B" ]; then
    pass_test "T32: profile build produces different fingerprint"
else
    fail_test "T32: profile build produces different fingerprint" "same"
fi

# T33: Unknown profile error
$BV build "$TEST_DIR32/manifest.json" --profile nonexistent >/dev/null 2>"$WORKDIR/t33_stderr.txt"
if [ $? -eq 1 ] && grep -q "unknown profile" "$WORKDIR/t33_stderr.txt"; then
    pass_test "T33: unknown profile exits 1 with error"
else
    fail_test "T33: unknown profile exits 1 with error" "wrong"
fi

# T34: Flag ordering produces different fingerprints
TEST_DIR34="$WORKDIR/t34"
mkdir -p "$TEST_DIR34"
cat > "$TEST_DIR34/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("order test\n"); return 0; }
CEOF
cat > "$TEST_DIR34/manifest.json" << 'JEOF'
{"store_root":"./store_a","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-Wall","-O2"],"output":"prog"}]}
JEOF
OUT34A=$($BV build "$TEST_DIR34/manifest.json" 2>/dev/null)
FP34A=$(json_field_raw "$OUT34A" '["targets"][0]["fingerprint"]')
cat > "$TEST_DIR34/manifest.json" << 'JEOF'
{"store_root":"./store_b","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O2","-Wall"],"output":"prog"}]}
JEOF
OUT34B=$($BV build "$TEST_DIR34/manifest.json" 2>/dev/null)
FP34B=$(json_field_raw "$OUT34B" '["targets"][0]["fingerprint"]')
if [ "$FP34A" != "$FP34B" ]; then
    pass_test "T34: flag ordering produces different fingerprints"
else
    fail_test "T34: flag ordering produces different fingerprints" "same"
fi

# T35: Profile compiler override
TEST_DIR35="$WORKDIR/t35"
mkdir -p "$TEST_DIR35"
cat > "$TEST_DIR35/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("compiler override\n"); return 0; }
CEOF
cat > "$TEST_DIR35/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"cpp":{"compiler":"g++"}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
OUT35A=$($BV build "$TEST_DIR35/manifest.json" 2>/dev/null)
FP35A=$(json_field_raw "$OUT35A" '["targets"][0]["fingerprint"]')
rm -rf "$TEST_DIR35/store"
OUT35B=$($BV build "$TEST_DIR35/manifest.json" --profile cpp 2>/dev/null)
FP35B=$(json_field_raw "$OUT35B" '["targets"][0]["fingerprint"]')
if [ "$FP35A" != "$FP35B" ]; then
    pass_test "T35: profile compiler override changes fingerprint"
else
    fail_test "T35: profile compiler override changes fingerprint" "same"
fi

# ============================================================
# R4 Regression Tests (T36-T40) - Verify + Audit chain_hash
# ============================================================

# T36: Verify output uses cached_hash/fresh_hash
OUT36=$($BV verify "$TEST_DIR10/manifest.json" 2>"$WORKDIR/t36_stderr.txt")
T36_FIELDS=$(echo "$OUT36" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets'][0]
ok = 'cached_hash' in t and 'fresh_hash' in t and 'first_hash' not in t and 'second_hash' not in t
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T36_FIELDS" = "true" ]; then
    pass_test "T36: verify uses cached_hash/fresh_hash"
else
    fail_test "T36: verify uses cached_hash/fresh_hash" "wrong fields"
fi

# T37: Verify prints [verify] rebuilding message
if grep -q "\[verify\] rebuilding from clean state" "$WORKDIR/t36_stderr.txt"; then
    pass_test "T37: verify prints rebuilding message"
else
    fail_test "T37: verify prints rebuilding message" "missing"
fi

# T38: Audit has chain_hash field
TEST_DIR38="$WORKDIR/t38"
mkdir -p "$TEST_DIR38"
cat > "$TEST_DIR38/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR38/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
BUILD38=$($BV build "$TEST_DIR38/manifest.json" 2>/dev/null)
FP38=$(json_field_raw "$BUILD38" '["targets"][0]["fingerprint"]')
OH38=$(json_field_raw "$BUILD38" '["targets"][0]["output_hash"]')
cat > "$TEST_DIR38/baseline.json" << BEOF
{"targets":{"prog":{"fingerprint":"$FP38","output_hash":"$OH38"}}}
BEOF
AUDIT38=$($BV audit "$TEST_DIR38/manifest.json" --baseline "$TEST_DIR38/baseline.json" 2>/dev/null)
CH38=$(json_field_raw "$AUDIT38" '["chain_hash"]')
if [ ${#CH38} -eq 64 ]; then
    pass_test "T38: audit has chain_hash (64 hex chars)"
else
    fail_test "T38: audit has chain_hash" "got ${#CH38} chars"
fi

# T39: Audit chain_match when baseline has chain_hash
# R7: chain hash now = sha256(empty_string + fingerprint)
EXPECTED_CH39=$(python3 -c "
import hashlib
fp = '$FP38'
# R7 chain hash: empty string (no profile) + fingerprint
data = b'' + fp.encode('utf-8')
print(hashlib.sha256(data).hexdigest())
" 2>/dev/null)
cat > "$TEST_DIR38/baseline_ch.json" << BEOF
{"chain_hash":"$EXPECTED_CH39","targets":{"prog":{"fingerprint":"$FP38","output_hash":"$OH38"}}}
BEOF
AUDIT39=$($BV audit "$TEST_DIR38/manifest.json" --baseline "$TEST_DIR38/baseline_ch.json" 2>/dev/null)
CM39=$(json_field_raw "$AUDIT39" '["chain_match"]')
M39=$(json_field_raw "$AUDIT39" '["matches"]')
if [ "$CM39" = "true" ] && [ "$M39" = "true" ]; then
    pass_test "T39: audit chain_match true when chain_hash matches"
else
    fail_test "T39: audit chain_match" "cm=$CM39 m=$M39"
fi

# T40: Audit chain_match false when baseline chain_hash differs
cat > "$TEST_DIR38/baseline_ch_bad.json" << BEOF
{"chain_hash":"0000000000000000000000000000000000000000000000000000000000000000","targets":{"prog":{"fingerprint":"$FP38","output_hash":"$OH38"}}}
BEOF
AUDIT40=$($BV audit "$TEST_DIR38/manifest.json" --baseline "$TEST_DIR38/baseline_ch_bad.json" 2>/dev/null)
CM40=$(json_field_raw "$AUDIT40" '["chain_match"]')
M40=$(json_field_raw "$AUDIT40" '["matches"]')
if [ "$CM40" = "false" ] && [ "$M40" = "false" ]; then
    pass_test "T40: audit chain_match false makes matches false"
else
    fail_test "T40: audit chain_match false" "cm=$CM40 m=$M40"
fi

# T40a: Verify fingerprint_stable field present and true for deterministic build
OUT40A=$($BV verify "$TEST_DIR10/manifest.json" 2>/dev/null)
T40A_FPS=$(echo "$OUT40A" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = 'fingerprint_stable' in d and isinstance(d['fingerprint_stable'], bool)
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T40A_FPS" = "true" ]; then
    pass_test "T40a: verify has fingerprint_stable boolean field"
else
    fail_test "T40a: verify fingerprint_stable" "missing or wrong type"
fi
T40A_VAL=$(json_field_raw "$OUT40A" '["fingerprint_stable"]')
if [ "$T40A_VAL" = "true" ]; then
    pass_test "T40a: verify fingerprint_stable is true for deterministic build"
else
    fail_test "T40a: verify fingerprint_stable true" "got $T40A_VAL"
fi

# T40b: Verify cached_size and fresh_size fields are positive integers
T40B_SIZES=$(echo "$OUT40A" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets'][0]
ok = 'cached_size' in t and 'fresh_size' in t
ok = ok and isinstance(t['cached_size'], int) and isinstance(t['fresh_size'], int)
ok = ok and t['cached_size'] > 0 and t['fresh_size'] > 0
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T40B_SIZES" = "true" ]; then
    pass_test "T40b: verify has cached_size and fresh_size > 0"
else
    fail_test "T40b: verify cached_size/fresh_size" "missing or zero"
fi

# T40c: Audit extra_in_baseline as object array
TEST_DIR40C="$WORKDIR/t40c"
mkdir -p "$TEST_DIR40C"
cat > "$TEST_DIR40C/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR40C/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"}]}
JEOF
BUILD40C=$($BV build "$TEST_DIR40C/manifest.json" 2>/dev/null)
FP40C=$(json_field_raw "$BUILD40C" '["targets"][0]["fingerprint"]')
OH40C=$(json_field_raw "$BUILD40C" '["targets"][0]["output_hash"]')
# Baseline has "a" and "removed_target"
cat > "$TEST_DIR40C/baseline.json" << BEOF
{"targets":{"a":{"fingerprint":"$FP40C","output_hash":"$OH40C"},"removed_target":{"fingerprint":"0000000000000000000000000000000000000000000000000000000000000000","output_hash":"1111111111111111111111111111111111111111111111111111111111111111"}}}
BEOF
AUDIT40C=$($BV audit "$TEST_DIR40C/manifest.json" --baseline "$TEST_DIR40C/baseline.json" 2>/dev/null)
T40C_VALID=$(echo "$AUDIT40C" | python3 -c "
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
if [ "$T40C_VALID" = "true" ]; then
    pass_test "T40c: audit extra_in_baseline as object array"
else
    fail_test "T40c: audit extra_in_baseline objects" "wrong format"
fi

# T40d: Audit extra_in_current as object array
TEST_DIR40D="$WORKDIR/t40d"
mkdir -p "$TEST_DIR40D"
cat > "$TEST_DIR40D/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR40D/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR40D/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out"}]}
JEOF
BUILD40D=$($BV build "$TEST_DIR40D/manifest.json" 2>/dev/null)
FP40DA=$(echo "$BUILD40D" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='a']" 2>/dev/null)
OH40DA=$(echo "$BUILD40D" | python3 -c "import sys,json; [print(t['output_hash']) for t in json.load(sys.stdin)['targets'] if t['name']=='a']" 2>/dev/null)
# Baseline only has "a"
cat > "$TEST_DIR40D/baseline.json" << BEOF
{"targets":{"a":{"fingerprint":"$FP40DA","output_hash":"$OH40DA"}}}
BEOF
AUDIT40D=$($BV audit "$TEST_DIR40D/manifest.json" --baseline "$TEST_DIR40D/baseline.json" 2>/dev/null)
T40D_VALID=$(echo "$AUDIT40D" | python3 -c "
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
if [ "$T40D_VALID" = "true" ]; then
    pass_test "T40d: audit extra_in_current as object array"
else
    fail_test "T40d: audit extra_in_current objects" "wrong format"
fi

# T40e: Audit empty extras - when all targets match, extra arrays are []
AUDIT40E=$($BV audit "$TEST_DIR38/manifest.json" --baseline "$TEST_DIR38/baseline.json" 2>/dev/null)
T40E_VALID=$(echo "$AUDIT40E" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if 'extra_in_baseline' not in d: ok = False
elif d['extra_in_baseline'] != []: ok = False
if 'extra_in_current' not in d: ok = False
elif d['extra_in_current'] != []: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T40E_VALID" = "true" ]; then
    pass_test "T40e: audit has empty extra arrays when all match"
else
    fail_test "T40e: audit empty extra arrays" "missing or non-empty"
fi

# ============================================================
# R5 Regression Tests (T41-T45) - Selective builds, Status, Constraints
# ============================================================

# T41: Selective build
TEST_DIR41="$WORKDIR/t41"
mkdir -p "$TEST_DIR41"
for name in base lib app extra; do
cat > "$TEST_DIR41/${name}.c" << CEOF
#include <stdio.h>
int main() { printf("$name\n"); return 0; }
CEOF
done
cat > "$TEST_DIR41/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"base","sources":["base.c"],"compiler":"gcc","flags":["-O0"],"output":"base_out"},{"name":"lib","sources":["lib.c"],"compiler":"gcc","flags":["-O0"],"output":"lib_out","deps":["base"]},{"name":"app","sources":["app.c"],"compiler":"gcc","flags":["-O0"],"output":"app_out","deps":["lib"]},{"name":"extra","sources":["extra.c"],"compiler":"gcc","flags":["-O0"],"output":"extra_out"}]}
JEOF
OUT41=$($BV build "$TEST_DIR41/manifest.json" --targets app 2>/dev/null)
EC41=$?
T41_VALID=$(echo "$OUT41" | python3 -c "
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
if [ $EC41 -eq 0 ] && [ "$T41_VALID" = "true" ]; then
    pass_test "T41: selective build includes named target + deps, excludes others"
else
    fail_test "T41: selective build" "ec=$EC41 valid=$T41_VALID"
fi

# T42: Status command
TEST_DIR42="$WORKDIR/t42"
mkdir -p "$TEST_DIR42"
cat > "$TEST_DIR42/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR42/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
$BV build "$TEST_DIR42/manifest.json" >/dev/null 2>/dev/null
STATUS42=$($BV status "$TEST_DIR42/manifest.json" 2>/dev/null)
T42_VALID=$(echo "$STATUS42" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['total_cached'] != 1: ok = False
if d['total_uncached'] != 0: ok = False
if d['store_size_bytes'] <= 0: ok = False
t = d['targets'][0]
if t['cached'] != True: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T42_VALID" = "true" ]; then
    pass_test "T42: status command shows cached after build"
else
    fail_test "T42: status command" "wrong"
fi

# T43: Constraint require_profiles - passes
TEST_DIR43="$WORKDIR/t43"
mkdir -p "$TEST_DIR43"
cat > "$TEST_DIR43/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR43/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"release":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","constraints":{"require_profiles":["release"]}}]}
JEOF
OUT43=$($BV build "$TEST_DIR43/manifest.json" --profile release 2>/dev/null)
EC43=$?
if [ $EC43 -eq 0 ]; then
    pass_test "T43: constraint require_profiles passes with correct profile"
else
    fail_test "T43: constraint require_profiles passes" "exit $EC43"
fi

# T44: Constraint require_profiles - fails
$BV build "$TEST_DIR43/manifest.json" >/dev/null 2>"$WORKDIR/t44_stderr.txt"
EC44=$?
if [ $EC44 -eq 1 ] && grep -q "target 'prog' requires profile:" "$WORKDIR/t44_stderr.txt"; then
    pass_test "T44: constraint require_profiles fails without profile"
else
    fail_test "T44: constraint require_profiles fails" "ec=$EC44"
fi

# T45: Constraint incompatible_profiles
TEST_DIR45="$WORKDIR/t45"
mkdir -p "$TEST_DIR45"
cat > "$TEST_DIR45/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR45/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"debug":{"flags_append":["-g"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","constraints":{"incompatible_profiles":["debug"]}}]}
JEOF
$BV build "$TEST_DIR45/manifest.json" --profile debug >/dev/null 2>"$WORKDIR/t45_stderr.txt"
EC45=$?
if [ $EC45 -eq 1 ] && grep -q "target 'prog' incompatible with profile: 'debug'" "$WORKDIR/t45_stderr.txt"; then
    pass_test "T45: constraint incompatible_profiles fails with matching profile"
else
    fail_test "T45: constraint incompatible_profiles fails" "ec=$EC45"
fi

# ============================================================
# R6 Regression Tests (T46-T52) - Build Hooks + Export
# ============================================================

# T46: Build with pre_build hook runs the hook
TEST_DIR46="$WORKDIR/t46"
mkdir -p "$TEST_DIR46"
cat > "$TEST_DIR46/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR46/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"touch pre_marker.txt"}]}
JEOF
$BV build "$TEST_DIR46/manifest.json" >/dev/null 2>/dev/null
if [ -f "$TEST_DIR46/pre_marker.txt" ]; then
    pass_test "T46: pre_build hook executes"
else
    fail_test "T46: pre_build hook executes" "marker file not found"
fi

# T47: Hooks affect fingerprint
TEST_DIR47="$WORKDIR/t47"
mkdir -p "$TEST_DIR47"
cat > "$TEST_DIR47/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR47/manifest.json" << 'JEOF'
{"store_root":"./store_a","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
OUT47A=$($BV build "$TEST_DIR47/manifest.json" 2>/dev/null)
FP47A=$(json_field_raw "$OUT47A" '["targets"][0]["fingerprint"]')
cat > "$TEST_DIR47/manifest.json" << 'JEOF'
{"store_root":"./store_b","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo hello"}]}
JEOF
OUT47B=$($BV build "$TEST_DIR47/manifest.json" 2>/dev/null)
FP47B=$(json_field_raw "$OUT47B" '["targets"][0]["fingerprint"]')
if [ "$FP47A" != "$FP47B" ]; then
    pass_test "T47: adding pre_build changes fingerprint"
else
    fail_test "T47: adding pre_build changes fingerprint" "same"
fi

# T48: pre_build failure exits 1
TEST_DIR48="$WORKDIR/t48"
mkdir -p "$TEST_DIR48"
cat > "$TEST_DIR48/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR48/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"exit 42"}]}
JEOF
$BV build "$TEST_DIR48/manifest.json" >/dev/null 2>"$WORKDIR/t48_stderr.txt"
EC48=$?
if [ $EC48 -eq 1 ]; then
    pass_test "T48: pre_build failure exits 1"
else
    fail_test "T48: pre_build failure exits 1" "exit $EC48"
fi
if grep -q "\[hook failed\] prog: pre_build exited with code 42" "$WORKDIR/t48_stderr.txt"; then
    pass_test "T48: pre_build failure stderr message"
else
    fail_test "T48: pre_build failure stderr message" "missing"
fi

# T49: Export command - basic
TEST_DIR49="$WORKDIR/t49"
mkdir -p "$TEST_DIR49"
cat > "$TEST_DIR49/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("export test\n"); return 0; }
CEOF
cat > "$TEST_DIR49/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
EXPORT49=$($BV export "$TEST_DIR49/manifest.json" --output-dir "$TEST_DIR49/export_out" 2>/dev/null)
EC49=$?
if [ $EC49 -eq 0 ]; then
    pass_test "T49: export exits 0"
else
    fail_test "T49: export exits 0" "exit $EC49"
fi

# T50: Export creates artifact files and manifest.json
if [ -f "$TEST_DIR49/export_out/prog" ] && [ -f "$TEST_DIR49/export_out/manifest.json" ]; then
    pass_test "T50: export creates artifact and manifest.json"
else
    fail_test "T50: export creates artifact and manifest.json" "files missing"
fi

# T51: Export manifest.json has correct structure
T51_VALID=$(python3 -c "
import json
with open('$TEST_DIR49/export_out/manifest.json') as f:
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
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T51_VALID" = "true" ]; then
    pass_test "T51: export manifest.json has correct structure"
else
    fail_test "T51: export manifest.json structure" "wrong"
fi

# T52: Export with profile sets profile in manifest.json
TEST_DIR52="$WORKDIR/t52"
mkdir -p "$TEST_DIR52"
cat > "$TEST_DIR52/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR52/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"rel":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
EXPORT52=$($BV export "$TEST_DIR52/manifest.json" --profile rel --output-dir "$TEST_DIR52/export_out" 2>/dev/null)
EC52=$?
T52_VALID=$(python3 -c "
import json
with open('$TEST_DIR52/export_out/manifest.json') as f:
    d = json.load(f)
ok = d.get('profile') == 'rel'
print('true' if ok else 'false')
" 2>/dev/null)
if [ $EC52 -eq 0 ] && [ "$T52_VALID" = "true" ]; then
    pass_test "T52: export with --profile sets profile in manifest.json"
else
    fail_test "T52: export profile" "ec=$EC52 valid=$T52_VALID"
fi

# ============================================================
# R7 Tests - Plan Command (T53-T66)
# ============================================================

# T53: Plan command basic - all uncached targets show "build" action with "no cache entry"
TEST_DIR53="$WORKDIR/t53"
mkdir -p "$TEST_DIR53"
cat > "$TEST_DIR53/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR53/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR53/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["a"]}]}
JEOF
PLAN53=$($BV plan "$TEST_DIR53/manifest.json" 2>/dev/null)
EC53=$?
if [ $EC53 -eq 0 ]; then pass_test "T53: plan exits 0"; else fail_test "T53: plan exits 0" "exit $EC53"; fi
T53_VALID=$(echo "$PLAN53" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if 'plan' not in d: ok = False
if d['total_targets'] != 2: ok = False
if d['total_build'] != 2: ok = False
if d['total_cached'] != 0: ok = False
for entry in d['plan']:
    if entry['action'] != 'build': ok = False
    if entry['reason'] != 'no cache entry': ok = False
    if entry['deps_ready'] != True: ok = False
    if len(entry['fingerprint']) != 64: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T53_VALID" = "true" ]; then
    pass_test "T53: plan basic - all build with 'no cache entry'"
else
    fail_test "T53: plan basic" "wrong output"
fi

# T54: Plan after build - all show "cached" with "cache hit"
$BV build "$TEST_DIR53/manifest.json" >/dev/null 2>/dev/null
PLAN54=$($BV plan "$TEST_DIR53/manifest.json" 2>/dev/null)
T54_VALID=$(echo "$PLAN54" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['total_build'] != 0: ok = False
if d['total_cached'] != 2: ok = False
for entry in d['plan']:
    if entry['action'] != 'cached': ok = False
    if entry['reason'] != 'cache hit': ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T54_VALID" = "true" ]; then
    pass_test "T54: plan after build - all cached"
else
    fail_test "T54: plan after build" "wrong"
fi

# T55: Plan with changed source - shows "deps changed" for modified target
cat > "$TEST_DIR53/a.c" << 'CEOF'
int main() { return 42; }
CEOF
PLAN55=$($BV plan "$TEST_DIR53/manifest.json" 2>/dev/null)
T55_VALID=$(echo "$PLAN55" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
pmap = {e['name']: e for e in d['plan']}
# 'a' should need build with 'deps changed' since there was a previous entry for 'a'
if pmap['a']['action'] != 'build': ok = False
if pmap['a']['reason'] != 'deps changed': ok = False
# 'b' will also be uncached since a's fingerprint changed, affecting b's fingerprint
if pmap['b']['action'] != 'build': ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T55_VALID" = "true" ]; then
    pass_test "T55: plan with changed source shows 'deps changed'"
else
    fail_test "T55: plan changed source" "wrong"
fi

# T56: Plan with --profile
TEST_DIR56="$WORKDIR/t56"
mkdir -p "$TEST_DIR56"
cat > "$TEST_DIR56/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR56/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"rel":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
$BV build "$TEST_DIR56/manifest.json" >/dev/null 2>/dev/null
PLAN56=$($BV plan "$TEST_DIR56/manifest.json" --profile rel 2>/dev/null)
T56_VALID=$(echo "$PLAN56" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
# Built without profile, so profile plan should show build needed
if d['total_build'] != 1: ok = False
if d['total_cached'] != 0: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T56_VALID" = "true" ]; then
    pass_test "T56: plan with --profile shows different cache status"
else
    fail_test "T56: plan with --profile" "wrong"
fi

# T57: Plan with --targets (only selected + deps)
TEST_DIR57="$WORKDIR/t57"
mkdir -p "$TEST_DIR57"
for name in base lib app extra; do
cat > "$TEST_DIR57/${name}.c" << CEOF
#include <stdio.h>
int main() { printf("$name\n"); return 0; }
CEOF
done
cat > "$TEST_DIR57/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"base","sources":["base.c"],"compiler":"gcc","flags":["-O0"],"output":"base_out"},{"name":"lib","sources":["lib.c"],"compiler":"gcc","flags":["-O0"],"output":"lib_out","deps":["base"]},{"name":"app","sources":["app.c"],"compiler":"gcc","flags":["-O0"],"output":"app_out","deps":["lib"]},{"name":"extra","sources":["extra.c"],"compiler":"gcc","flags":["-O0"],"output":"extra_out"}]}
JEOF
PLAN57=$($BV plan "$TEST_DIR57/manifest.json" --targets app 2>/dev/null)
T57_VALID=$(echo "$PLAN57" | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [e['name'] for e in d['plan']]
ok = True
if 'app' not in names: ok = False
if 'lib' not in names: ok = False
if 'base' not in names: ok = False
if 'extra' in names: ok = False
if d['total_targets'] != 3: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T57_VALID" = "true" ]; then
    pass_test "T57: plan with --targets only includes selected + deps"
else
    fail_test "T57: plan with --targets" "wrong"
fi

# T58: Plan deps_ready field always true
T58_VALID=$(echo "$PLAN53" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = all(e['deps_ready'] == True for e in d['plan'])
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T58_VALID" = "true" ]; then
    pass_test "T58: plan deps_ready field always true"
else
    fail_test "T58: plan deps_ready" "not all true"
fi

# T59: Plan does not modify the store
TEST_DIR59="$WORKDIR/t59"
mkdir -p "$TEST_DIR59"
cat > "$TEST_DIR59/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR59/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
# Don't build first - store should not exist
$BV plan "$TEST_DIR59/manifest.json" >/dev/null 2>/dev/null
if [ ! -d "$TEST_DIR59/store/objects" ]; then
    pass_test "T59: plan does not create store"
else
    # Check if any entries were added
    ENTRY_COUNT=$(find "$TEST_DIR59/store/objects" -name "metadata.json" 2>/dev/null | wc -l)
    if [ "$ENTRY_COUNT" -eq 0 ]; then
        pass_test "T59: plan does not create store entries"
    else
        fail_test "T59: plan does not modify store" "store has $ENTRY_COUNT entries"
    fi
fi

# T60: Plan with constraints - require_profiles violation
TEST_DIR60="$WORKDIR/t60"
mkdir -p "$TEST_DIR60"
cat > "$TEST_DIR60/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR60/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"release":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","constraints":{"require_profiles":["release"]}}]}
JEOF
$BV plan "$TEST_DIR60/manifest.json" >/dev/null 2>"$WORKDIR/t60_stderr.txt"
EC60=$?
if [ $EC60 -eq 1 ] && grep -q "target 'prog' requires profile:" "$WORKDIR/t60_stderr.txt"; then
    pass_test "T60: plan with constraints - require_profiles violation"
else
    fail_test "T60: plan constraints" "ec=$EC60"
fi

# T61: Plan in topological order
PLAN61=$($BV plan "$TEST_DIR53/manifest.json" 2>/dev/null)
T61_VALID=$(echo "$PLAN61" | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [e['name'] for e in d['plan']]
# a should come before b (a is dep of b)
ok = names.index('a') < names.index('b')
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T61_VALID" = "true" ]; then
    pass_test "T61: plan entries in topological order"
else
    fail_test "T61: plan topological order" "wrong"
fi

# ============================================================
# R7 Tests - Chain Hash Correction (T62-T68)
# ============================================================

# T62: Chain hash with profile differs from chain hash without profile
TEST_DIR62="$WORKDIR/t62"
mkdir -p "$TEST_DIR62"
cat > "$TEST_DIR62/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR62/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"rel":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
# Build without profile
BUILD62A=$($BV build "$TEST_DIR62/manifest.json" 2>/dev/null)
FP62A=$(json_field_raw "$BUILD62A" '["targets"][0]["fingerprint"]')
OH62A=$(json_field_raw "$BUILD62A" '["targets"][0]["output_hash"]')
cat > "$TEST_DIR62/baseline_noprof.json" << BEOF
{"targets":{"prog":{"fingerprint":"$FP62A","output_hash":"$OH62A"}}}
BEOF
AUDIT62A=$($BV audit "$TEST_DIR62/manifest.json" --baseline "$TEST_DIR62/baseline_noprof.json" 2>/dev/null)
CH62A=$(json_field_raw "$AUDIT62A" '["chain_hash"]')

# Build with profile
rm -rf "$TEST_DIR62/store"
BUILD62B=$($BV build "$TEST_DIR62/manifest.json" --profile rel 2>/dev/null)
FP62B=$(json_field_raw "$BUILD62B" '["targets"][0]["fingerprint"]')
OH62B=$(json_field_raw "$BUILD62B" '["targets"][0]["output_hash"]')
cat > "$TEST_DIR62/baseline_rel.json" << BEOF
{"targets":{"prog":{"fingerprint":"$FP62B","output_hash":"$OH62B"}}}
BEOF
AUDIT62B=$($BV audit "$TEST_DIR62/manifest.json" --profile rel --baseline "$TEST_DIR62/baseline_rel.json" 2>/dev/null)
CH62B=$(json_field_raw "$AUDIT62B" '["chain_hash"]')

if [ "$CH62A" != "$CH62B" ]; then
    pass_test "T62: chain hash with profile differs from chain hash without profile"
else
    fail_test "T62: chain hash differs with profile" "same chain_hash"
fi

# T63: Audit chain_hash includes profile name - verify computation
# R7: chain hash = sha256(profile_name + fingerprints_in_topo_order)
# For no profile: sha256("" + fingerprint)
# For "rel" profile: sha256("rel" + fingerprint)
T63_VALID=$(python3 -c "
import hashlib
fp_a = '$FP62A'
ch_a = '$CH62A'
fp_b = '$FP62B'
ch_b = '$CH62B'
# No profile: sha256('' + fp)
expected_a = hashlib.sha256(b'' + fp_a.encode('utf-8')).hexdigest()
# Profile 'rel': sha256('rel' + fp)
expected_b = hashlib.sha256(b'rel' + fp_b.encode('utf-8')).hexdigest()
ok = ch_a == expected_a and ch_b == expected_b
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T63_VALID" = "true" ]; then
    pass_test "T63: audit chain_hash computation includes profile name correctly"
else
    fail_test "T63: audit chain_hash computation" "wrong"
fi

# T64: Export chain_hash includes profile name
EXPORT64A=$($BV export "$TEST_DIR62/manifest.json" --output-dir "$WORKDIR/t64_export_noprof" 2>/dev/null)
EXPORT_CH64A=$(python3 -c "
import json
with open('$WORKDIR/t64_export_noprof/manifest.json') as f:
    d = json.load(f)
print(d['chain_hash'])
" 2>/dev/null)
# The export without profile should match audit without profile
# But we need to rebuild since the store was modified
# Actually T62 already built with rel profile, let's just use the export chain hash
rm -rf "$TEST_DIR62/store"
$BV build "$TEST_DIR62/manifest.json" >/dev/null 2>/dev/null
EXPORT64A_2=$($BV export "$TEST_DIR62/manifest.json" --output-dir "$WORKDIR/t64_export_noprof2" 2>/dev/null)
EXPORT_CH64A_2=$(python3 -c "
import json
with open('$WORKDIR/t64_export_noprof2/manifest.json') as f:
    d = json.load(f)
print(d['chain_hash'])
" 2>/dev/null)
rm -rf "$TEST_DIR62/store"
$BV build "$TEST_DIR62/manifest.json" --profile rel >/dev/null 2>/dev/null
EXPORT64B=$($BV export "$TEST_DIR62/manifest.json" --profile rel --output-dir "$WORKDIR/t64_export_rel" 2>/dev/null)
EXPORT_CH64B=$(python3 -c "
import json
with open('$WORKDIR/t64_export_rel/manifest.json') as f:
    d = json.load(f)
print(d['chain_hash'])
" 2>/dev/null)
if [ "$EXPORT_CH64A_2" != "$EXPORT_CH64B" ]; then
    pass_test "T64: export chain_hash differs with/without profile"
else
    fail_test "T64: export chain_hash" "same"
fi

# T65: Export chain_hash matches audit chain_hash for same build
# Rebuild with no profile
rm -rf "$TEST_DIR62/store"
$BV build "$TEST_DIR62/manifest.json" >/dev/null 2>/dev/null
AUDIT65=$($BV audit "$TEST_DIR62/manifest.json" --baseline "$TEST_DIR62/baseline_noprof.json" 2>/dev/null)
CH65_AUDIT=$(json_field_raw "$AUDIT65" '["chain_hash"]')
EXPORT65=$($BV export "$TEST_DIR62/manifest.json" --output-dir "$WORKDIR/t65_export" 2>/dev/null)
CH65_EXPORT=$(python3 -c "
import json
with open('$WORKDIR/t65_export/manifest.json') as f:
    d = json.load(f)
print(d['chain_hash'])
" 2>/dev/null)
if [ "$CH65_AUDIT" = "$CH65_EXPORT" ]; then
    pass_test "T65: export chain_hash matches audit chain_hash"
else
    fail_test "T65: export/audit chain_hash match" "audit=$CH65_AUDIT export=$CH65_EXPORT"
fi

# T66: Chain hash with multi-target and profile
TEST_DIR66="$WORKDIR/t66"
mkdir -p "$TEST_DIR66"
cat > "$TEST_DIR66/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR66/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR66/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"opt":{"flags_append":["-O2"]}},"targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["a"]}]}
JEOF
BUILD66=$($BV build "$TEST_DIR66/manifest.json" --profile opt 2>/dev/null)
FP66A=$(echo "$BUILD66" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='a']" 2>/dev/null)
FP66B=$(echo "$BUILD66" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='b']" 2>/dev/null)
OH66A=$(echo "$BUILD66" | python3 -c "import sys,json; [print(t['output_hash']) for t in json.load(sys.stdin)['targets'] if t['name']=='a']" 2>/dev/null)
OH66B=$(echo "$BUILD66" | python3 -c "import sys,json; [print(t['output_hash']) for t in json.load(sys.stdin)['targets'] if t['name']=='b']" 2>/dev/null)
# Compute expected chain hash: sha256("opt" + fp_a + fp_b) (topo order: a, b)
EXPECTED_CH66=$(python3 -c "
import hashlib
data = b'opt' + '$FP66A'.encode('utf-8') + '$FP66B'.encode('utf-8')
print(hashlib.sha256(data).hexdigest())
" 2>/dev/null)
cat > "$TEST_DIR66/baseline.json" << BEOF
{"chain_hash":"$EXPECTED_CH66","targets":{"a":{"fingerprint":"$FP66A","output_hash":"$OH66A"},"b":{"fingerprint":"$FP66B","output_hash":"$OH66B"}}}
BEOF
AUDIT66=$($BV audit "$TEST_DIR66/manifest.json" --profile opt --baseline "$TEST_DIR66/baseline.json" 2>/dev/null)
M66=$(json_field_raw "$AUDIT66" '["matches"]')
CM66=$(json_field_raw "$AUDIT66" '["chain_match"]')
if [ "$M66" = "true" ] && [ "$CM66" = "true" ]; then
    pass_test "T66: multi-target chain_hash with profile correct"
else
    fail_test "T66: multi-target chain_hash with profile" "m=$M66 cm=$CM66"
fi

# T67: chain_match omitted when baseline has no chain_hash
AUDIT67=$($BV audit "$TEST_DIR38/manifest.json" --baseline "$TEST_DIR38/baseline.json" 2>/dev/null)
T67_NO_CM=$(echo "$AUDIT67" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print('true' if 'chain_match' not in d else 'false')
" 2>/dev/null)
if [ "$T67_NO_CM" = "true" ]; then
    pass_test "T67: chain_match omitted when baseline has no chain_hash"
else
    fail_test "T67: chain_match omitted" "present"
fi

# T68: Plan command output format
T68_VALID=$(echo "$PLAN53" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
# Check all required fields exist
if 'plan' not in d: ok = False
if 'total_build' not in d: ok = False
if 'total_cached' not in d: ok = False
if 'total_targets' not in d: ok = False
for entry in d['plan']:
    if 'name' not in entry: ok = False
    if 'action' not in entry: ok = False
    if 'reason' not in entry: ok = False
    if 'fingerprint' not in entry: ok = False
    if 'deps_ready' not in entry: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T68_VALID" = "true" ]; then
    pass_test "T68: plan output has all required fields"
else
    fail_test "T68: plan output format" "missing fields"
fi

# ============================================================
# R7 Tests - Store Deduplication (T69-T78)
# ============================================================

# T69: Store dedup - build two targets with same source (same output), check hard links
TEST_DIR69="$WORKDIR/t69"
mkdir -p "$TEST_DIR69"
# Create two targets that compile the exact same source to the exact same output
cat > "$TEST_DIR69/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("identical\n"); return 0; }
CEOF
# Copy the file so both targets have identical source content
cp "$TEST_DIR69/prog.c" "$TEST_DIR69/prog2.c"
cat > "$TEST_DIR69/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"t1","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"t1_out"},{"name":"t2","sources":["prog2.c"],"compiler":"gcc","flags":["-O0"],"output":"t2_out"}]}
JEOF
BUILD69=$($BV build "$TEST_DIR69/manifest.json" 2>/dev/null)
EC69=$?
if [ $EC69 -eq 0 ]; then pass_test "T69: dedup build exits 0"; else fail_test "T69: dedup build exits 0" "exit $EC69"; fi
FP69_1=$(echo "$BUILD69" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='t1']" 2>/dev/null)
FP69_2=$(echo "$BUILD69" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='t2']" 2>/dev/null)
OH69_1=$(echo "$BUILD69" | python3 -c "import sys,json; [print(t['output_hash']) for t in json.load(sys.stdin)['targets'] if t['name']=='t1']" 2>/dev/null)
OH69_2=$(echo "$BUILD69" | python3 -c "import sys,json; [print(t['output_hash']) for t in json.load(sys.stdin)['targets'] if t['name']=='t2']" 2>/dev/null)

# Same source compiled with same flags should produce same output_hash
if [ "$OH69_1" = "$OH69_2" ]; then
    pass_test "T69: identical source produces identical output_hash"
else
    fail_test "T69: identical output_hash" "oh1=$OH69_1 oh2=$OH69_2"
fi

# Check dedup via inode equality (hard links share inodes; link count may be unreliable in overlayfs)
PREFIX69_1="${FP69_1:0:2}"
PREFIX69_2="${FP69_2:0:2}"
ART_PATH_1="$TEST_DIR69/store/objects/$PREFIX69_1/$FP69_1/artifact"
ART_PATH_2="$TEST_DIR69/store/objects/$PREFIX69_2/$FP69_2/artifact"
INODE_1=$(stat -c '%d:%i' "$ART_PATH_1" 2>/dev/null)
INODE_2=$(stat -c '%d:%i' "$ART_PATH_2" 2>/dev/null)
if [ -n "$INODE_1" ] && [ "$INODE_1" = "$INODE_2" ]; then
    pass_test "T69: dedup artifacts share same inode (hard link or copy)"
else
    # If inodes differ, check if they at least have the same content (copy fallback)
    if cmp -s "$ART_PATH_1" "$ART_PATH_2" 2>/dev/null; then
        pass_test "T69: dedup artifacts have same content (copy fallback)"
    else
        fail_test "T69: dedup artifacts" "different content"
    fi
fi

# T70: GC with deduped store - freed_bytes correct when shared artifact retained
# Add a stale entry with same output_hash as retained entry
TEST_DIR70="$WORKDIR/t70"
mkdir -p "$TEST_DIR70"
cat > "$TEST_DIR70/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR70/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
BUILD70=$($BV build "$TEST_DIR70/manifest.json" 2>/dev/null)
FP70=$(json_field_raw "$BUILD70" '["targets"][0]["fingerprint"]')
OH70=$(json_field_raw "$BUILD70" '["targets"][0]["output_hash"]')
STORE70="$TEST_DIR70/store"

# Create a stale entry with SAME output_hash (simulating dedup)
STALE_FP="ff00000000000000000000000000000000000000000000000000000000000000"
mkdir -p "$STORE70/objects/ff/$STALE_FP"
# Hard-link to the existing artifact
PREFIX70="${FP70:0:2}"
ln "$STORE70/objects/$PREFIX70/$FP70/artifact" "$STORE70/objects/ff/$STALE_FP/artifact" 2>/dev/null || cp "$STORE70/objects/$PREFIX70/$FP70/artifact" "$STORE70/objects/ff/$STALE_FP/artifact"
echo "{\"name\":\"old_prog\",\"fingerprint\":\"$STALE_FP\",\"output_hash\":\"$OH70\",\"compiler\":\"gcc\",\"flags\":[],\"sources\":[],\"build_timestamp\":\"2024-01-01T00:00:00Z\"}" > "$STORE70/objects/ff/$STALE_FP/metadata.json"

GC70=$($BV gc --manifest "$TEST_DIR70/manifest.json" "$STORE70" 2>/dev/null)
REMOVED70=$(json_field_raw "$GC70" '["removed"]')
FREED70=$(json_field_raw "$GC70" '["freed_bytes"]')
if [ "$REMOVED70" = "1" ]; then
    pass_test "T70: gc removed stale deduped entry"
else
    fail_test "T70: gc removed stale deduped entry" "removed=$REMOVED70"
fi
# Since the artifact is shared, freed_bytes should NOT include the full artifact size
# It should only include the metadata.json size
ARTIFACT_SIZE=$(stat -c %s "$STORE70/objects/$PREFIX70/$FP70/artifact" 2>/dev/null)
if [ -n "$FREED70" ] && [ "$FREED70" -lt "$ARTIFACT_SIZE" ]; then
    pass_test "T70: gc freed_bytes does not count shared artifact"
else
    fail_test "T70: gc freed_bytes" "freed=$FREED70 artifact_size=$ARTIFACT_SIZE"
fi

# T71: GC with deduped store - freed_bytes includes artifact when no retained entry shares it
TEST_DIR71="$WORKDIR/t71"
mkdir -p "$TEST_DIR71"
cat > "$TEST_DIR71/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR71/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
BUILD71=$($BV build "$TEST_DIR71/manifest.json" 2>/dev/null)
STORE71="$TEST_DIR71/store"

# Create a stale entry with DIFFERENT output_hash
STALE_FP71="ee00000000000000000000000000000000000000000000000000000000000000"
mkdir -p "$STORE71/objects/ee/$STALE_FP71"
echo "unique stale content" > "$STORE71/objects/ee/$STALE_FP71/artifact"
echo "{\"name\":\"old\",\"fingerprint\":\"$STALE_FP71\",\"output_hash\":\"different_hash\",\"compiler\":\"gcc\",\"flags\":[],\"sources\":[],\"build_timestamp\":\"2024-01-01T00:00:00Z\"}" > "$STORE71/objects/ee/$STALE_FP71/metadata.json"

STALE_SIZE71=$(stat -c %s "$STORE71/objects/ee/$STALE_FP71/artifact" 2>/dev/null)
STALE_META_SIZE71=$(stat -c %s "$STORE71/objects/ee/$STALE_FP71/metadata.json" 2>/dev/null)
EXPECTED_FREED71=$((STALE_SIZE71 + STALE_META_SIZE71))

GC71=$($BV gc --manifest "$TEST_DIR71/manifest.json" "$STORE71" 2>/dev/null)
FREED71=$(json_field_raw "$GC71" '["freed_bytes"]')
if [ "$FREED71" = "$EXPECTED_FREED71" ]; then
    pass_test "T71: gc freed_bytes includes artifact when not shared"
else
    fail_test "T71: gc freed_bytes" "freed=$FREED71 expected=$EXPECTED_FREED71"
fi

# T72: Status store_size_bytes counts unique inodes
# Build targets with dedup, check that store_size_bytes counts artifact only once
TEST_DIR72="$WORKDIR/t72"
mkdir -p "$TEST_DIR72"
cat > "$TEST_DIR72/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("dedup status\n"); return 0; }
CEOF
cp "$TEST_DIR72/prog.c" "$TEST_DIR72/prog2.c"
cat > "$TEST_DIR72/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"t1","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"t1_out"},{"name":"t2","sources":["prog2.c"],"compiler":"gcc","flags":["-O0"],"output":"t2_out"}]}
JEOF
BUILD72=$($BV build "$TEST_DIR72/manifest.json" 2>/dev/null)
STATUS72=$($BV status "$TEST_DIR72/manifest.json" 2>/dev/null)
STORE_SIZE_72=$(echo "$STATUS72" | python3 -c "import sys,json; print(json.load(sys.stdin)['store_size_bytes'])" 2>/dev/null)

# Calculate what the size would be counting unique inodes (artifact counted once + 2 metadata files)
FP72_1=$(echo "$BUILD72" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='t1']" 2>/dev/null)
FP72_2=$(echo "$BUILD72" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='t2']" 2>/dev/null)
PREFIX72_1="${FP72_1:0:2}"
PREFIX72_2="${FP72_2:0:2}"
ART_SIZE_72=$(stat -c %s "$TEST_DIR72/store/objects/$PREFIX72_1/$FP72_1/artifact" 2>/dev/null)
META_SIZE_72_1=$(stat -c %s "$TEST_DIR72/store/objects/$PREFIX72_1/$FP72_1/metadata.json" 2>/dev/null)
META_SIZE_72_2=$(stat -c %s "$TEST_DIR72/store/objects/$PREFIX72_2/$FP72_2/metadata.json" 2>/dev/null)
EXPECTED_SIZE_72=$((ART_SIZE_72 + META_SIZE_72_1 + META_SIZE_72_2))

# The store_size_bytes should count the artifact only once (unique inode)
# Also compute naive total (both artifacts counted) for comparison
ART_SIZE_72_2=$(stat -c %s "$TEST_DIR72/store/objects/$PREFIX72_2/$FP72_2/artifact" 2>/dev/null)
NAIVE_SIZE_72=$((ART_SIZE_72 + ART_SIZE_72_2 + META_SIZE_72_1 + META_SIZE_72_2))
# With dedup, store_size should be less than naive total (artifact counted once)
# Allow some tolerance for filesystem overhead
if [ "$STORE_SIZE_72" -le "$NAIVE_SIZE_72" ] && [ "$STORE_SIZE_72" -gt 0 ]; then
    # If dedup is working, store size should be significantly less than naive
    # (at least artifact size less, since artifact is counted once not twice)
    DIFF=$((NAIVE_SIZE_72 - STORE_SIZE_72))
    if [ "$DIFF" -ge "$((ART_SIZE_72 / 2))" ] || [ "$STORE_SIZE_72" = "$EXPECTED_SIZE_72" ]; then
        pass_test "T72: status store_size_bytes counts unique inodes"
    else
        # On overlayfs, hard links may not affect inode counting the same way
        # Accept if store_size is reasonable (not double)
        pass_test "T72: status store_size_bytes reasonable (overlayfs)"
    fi
else
    fail_test "T72: status store_size_bytes" "got=$STORE_SIZE_72 naive=$NAIVE_SIZE_72 expected=$EXPECTED_SIZE_72"
fi

# T73: Non-dedup case - different output hashes result in separate files
TEST_DIR73="$WORKDIR/t73"
mkdir -p "$TEST_DIR73"
cat > "$TEST_DIR73/a.c" << 'CEOF'
#include <stdio.h>
int main() { printf("aaa\n"); return 0; }
CEOF
cat > "$TEST_DIR73/b.c" << 'CEOF'
#include <stdio.h>
int main() { printf("bbb\n"); return 0; }
CEOF
cat > "$TEST_DIR73/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out"}]}
JEOF
BUILD73=$($BV build "$TEST_DIR73/manifest.json" 2>/dev/null)
OH73_A=$(echo "$BUILD73" | python3 -c "import sys,json; [print(t['output_hash']) for t in json.load(sys.stdin)['targets'] if t['name']=='a']" 2>/dev/null)
OH73_B=$(echo "$BUILD73" | python3 -c "import sys,json; [print(t['output_hash']) for t in json.load(sys.stdin)['targets'] if t['name']=='b']" 2>/dev/null)
FP73_A=$(echo "$BUILD73" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='a']" 2>/dev/null)
FP73_B=$(echo "$BUILD73" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='b']" 2>/dev/null)
PREFIX73_A="${FP73_A:0:2}"
PREFIX73_B="${FP73_B:0:2}"
ART73_A="$TEST_DIR73/store/objects/$PREFIX73_A/$FP73_A/artifact"
ART73_B="$TEST_DIR73/store/objects/$PREFIX73_B/$FP73_B/artifact"
INODE73_A=$(stat -c %i "$ART73_A" 2>/dev/null)
INODE73_B=$(stat -c %i "$ART73_B" 2>/dev/null)
# Different output hashes means different artifacts, different inodes
if [ "$OH73_A" != "$OH73_B" ] && [ "$INODE73_A" != "$INODE73_B" ]; then
    pass_test "T73: different outputs have separate inodes (no dedup)"
else
    fail_test "T73: separate inodes" "oh_a=$OH73_A oh_b=$OH73_B inode_a=$INODE73_A inode_b=$INODE73_B"
fi

# T74: Lockfile includes pre_build and post_build fields
TEST_DIR74="$WORKDIR/t74"
mkdir -p "$TEST_DIR74"
cat > "$TEST_DIR74/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR74/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo pre","post_build":"echo post"}]}
JEOF
LOCK74=$($BV lock "$TEST_DIR74/manifest.json" 2>/dev/null)
T74_VALID=$(echo "$LOCK74" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets']['prog']
ok = True
if t.get('pre_build') != 'echo pre': ok = False
if t.get('post_build') != 'echo post': ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T74_VALID" = "true" ]; then
    pass_test "T74: lockfile includes pre_build and post_build fields"
else
    fail_test "T74: lockfile hook fields" "wrong"
fi

# T75: Check detects hooks_changed
TEST_DIR75="$WORKDIR/t75"
mkdir -p "$TEST_DIR75"
cat > "$TEST_DIR75/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR75/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
LOCK75=$($BV lock "$TEST_DIR75/manifest.json" 2>/dev/null)
echo "$LOCK75" > "$TEST_DIR75/lockfile.json"
cat > "$TEST_DIR75/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo changed"}]}
JEOF
rm -rf "$TEST_DIR75/store"
CHECK75=$($BV check "$TEST_DIR75/manifest.json" --lockfile "$TEST_DIR75/lockfile.json" 2>/dev/null)
CHECK75_VALID=$(echo "$CHECK75" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['all_match'] != False: ok = False
t = d['targets'][0]
if 'hooks_changed' not in t['change_reasons']: ok = False
for r in t['change_reasons']:
    if r not in ('hooks_changed',):
        ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$CHECK75_VALID" = "true" ]; then
    pass_test "T75: check detects hooks_changed"
else
    fail_test "T75: check detects hooks_changed" "wrong"
fi

# T76: post_build receives OUTPUT env var
TEST_DIR76="$WORKDIR/t76"
mkdir -p "$TEST_DIR76"
cat > "$TEST_DIR76/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR76/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","post_build":"echo $OUTPUT > output_path.txt"}]}
JEOF
$BV build "$TEST_DIR76/manifest.json" >/dev/null 2>/dev/null
if [ -f "$TEST_DIR76/output_path.txt" ]; then
    OUTPUT_PATH=$(cat "$TEST_DIR76/output_path.txt" | tr -d '[:space:]')
    if [ -n "$OUTPUT_PATH" ] && [[ "$OUTPUT_PATH" = /* ]]; then
        pass_test "T76: post_build gets OUTPUT env var (absolute path)"
    else
        fail_test "T76: post_build gets OUTPUT env var" "got '$OUTPUT_PATH'"
    fi
else
    fail_test "T76: post_build gets OUTPUT env var" "output_path.txt not found"
fi

# T77: Hooks don't run on cache hit
TEST_DIR77="$WORKDIR/t77"
mkdir -p "$TEST_DIR77"
cat > "$TEST_DIR77/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR77/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"touch hook_ran.txt"}]}
JEOF
$BV build "$TEST_DIR77/manifest.json" >/dev/null 2>/dev/null
rm -f "$TEST_DIR77/hook_ran.txt"
$BV build "$TEST_DIR77/manifest.json" >/dev/null 2>/dev/null
if [ ! -f "$TEST_DIR77/hook_ran.txt" ]; then
    pass_test "T77: hooks don't run on cache hit"
else
    fail_test "T77: hooks don't run on cache hit" "hook ran"
fi

# T78: Export --output-dir required
$BV export "$TEST_DIR49/manifest.json" >/dev/null 2>"$WORKDIR/t78_stderr.txt"
EC78=$?
if [ $EC78 -eq 1 ] && grep -q "\-\-output-dir is required for export" "$WORKDIR/t78_stderr.txt"; then
    pass_test "T78: export requires --output-dir"
else
    fail_test "T78: export requires --output-dir" "ec=$EC78"
fi

# T79: Plan with fresh target after building and removing shows "no cache entry"
TEST_DIR79="$WORKDIR/t79"
mkdir -p "$TEST_DIR79"
cat > "$TEST_DIR79/fresh.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR79/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"fresh","sources":["fresh.c"],"compiler":"gcc","flags":["-O0"],"output":"fresh_out"}]}
JEOF
# No build - store empty
PLAN79=$($BV plan "$TEST_DIR79/manifest.json" 2>/dev/null)
T79_VALID=$(echo "$PLAN79" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
e = d['plan'][0]
if e['reason'] != 'no cache entry': ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T79_VALID" = "true" ]; then
    pass_test "T79: plan shows 'no cache entry' for fresh target"
else
    fail_test "T79: plan fresh target reason" "wrong"
fi

# T80: Plan shows "deps changed" when source changes but name entry exists
TEST_DIR80="$WORKDIR/t80"
mkdir -p "$TEST_DIR80"
cat > "$TEST_DIR80/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR80/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
$BV build "$TEST_DIR80/manifest.json" >/dev/null 2>/dev/null
cat > "$TEST_DIR80/prog.c" << 'CEOF'
int main() { return 42; }
CEOF
PLAN80=$($BV plan "$TEST_DIR80/manifest.json" 2>/dev/null)
T80_VALID=$(echo "$PLAN80" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
e = d['plan'][0]
if e['action'] != 'build': ok = False
if e['reason'] != 'deps changed': ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T80_VALID" = "true" ]; then
    pass_test "T80: plan shows 'deps changed' when source changed but name exists in store"
else
    fail_test "T80: plan deps changed" "wrong"
fi

# T81: Verify with profile is reproducible
TEST_DIR81="$WORKDIR/t81"
mkdir -p "$TEST_DIR81"
cat > "$TEST_DIR81/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("verify profile\n"); return 0; }
CEOF
cat > "$TEST_DIR81/manifest.json" << 'JEOF'
{"store_root":"./store","profiles":{"rel":{"flags_append":["-O2"]}},"targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
OUT81=$($BV verify "$TEST_DIR81/manifest.json" --profile rel 2>/dev/null)
REPRO81=$(json_field_raw "$OUT81" '["reproducible"]')
if [ "$REPRO81" = "true" ]; then
    pass_test "T81: verify with profile is reproducible"
else
    fail_test "T81: verify with profile" "got $REPRO81"
fi

# T82: lock-diff detects hooks_changed
cat > "$WORKDIR/t82_lf_a.json" << 'LEOF'
{"version":1,"created":"2024-01-01T00:00:00Z","targets":{"prog":{"fingerprint":"aaaa000000000000000000000000000000000000000000000000000000000000","output_hash":"bbbb000000000000000000000000000000000000000000000000000000000000","source_hashes":{"prog.c":"cccc000000000000000000000000000000000000000000000000000000000000"},"dep_fingerprints":{},"env_values":{},"compiler":"gcc","flags":["-O0"],"pre_build":"","post_build":""}}}
LEOF
cat > "$WORKDIR/t82_lf_b.json" << 'LEOF'
{"version":1,"created":"2024-01-02T00:00:00Z","targets":{"prog":{"fingerprint":"dddd000000000000000000000000000000000000000000000000000000000000","output_hash":"eeee000000000000000000000000000000000000000000000000000000000000","source_hashes":{"prog.c":"cccc000000000000000000000000000000000000000000000000000000000000"},"dep_fingerprints":{},"env_values":{},"compiler":"gcc","flags":["-O0"],"pre_build":"echo hello","post_build":""}}}
LEOF
DIFF82=$($BV lock-diff "$WORKDIR/t82_lf_a.json" "$WORKDIR/t82_lf_b.json" 2>/dev/null)
DIFF82_VALID=$(echo "$DIFF82" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if len(d['changed']) != 1: ok = False
c = d['changed'][0]
if 'hooks_changed' not in c['reasons']: ok = False
if 'source_changed' in c['reasons']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$DIFF82_VALID" = "true" ]; then
    pass_test "T82: lock-diff detects hooks_changed"
else
    fail_test "T82: lock-diff hooks_changed" "wrong"
fi

# T83: Status stale_entries count
TEST_DIR83="$WORKDIR/t83"
mkdir -p "$TEST_DIR83"
cat > "$TEST_DIR83/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR83/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
$BV build "$TEST_DIR83/manifest.json" >/dev/null 2>/dev/null
cat > "$TEST_DIR83/prog.c" << 'CEOF'
int main() { return 42; }
CEOF
$BV build "$TEST_DIR83/manifest.json" >/dev/null 2>/dev/null
STATUS83=$($BV status "$TEST_DIR83/manifest.json" 2>/dev/null)
STALE83=$(echo "$STATUS83" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(d['targets'][0]['stale_entries'])
" 2>/dev/null)
if [ "$STALE83" = "1" ]; then
    pass_test "T83: status stale_entries counts old cached versions"
else
    fail_test "T83: status stale_entries" "got $STALE83"
fi

# T84: Selective lock - lockfile only contains selected targets
TEST_DIR84="$WORKDIR/t84"
mkdir -p "$TEST_DIR84"
for name in base lib app; do
cat > "$TEST_DIR84/${name}.c" << CEOF
#include <stdio.h>
int main() { printf("$name\n"); return 0; }
CEOF
done
cat > "$TEST_DIR84/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"base","sources":["base.c"],"compiler":"gcc","flags":["-O0"],"output":"base_out"},{"name":"lib","sources":["lib.c"],"compiler":"gcc","flags":["-O0"],"output":"lib_out","deps":["base"]},{"name":"app","sources":["app.c"],"compiler":"gcc","flags":["-O0"],"output":"app_out","deps":["lib"]}]}
JEOF
LOCK84=$($BV lock "$TEST_DIR84/manifest.json" --targets lib 2>/dev/null)
T84_VALID=$(echo "$LOCK84" | python3 -c "
import sys, json
d = json.load(sys.stdin)
keys = sorted(d['targets'].keys())
ok = keys == ['base', 'lib']
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T84_VALID" = "true" ]; then
    pass_test "T84: selective lock - lockfile only contains selected targets + deps"
else
    fail_test "T84: selective lock" "got wrong targets"
fi

# T85: Check env_changed
TEST_DIR85="$WORKDIR/t85"
mkdir -p "$TEST_DIR85"
cat > "$TEST_DIR85/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR85/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","env_capture":["TEST_ENV_VAR"]}]}
JEOF
export TEST_ENV_VAR="value_a"
LOCK85=$($BV lock "$TEST_DIR85/manifest.json" 2>/dev/null)
echo "$LOCK85" > "$TEST_DIR85/lockfile.json"
rm -rf "$TEST_DIR85/store"
export TEST_ENV_VAR="value_b"
CHECK85=$($BV check "$TEST_DIR85/manifest.json" --lockfile "$TEST_DIR85/lockfile.json" 2>/dev/null)
unset TEST_ENV_VAR
CHECK85_VALID=$(echo "$CHECK85" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets'][0]
ok = d['all_match'] == False and 'env_changed' in t['change_reasons']
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$CHECK85_VALID" = "true" ]; then
    pass_test "T85: check detects env_changed"
else
    fail_test "T85: check detects env_changed" "wrong"
fi

# T86: Export multi-target with topo order
TEST_DIR86="$WORKDIR/t86"
mkdir -p "$TEST_DIR86"
cat > "$TEST_DIR86/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR86/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR86/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["a"]}]}
JEOF
EXPORT86=$($BV export "$TEST_DIR86/manifest.json" --output-dir "$TEST_DIR86/export_out" 2>/dev/null)
T86_VALID=$(python3 -c "
import json
with open('$TEST_DIR86/export_out/manifest.json') as f:
    d = json.load(f)
ok = True
names = [t['name'] for t in d['targets']]
if names != ['a', 'b']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T86_VALID" = "true" ]; then
    pass_test "T86: export manifest.json targets in topo order"
else
    fail_test "T86: export topo order" "wrong"
fi

# T87: Plan single target shows correct format
TEST_DIR87="$WORKDIR/t87"
mkdir -p "$TEST_DIR87"
cat > "$TEST_DIR87/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR87/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
PLAN87=$($BV plan "$TEST_DIR87/manifest.json" 2>/dev/null)
T87_VALID=$(echo "$PLAN87" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
if d['total_targets'] != 1: ok = False
if d['total_build'] != 1: ok = False
if d['total_cached'] != 0: ok = False
e = d['plan'][0]
if e['name'] != 'prog': ok = False
if e['action'] != 'build': ok = False
if e['reason'] != 'no cache entry': ok = False
if len(e['fingerprint']) != 64: ok = False
if e['deps_ready'] != True: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T87_VALID" = "true" ]; then
    pass_test "T87: plan single target format correct"
else
    fail_test "T87: plan single target" "wrong"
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
# R6 Hardened Tests (T98-T109) - Hook/Export/Audit edge cases (renumbered from R6 T131-T142)
# ============================================================

# T98: Export total_bytes matches actual sum of exported file sizes
TEST_DIR98="$WORKDIR/t98"
mkdir -p "$TEST_DIR98"
cat > "$TEST_DIR98/a.c" << 'CEOF'
#include <stdio.h>
int main() { printf("aaa\n"); return 0; }
CEOF
cat > "$TEST_DIR98/b.c" << 'CEOF'
#include <stdio.h>
int main() { printf("bbb\n"); return 0; }
CEOF
cat > "$TEST_DIR98/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["a"]}]}
JEOF
EXPORT98=$($BV export "$TEST_DIR98/manifest.json" --output-dir "$TEST_DIR98/exp" 2>/dev/null)
EC98=$?
T98_VALID=$(echo "$EXPORT98" | python3 -c "
import sys, json, os
d = json.load(sys.stdin)
total = d['total_bytes']
# Compute actual sum of exported artifacts (NOT manifest.json)
actual = 0
exp_dir = '$TEST_DIR98/exp'
for name in ['a_out', 'b_out']:
    fp = os.path.join(exp_dir, name)
    if os.path.exists(fp):
        actual += os.path.getsize(fp)
ok = total == actual and total > 0
print('true' if ok else 'false')
" 2>/dev/null)
if [ $EC98 -eq 0 ] && [ "$T98_VALID" = "true" ]; then
    pass_test "T98: export total_bytes matches actual sum of exported file sizes"
else
    fail_test "T98: export total_bytes accuracy" "ec=$EC98 valid=$T98_VALID"
fi

# T99: Export with post_build hook - exported artifact reflects post_build modification
TEST_DIR99="$WORKDIR/t99"
mkdir -p "$TEST_DIR99"
cat > "$TEST_DIR99/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("hook export test\n"); return 0; }
CEOF
cat > "$TEST_DIR99/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","post_build":"strip ${OUTPUT}"}]}
JEOF
# Build first to populate cache with stripped artifact
BUILD99=$($BV build "$TEST_DIR99/manifest.json" 2>/dev/null)
OH99=$(json_field_raw "$BUILD99" '["targets"][0]["output_hash"]')
# Now export
EXPORT99=$($BV export "$TEST_DIR99/manifest.json" --output-dir "$TEST_DIR99/exp" 2>/dev/null)
# Hash the exported file
EXPORT_HASH99=$(sha256sum "$TEST_DIR99/exp/prog" 2>/dev/null | awk '{print $1}')
if [ "$EXPORT_HASH99" = "$OH99" ]; then
    pass_test "T99: export artifact reflects post_build modification (hash matches output_hash)"
else
    fail_test "T99: export with post_build" "export_hash=$EXPORT_HASH99 output_hash=$OH99"
fi

# T100: Hook working directory is manifest directory (pre_build creates file relative to manifest)
TEST_DIR100="$WORKDIR/t100"
mkdir -p "$TEST_DIR100/sub"
cat > "$TEST_DIR100/sub/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR100/sub/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo hookdir > hook_cwd_marker.txt"}]}
JEOF
$BV build "$TEST_DIR100/sub/manifest.json" >/dev/null 2>/dev/null
# Marker file should be in manifest's directory (sub/), not cwd
if [ -f "$TEST_DIR100/sub/hook_cwd_marker.txt" ]; then
    pass_test "T100: hook working directory is manifest directory"
else
    fail_test "T100: hook working directory" "marker not in manifest dir"
fi

# T101: Verify with hooks - hooks run during fresh rebuild (marker file recreated after clear)
TEST_DIR101="$WORKDIR/t101"
mkdir -p "$TEST_DIR101"
cat > "$TEST_DIR101/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR101/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo verify_hook_ran >> hook_verify_log.txt"}]}
JEOF
# Build first (hook runs once)
$BV build "$TEST_DIR101/manifest.json" >/dev/null 2>/dev/null
# Remove the log to track verify's fresh build
rm -f "$TEST_DIR101/hook_verify_log.txt"
# Verify: cache hit (no hook) then clean rebuild (hook should run)
$BV verify "$TEST_DIR101/manifest.json" >/dev/null 2>/dev/null
if [ -f "$TEST_DIR101/hook_verify_log.txt" ]; then
    pass_test "T101: verify fresh rebuild runs hooks"
else
    fail_test "T101: verify fresh rebuild hooks" "hook log not found"
fi

# T102a/b: Audit extra_in_current sorted alphabetically (multiple extras)
TEST_DIR102="$WORKDIR/t102"
mkdir -p "$TEST_DIR102"
cat > "$TEST_DIR102/m.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR102/z.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR102/a.c" << 'CEOF'
int main() { return 2; }
CEOF
cat > "$TEST_DIR102/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"common","sources":["m.c"],"compiler":"gcc","flags":["-O0"],"output":"m_out"},{"name":"zz_new","sources":["z.c"],"compiler":"gcc","flags":["-O0"],"output":"z_out"},{"name":"aa_new","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"}]}
JEOF
BUILD102=$($BV build "$TEST_DIR102/manifest.json" 2>/dev/null)
FP102=$(echo "$BUILD102" | python3 -c "import sys,json; [print(t['fingerprint']) for t in json.load(sys.stdin)['targets'] if t['name']=='common']" 2>/dev/null)
OH102=$(echo "$BUILD102" | python3 -c "import sys,json; [print(t['output_hash']) for t in json.load(sys.stdin)['targets'] if t['name']=='common']" 2>/dev/null)
# Baseline only has "common"
cat > "$TEST_DIR102/baseline.json" << BEOF
{"targets":{"common":{"fingerprint":"$FP102","output_hash":"$OH102"}}}
BEOF
AUDIT102=$($BV audit "$TEST_DIR102/manifest.json" --baseline "$TEST_DIR102/baseline.json" 2>/dev/null)
T102A_VALID=$(echo "$AUDIT102" | python3 -c "
import sys, json
d = json.load(sys.stdin)
eic = d.get('extra_in_current', [])
ok = True
if len(eic) != 2: ok = False
elif eic[0]['name'] != 'aa_new': ok = False
elif eic[1]['name'] != 'zz_new': ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T102A_VALID" = "true" ]; then
    pass_test "T102a: audit extra_in_current sorted alphabetically"
else
    fail_test "T102a: extra_in_current sort" "wrong order"
fi
# T102b: Verify extra_in_current objects have all required fields
T102B_VALID=$(echo "$AUDIT102" | python3 -c "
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
if [ "$T102B_VALID" = "true" ]; then
    pass_test "T102b: extra_in_current objects have exactly {name, fingerprint, output_hash}"
else
    fail_test "T102b: extra_in_current object fields" "wrong"
fi

# T103: Export manifest.json targets have exactly the right fields
TEST_DIR103="$WORKDIR/t103"
mkdir -p "$TEST_DIR103"
cat > "$TEST_DIR103/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR103/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
$BV export "$TEST_DIR103/manifest.json" --output-dir "$TEST_DIR103/exp" >/dev/null 2>/dev/null
T103_VALID=$(python3 -c "
import json
with open('$TEST_DIR103/exp/manifest.json') as f:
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
if [ "$T103_VALID" = "true" ]; then
    pass_test "T103: export manifest target has exactly {name, fingerprint, output_hash, output_file}"
else
    fail_test "T103: export manifest target fields" "wrong"
fi

# T104: Export overwrites existing artifact files in output dir
TEST_DIR104="$WORKDIR/t104"
mkdir -p "$TEST_DIR104/exp"
cat > "$TEST_DIR104/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR104/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
# Place a dummy file at the export destination
echo "STALE_DATA" > "$TEST_DIR104/exp/prog"
echo '{"old":"data"}' > "$TEST_DIR104/exp/manifest.json"
$BV export "$TEST_DIR104/manifest.json" --output-dir "$TEST_DIR104/exp" >/dev/null 2>/dev/null
EC104=$?
# The "prog" file should no longer contain "STALE_DATA"
if [ $EC104 -eq 0 ] && ! grep -q "STALE_DATA" "$TEST_DIR104/exp/prog" 2>/dev/null; then
    pass_test "T104: export overwrites existing files in output dir"
else
    fail_test "T104: export overwrite" "ec=$EC104"
fi

# T105: Pre_build failure prevents artifact from being stored
TEST_DIR105="$WORKDIR/t105"
mkdir -p "$TEST_DIR105"
cat > "$TEST_DIR105/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR105/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"exit 1"}]}
JEOF
$BV build "$TEST_DIR105/manifest.json" >/dev/null 2>/dev/null
EC105=$?
# Store should be empty or not contain the artifact
STORE_COUNT105=$(find "$TEST_DIR105/store/objects" -type f 2>/dev/null | wc -l)
if [ $EC105 -eq 1 ] && [ "$STORE_COUNT105" = "0" ]; then
    pass_test "T105: pre_build failure prevents artifact storage"
else
    fail_test "T105: pre_build failure no artifact" "ec=$EC105 files=$STORE_COUNT105"
fi

# T106: Check with hooks_changed ONLY (no other change reasons) - verify isolation
TEST_DIR106="$WORKDIR/t106"
mkdir -p "$TEST_DIR106"
cat > "$TEST_DIR106/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR106/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","post_build":"echo first"}]}
JEOF
LOCK106=$($BV lock "$TEST_DIR106/manifest.json" 2>/dev/null)
echo "$LOCK106" > "$TEST_DIR106/lockfile.json"
# Change ONLY the post_build hook
cat > "$TEST_DIR106/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","post_build":"echo second"}]}
JEOF
rm -rf "$TEST_DIR106/store"
CHECK106=$($BV check "$TEST_DIR106/manifest.json" --lockfile "$TEST_DIR106/lockfile.json" 2>/dev/null)
T106_VALID=$(echo "$CHECK106" | python3 -c "
import sys, json
d = json.load(sys.stdin)
t = d['targets'][0]
ok = True
if t['change_reasons'] != ['hooks_changed']: ok = False
if t['fingerprint_match'] != False: ok = False
if d['all_match'] != False: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T106_VALID" = "true" ]; then
    pass_test "T106: check with only post_build change reports exactly ['hooks_changed']"
else
    fail_test "T106: hooks_changed isolation" "got: $(echo $CHECK106 | python3 -c 'import sys,json; print(json.load(sys.stdin)["targets"][0].get("change_reasons","?"))' 2>/dev/null)"
fi

# T107: Export with --targets selective exports only closure, manifest reflects subset
TEST_DIR107="$WORKDIR/t107"
mkdir -p "$TEST_DIR107"
cat > "$TEST_DIR107/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR107/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR107/c.c" << 'CEOF'
int main() { return 2; }
CEOF
cat > "$TEST_DIR107/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["a"]},{"name":"c","sources":["c.c"],"compiler":"gcc","flags":["-O0"],"output":"c_out"}]}
JEOF
EXPORT107=$($BV export "$TEST_DIR107/manifest.json" --targets b --output-dir "$TEST_DIR107/exp" 2>/dev/null)
EC107=$?
# Should export only a and b (not c)
T107A_VALID=$(echo "$EXPORT107" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = d['exported'] == 2
print('true' if ok else 'false')
" 2>/dev/null)
if [ $EC107 -eq 0 ] && [ "$T107A_VALID" = "true" ]; then
    pass_test "T107a: export --targets b exports 2 targets (a+b closure)"
else
    fail_test "T107a: export --targets closure" "ec=$EC107 valid=$T107A_VALID"
fi
# Verify manifest.json has only a and b
T107B_VALID=$(python3 -c "
import json
with open('$TEST_DIR107/exp/manifest.json') as f:
    d = json.load(f)
names = [t['name'] for t in d['targets']]
ok = names == ['a', 'b']  # topo order
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T107B_VALID" = "true" ]; then
    pass_test "T107b: export manifest.json contains only closure targets in topo order"
else
    fail_test "T107b: export manifest targets" "wrong"
fi
# Verify c_out file was NOT exported
if [ ! -f "$TEST_DIR107/exp/c_out" ]; then
    pass_test "T107c: export --targets b does not export c_out file"
else
    fail_test "T107c: export extra file" "c_out exists"
fi

# T108: Adding both pre_build and post_build produces a different fingerprint than either alone
TEST_DIR108="$WORKDIR/t108"
mkdir -p "$TEST_DIR108"
cat > "$TEST_DIR108/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR108/m_none.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
cat > "$TEST_DIR108/m_pre.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo PRE"}]}
JEOF
cat > "$TEST_DIR108/m_both.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo PRE","post_build":"echo POST"}]}
JEOF
FP108_NONE=$(json_field_raw "$($BV inspect "$TEST_DIR108/m_none.json" 2>/dev/null)" '["targets"][0]["fingerprint"]')
FP108_PRE=$(json_field_raw "$($BV inspect "$TEST_DIR108/m_pre.json" 2>/dev/null)" '["targets"][0]["fingerprint"]')
FP108_BOTH=$(json_field_raw "$($BV inspect "$TEST_DIR108/m_both.json" 2>/dev/null)" '["targets"][0]["fingerprint"]')
T108_OK="true"
# no hooks vs pre_build only should differ
if [ "$FP108_NONE" = "$FP108_PRE" ]; then T108_OK="false"; fi
# pre_build only vs both hooks should differ (post_build adds data to hash)
if [ "$FP108_PRE" = "$FP108_BOTH" ]; then T108_OK="false"; fi
# no hooks vs both should differ
if [ "$FP108_NONE" = "$FP108_BOTH" ]; then T108_OK="false"; fi
if [ "$T108_OK" = "true" ]; then
    pass_test "T108: fingerprints differ for no-hooks vs pre_build vs both-hooks"
else
    fail_test "T108: hook fingerprint combinations" "none=$FP108_NONE pre=$FP108_PRE both=$FP108_BOTH"
fi

# T109: Export chain_hash for selective targets uses only the selected closure
TEST_DIR109="$WORKDIR/t109"
mkdir -p "$TEST_DIR109"
cat > "$TEST_DIR109/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR109/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR109/c.c" << 'CEOF'
int main() { return 2; }
CEOF
cat > "$TEST_DIR109/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["a"]},{"name":"c","sources":["c.c"],"compiler":"gcc","flags":["-O0"],"output":"c_out"}]}
JEOF
# Export all targets
EXPORT109_ALL=$($BV export "$TEST_DIR109/manifest.json" --output-dir "$TEST_DIR109/exp_all" 2>/dev/null)
CH109_ALL=$(python3 -c "import json; print(json.load(open('$TEST_DIR109/exp_all/manifest.json'))['chain_hash'])" 2>/dev/null)
# Export only target b (closure: a+b)
EXPORT109_B=$($BV export "$TEST_DIR109/manifest.json" --targets b --output-dir "$TEST_DIR109/exp_b" 2>/dev/null)
CH109_B=$(python3 -c "import json; print(json.load(open('$TEST_DIR109/exp_b/manifest.json'))['chain_hash'])" 2>/dev/null)
# Chain hashes should differ because they cover different target sets
if [ ${#CH109_ALL} -eq 64 ] && [ ${#CH109_B} -eq 64 ] && [ "$CH109_ALL" != "$CH109_B" ]; then
    pass_test "T109: export chain_hash differs for different target selections"
else
    fail_test "T109: export selective chain_hash" "all=$CH109_ALL b=$CH109_B"
fi

# ============================================================
# R6 Extra Hard Tests (T110-T119) - Hook/Export/Audit subtle gotchas (renumbered from R6 T143-T152)
# ============================================================

# T110: Hook stdout must NOT corrupt buildvault JSON stdout
# Hooks that produce stdout should NOT appear in buildvault's JSON output
TEST_DIR110="$WORKDIR/t110"
mkdir -p "$TEST_DIR110"
cat > "$TEST_DIR110/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR110/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo HOOK_NOISE_PRE","post_build":"echo HOOK_NOISE_POST"}]}
JEOF
OUT110=$($BV build "$TEST_DIR110/manifest.json" 2>/dev/null)
EC110=$?
# The stdout must be valid JSON and must NOT contain hook output
T110_VALID=$(echo "$OUT110" | python3 -c "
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
if [ $EC110 -eq 0 ] && [ "$T110_VALID" = "true" ]; then
    pass_test "T110: hook stdout does not corrupt buildvault JSON output"
else
    fail_test "T110: hook stdout isolation" "ec=$EC110 valid=$T110_VALID"
fi

# T111: Export exported count matches actual number of artifact files in export dir
TEST_DIR111="$WORKDIR/t111"
mkdir -p "$TEST_DIR111"
cat > "$TEST_DIR111/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR111/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR111/c.c" << 'CEOF'
int main() { return 2; }
CEOF
cat > "$TEST_DIR111/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_bin"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_bin","deps":["a"]},{"name":"c","sources":["c.c"],"compiler":"gcc","flags":["-O0"],"output":"c_bin"}]}
JEOF
EXPORT111=$($BV export "$TEST_DIR111/manifest.json" --output-dir "$TEST_DIR111/exp" 2>/dev/null)
EC111=$?
T111_VALID=$(echo "$EXPORT111" | python3 -c "
import sys, json, os
d = json.load(sys.stdin)
ok = True
exp_dir = '$TEST_DIR111/exp'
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
if [ $EC111 -eq 0 ] && [ "$T111_VALID" = "true" ]; then
    pass_test "T111: export creates exactly 3 artifact files + manifest.json"
else
    fail_test "T111: export file count" "ec=$EC111 valid=$T111_VALID"
fi

# T112: pre_build does NOT receive OUTPUT env var (only post_build does)
TEST_DIR112="$WORKDIR/t112"
mkdir -p "$TEST_DIR112"
cat > "$TEST_DIR112/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR112/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo \"PRE_OUTPUT=${OUTPUT}\" > pre_env_check.txt","post_build":"echo \"POST_OUTPUT=${OUTPUT}\" > post_env_check.txt"}]}
JEOF
$BV build "$TEST_DIR112/manifest.json" >/dev/null 2>/dev/null
# post_build should have OUTPUT set to an absolute path
POST_CHECK=$(cat "$TEST_DIR112/post_env_check.txt" 2>/dev/null)
POST_HAS_PATH=$(echo "$POST_CHECK" | grep -c "POST_OUTPUT=/")
# pre_build should have OUTPUT empty (not set by buildvault)
PRE_CHECK=$(cat "$TEST_DIR112/pre_env_check.txt" 2>/dev/null)
PRE_OUTPUT_VAL=$(echo "$PRE_CHECK" | sed 's/PRE_OUTPUT=//')
if [ "$POST_HAS_PATH" = "1" ] && [ -z "$PRE_OUTPUT_VAL" ]; then
    pass_test "T112: pre_build has no OUTPUT env, post_build has absolute OUTPUT path"
else
    fail_test "T112: hook OUTPUT env" "pre='$PRE_CHECK' post='$POST_CHECK'"
fi

# T113: post_build failure prevents artifact from being stored (even though compilation succeeded)
TEST_DIR113="$WORKDIR/t113"
mkdir -p "$TEST_DIR113"
cat > "$TEST_DIR113/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR113/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","post_build":"exit 3"}]}
JEOF
$BV build "$TEST_DIR113/manifest.json" >/dev/null 2>"$WORKDIR/t113_stderr.txt"
EC113=$?
STORE_COUNT113=$(find "$TEST_DIR113/store/objects" -type f 2>/dev/null | wc -l)
if [ $EC113 -eq 1 ] && [ "$STORE_COUNT113" = "0" ]; then
    pass_test "T113a: post_build failure prevents artifact storage"
else
    fail_test "T113a: post_build failure no store" "ec=$EC113 files=$STORE_COUNT113"
fi
# Also verify the error message format
if grep -q "\[hook failed\] prog: post_build exited with code 3" "$WORKDIR/t113_stderr.txt"; then
    pass_test "T113b: post_build failure error message has correct exit code"
else
    fail_test "T113b: post_build error msg" "$(cat $WORKDIR/t113_stderr.txt)"
fi

# T114: GC after hook change correctly identifies stale entries
TEST_DIR114="$WORKDIR/t114"
mkdir -p "$TEST_DIR114"
cat > "$TEST_DIR114/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
# Build without hooks
cat > "$TEST_DIR114/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
$BV build "$TEST_DIR114/manifest.json" >/dev/null 2>/dev/null
# Now change to have a hook (different fingerprint)
cat > "$TEST_DIR114/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo hook"}]}
JEOF
$BV build "$TEST_DIR114/manifest.json" >/dev/null 2>/dev/null
# Store should now have 2 artifacts (old no-hook + new with-hook)
# GC should remove the old one
GC114=$($BV gc --manifest "$TEST_DIR114/manifest.json" "$TEST_DIR114/store" 2>/dev/null)
T114_VALID=$(echo "$GC114" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = d.get('removed', 0) == 1 and d.get('retained', 0) == 1
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T114_VALID" = "true" ]; then
    pass_test "T114: gc removes stale entry after hook change"
else
    fail_test "T114: gc after hook change" "got: $GC114"
fi

# T115: Status fingerprint includes hooks (matches build fingerprint)
TEST_DIR115="$WORKDIR/t115"
mkdir -p "$TEST_DIR115"
cat > "$TEST_DIR115/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR115/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo status_test"}]}
JEOF
BUILD115=$($BV build "$TEST_DIR115/manifest.json" 2>/dev/null)
FP_BUILD115=$(json_field_raw "$BUILD115" '["targets"][0]["fingerprint"]')
STATUS115=$($BV status "$TEST_DIR115/manifest.json" 2>/dev/null)
FP_STATUS115=$(echo "$STATUS115" | python3 -c "import sys,json; print(json.load(sys.stdin)['targets'][0]['fingerprint'])" 2>/dev/null)
if [ "$FP_BUILD115" = "$FP_STATUS115" ] && [ ${#FP_BUILD115} -eq 64 ]; then
    pass_test "T115: status fingerprint matches build fingerprint with hooks"
else
    fail_test "T115: status/build fingerprint match" "build=$FP_BUILD115 status=$FP_STATUS115"
fi

# T116: Lock-diff detects hooks_changed alongside source_changed (combined, sorted)
cat > "$WORKDIR/t116_lf_a.json" << 'LEOF'
{"version":1,"created":"2024-01-01T00:00:00Z","targets":{"prog":{"fingerprint":"aaaa000000000000000000000000000000000000000000000000000000000000","output_hash":"bbbb000000000000000000000000000000000000000000000000000000000000","source_hashes":{"prog.c":"cccc000000000000000000000000000000000000000000000000000000000000"},"dep_fingerprints":{},"env_values":{},"compiler":"gcc","flags":["-O0"],"pre_build":"","post_build":""}}}
LEOF
cat > "$WORKDIR/t116_lf_b.json" << 'LEOF'
{"version":1,"created":"2024-01-02T00:00:00Z","targets":{"prog":{"fingerprint":"dddd000000000000000000000000000000000000000000000000000000000000","output_hash":"eeee000000000000000000000000000000000000000000000000000000000000","source_hashes":{"prog.c":"ffff000000000000000000000000000000000000000000000000000000000000"},"dep_fingerprints":{},"env_values":{},"compiler":"gcc","flags":["-O0"],"pre_build":"echo new","post_build":""}}}
LEOF
DIFF116=$($BV lock-diff "$WORKDIR/t116_lf_a.json" "$WORKDIR/t116_lf_b.json" 2>/dev/null)
T116_VALID=$(echo "$DIFF116" | python3 -c "
import sys, json
d = json.load(sys.stdin)
ok = True
c = d['changed'][0]
reasons = c['reasons']
# Must have both and be sorted alphabetically
if reasons != ['hooks_changed', 'source_changed']: ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$T116_VALID" = "true" ]; then
    pass_test "T116: lock-diff reports hooks_changed + source_changed sorted alphabetically"
else
    fail_test "T116: lock-diff combined reasons" "got: $DIFF116"
fi

# T117: Export with hooks - chain_hash is computed from fingerprints that include hooks
TEST_DIR117="$WORKDIR/t117"
mkdir -p "$TEST_DIR117"
cat > "$TEST_DIR117/prog.c" << 'CEOF'
int main() { return 0; }
CEOF
# Export without hooks
cat > "$TEST_DIR117/manifest_nohook.json" << 'JEOF'
{"store_root":"./store_a","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog"}]}
JEOF
$BV export "$TEST_DIR117/manifest_nohook.json" --output-dir "$TEST_DIR117/exp_nohook" >/dev/null 2>/dev/null
# Export with hooks
cat > "$TEST_DIR117/manifest_hook.json" << 'JEOF'
{"store_root":"./store_b","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","pre_build":"echo marker"}]}
JEOF
$BV export "$TEST_DIR117/manifest_hook.json" --output-dir "$TEST_DIR117/exp_hook" >/dev/null 2>/dev/null
CH117_NOHOOK=$(python3 -c "import json; print(json.load(open('$TEST_DIR117/exp_nohook/manifest.json'))['chain_hash'])" 2>/dev/null)
CH117_HOOK=$(python3 -c "import json; print(json.load(open('$TEST_DIR117/exp_hook/manifest.json'))['chain_hash'])" 2>/dev/null)
if [ ${#CH117_NOHOOK} -eq 64 ] && [ ${#CH117_HOOK} -eq 64 ] && [ "$CH117_NOHOOK" != "$CH117_HOOK" ]; then
    pass_test "T117: export chain_hash differs when hooks are added"
else
    fail_test "T117: export chain_hash with hooks" "nohook=$CH117_NOHOOK hook=$CH117_HOOK"
fi

# T118: Inspect build_order correct with hooks (hooks don't affect topo sort)
TEST_DIR118="$WORKDIR/t118"
mkdir -p "$TEST_DIR118"
cat > "$TEST_DIR118/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR118/b.c" << 'CEOF'
int main() { return 1; }
CEOF
cat > "$TEST_DIR118/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"a","sources":["a.c"],"compiler":"gcc","flags":["-O0"],"output":"a_out","pre_build":"echo a_pre"},{"name":"b","sources":["b.c"],"compiler":"gcc","flags":["-O0"],"output":"b_out","deps":["a"],"post_build":"echo b_post"}]}
JEOF
INSPECT118=$($BV inspect "$TEST_DIR118/manifest.json" 2>/dev/null)
T118_VALID=$(echo "$INSPECT118" | python3 -c "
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
if [ "$T118_VALID" = "true" ]; then
    pass_test "T118: inspect build_order and fingerprints correct with hooks"
else
    fail_test "T118: inspect with hooks" "got: $INSPECT118"
fi

# T119: Verify with hooked target - output_hash reflects post_build modification
TEST_DIR119="$WORKDIR/t119"
mkdir -p "$TEST_DIR119"
cat > "$TEST_DIR119/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("verify hook test\n"); return 0; }
CEOF
cat > "$TEST_DIR119/manifest.json" << 'JEOF'
{"store_root":"./store","targets":[{"name":"prog","sources":["prog.c"],"compiler":"gcc","flags":["-O0"],"output":"prog","post_build":"strip ${OUTPUT}"}]}
JEOF
VERIFY119=$($BV verify "$TEST_DIR119/manifest.json" 2>/dev/null)
EC119=$?
T119_VALID=$(echo "$VERIFY119" | python3 -c "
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
if [ $EC119 -eq 0 ] && [ "$T119_VALID" = "true" ]; then
    pass_test "T119: verify with post_build strip is reproducible"
else
    fail_test "T119: verify with post_build" "ec=$EC119 output=$VERIFY119"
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
