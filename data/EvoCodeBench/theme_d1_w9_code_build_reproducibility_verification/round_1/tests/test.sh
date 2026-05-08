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

# Helper: check JSON field value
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
# Test 1: Basic single target build
# ============================================================
TEST_DIR="$WORKDIR/t1"
mkdir -p "$TEST_DIR"
cat > "$TEST_DIR/hello.c" << 'CEOF'
#include <stdio.h>
int main() { printf("hello\n"); return 0; }
CEOF

cat > "$TEST_DIR/manifest.json" << 'JEOF'
{
  "store_root": "./store",
  "targets": [
    {
      "name": "hello",
      "sources": ["hello.c"],
      "compiler": "gcc",
      "flags": ["-O0"],
      "output": "hello"
    }
  ]
}
JEOF

OUTPUT=$($BV build "$TEST_DIR/manifest.json" 2>"$WORKDIR/t1_stderr.txt")
EC=$?
if [ $EC -eq 0 ]; then
    pass_test "T1: basic build exits 0"
else
    fail_test "T1: basic build exits 0" "exit code $EC"
fi

NAME=$(json_field_raw "$OUTPUT" '["targets"][0]["name"]')
if [ "$NAME" = "hello" ]; then
    pass_test "T1: output contains target name"
else
    fail_test "T1: output contains target name" "got: $NAME"
fi

FP=$(json_field_raw "$OUTPUT" '["targets"][0]["fingerprint"]')
if [ ${#FP} -eq 64 ]; then
    pass_test "T1: fingerprint is 64 hex chars"
else
    fail_test "T1: fingerprint is 64 hex chars" "got length ${#FP}: $FP"
fi

OH=$(json_field_raw "$OUTPUT" '["targets"][0]["output_hash"]')
if [ ${#OH} -eq 64 ]; then
    pass_test "T1: output_hash is 64 hex chars"
else
    fail_test "T1: output_hash is 64 hex chars" "got length ${#OH}: $OH"
fi

CACHED=$(json_field_raw "$OUTPUT" '["targets"][0]["cached"]')
if [ "$CACHED" = "false" ]; then
    pass_test "T1: first build not cached"
else
    fail_test "T1: first build not cached" "got: $CACHED"
fi

if grep -q "\[building\] hello" "$WORKDIR/t1_stderr.txt"; then
    pass_test "T1: stderr shows [building]"
else
    fail_test "T1: stderr shows [building]" "$(cat $WORKDIR/t1_stderr.txt)"
fi

if grep -q "\[stored\] hello" "$WORKDIR/t1_stderr.txt"; then
    pass_test "T1: stderr shows [stored]"
else
    fail_test "T1: stderr shows [stored]" "$(cat $WORKDIR/t1_stderr.txt)"
fi

# ============================================================
# Test 2: Cache hit on second build
# ============================================================
OUTPUT2=$($BV build "$TEST_DIR/manifest.json" 2>"$WORKDIR/t2_stderr.txt")
EC2=$?
if [ $EC2 -eq 0 ]; then
    pass_test "T2: second build exits 0"
else
    fail_test "T2: second build exits 0" "exit code $EC2"
fi

CACHED2=$(json_field_raw "$OUTPUT2" '["targets"][0]["cached"]')
if [ "$CACHED2" = "true" ]; then
    pass_test "T2: second build is cached"
else
    fail_test "T2: second build is cached" "got: $CACHED2"
fi

if grep -q "\[cache hit\] hello" "$WORKDIR/t2_stderr.txt"; then
    pass_test "T2: stderr shows [cache hit]"
else
    fail_test "T2: stderr shows [cache hit]" "$(cat $WORKDIR/t2_stderr.txt)"
fi

FP2=$(json_field_raw "$OUTPUT2" '["targets"][0]["fingerprint"]')
if [ "$FP" = "$FP2" ]; then
    pass_test "T2: fingerprint stable across builds"
else
    fail_test "T2: fingerprint stable across builds" "first=$FP second=$FP2"
fi

# ============================================================
# Test 3: Fingerprint changes when source changes
# ============================================================
cat > "$TEST_DIR/hello.c" << 'CEOF'
#include <stdio.h>
int main() { printf("hello world\n"); return 0; }
CEOF

OUTPUT3=$($BV build "$TEST_DIR/manifest.json" 2>/dev/null)
FP3=$(json_field_raw "$OUTPUT3" '["targets"][0]["fingerprint"]')
if [ "$FP" != "$FP3" ]; then
    pass_test "T3: fingerprint changes when source changes"
else
    fail_test "T3: fingerprint changes when source changes" "same fp: $FP"
fi

CACHED3=$(json_field_raw "$OUTPUT3" '["targets"][0]["cached"]')
if [ "$CACHED3" = "false" ]; then
    pass_test "T3: modified source not cached"
else
    fail_test "T3: modified source not cached" "got: $CACHED3"
fi

# ============================================================
# Test 4: Multiple targets with dependencies
# ============================================================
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
{
  "store_root": "./store",
  "targets": [
    {
      "name": "app",
      "sources": ["app.c"],
      "compiler": "gcc",
      "flags": ["-O0"],
      "output": "app",
      "deps": ["base"]
    },
    {
      "name": "base",
      "sources": ["base.c"],
      "compiler": "gcc",
      "flags": ["-O0"],
      "output": "base"
    }
  ]
}
JEOF

OUTPUT4=$($BV build "$TEST_DIR4/manifest.json" 2>"$WORKDIR/t4_stderr.txt")
EC4=$?
if [ $EC4 -eq 0 ]; then
    pass_test "T4: dep build exits 0"
else
    fail_test "T4: dep build exits 0" "exit code $EC4"
fi

# Verify build order: base before app
STDERR4=$(cat "$WORKDIR/t4_stderr.txt")
BASE_POS=$(echo "$STDERR4" | grep -n "\[building\] base" | head -1 | cut -d: -f1)
APP_POS=$(echo "$STDERR4" | grep -n "\[building\] app" | head -1 | cut -d: -f1)
if [ -n "$BASE_POS" ] && [ -n "$APP_POS" ] && [ "$BASE_POS" -lt "$APP_POS" ]; then
    pass_test "T4: base built before app"
else
    fail_test "T4: base built before app" "base_pos=$BASE_POS app_pos=$APP_POS"
fi

T4_TCOUNT=$(json_field_raw "$OUTPUT4" '["targets"]' | python3 -c "import sys,json; print(len(json.load(sys.stdin)))")
if [ "$T4_TCOUNT" = "2" ]; then
    pass_test "T4: two targets in output"
else
    fail_test "T4: two targets in output" "got: $T4_TCOUNT"
fi

# ============================================================
# Test 5: Diamond dependencies
# ============================================================
TEST_DIR5="$WORKDIR/t5"
mkdir -p "$TEST_DIR5"

for name in d b c a; do
cat > "$TEST_DIR5/${name}.c" << CEOF
#include <stdio.h>
int main() { printf("$name\n"); return 0; }
CEOF
done

cat > "$TEST_DIR5/manifest.json" << 'JEOF'
{
  "store_root": "./store",
  "targets": [
    {"name": "a", "sources": ["a.c"], "compiler": "gcc", "flags": ["-O0"], "output": "a_out", "deps": ["b", "c"]},
    {"name": "b", "sources": ["b.c"], "compiler": "gcc", "flags": ["-O0"], "output": "b_out", "deps": ["d"]},
    {"name": "c", "sources": ["c.c"], "compiler": "gcc", "flags": ["-O0"], "output": "c_out", "deps": ["d"]},
    {"name": "d", "sources": ["d.c"], "compiler": "gcc", "flags": ["-O0"], "output": "d_out"}
  ]
}
JEOF

OUTPUT5=$($BV build "$TEST_DIR5/manifest.json" 2>"$WORKDIR/t5_stderr.txt")
EC5=$?
if [ $EC5 -eq 0 ]; then
    pass_test "T5: diamond deps build exits 0"
else
    fail_test "T5: diamond deps build exits 0" "exit code $EC5"
fi

STDERR5=$(cat "$WORKDIR/t5_stderr.txt")
D_POS=$(echo "$STDERR5" | grep -n "\[building\] d" | head -1 | cut -d: -f1)
B_POS=$(echo "$STDERR5" | grep -n "\[building\] b" | head -1 | cut -d: -f1)
C_POS=$(echo "$STDERR5" | grep -n "\[building\] c" | head -1 | cut -d: -f1)
A_POS=$(echo "$STDERR5" | grep -n "\[building\] a" | head -1 | cut -d: -f1)

D_BEFORE_BA=true
if [ -n "$D_POS" ] && [ -n "$B_POS" ] && [ -n "$A_POS" ]; then
    [ "$D_POS" -lt "$B_POS" ] || D_BEFORE_BA=false
    [ "$D_POS" -lt "$A_POS" ] || D_BEFORE_BA=false
    [ "$B_POS" -lt "$A_POS" ] || D_BEFORE_BA=false
    [ -n "$C_POS" ] && { [ "$D_POS" -lt "$C_POS" ] || D_BEFORE_BA=false; }
    [ -n "$C_POS" ] && { [ "$C_POS" -lt "$A_POS" ] || D_BEFORE_BA=false; }
fi
if [ "$D_BEFORE_BA" = "true" ]; then
    pass_test "T5: diamond deps order correct"
else
    fail_test "T5: diamond deps order correct" "d=$D_POS b=$B_POS c=$C_POS a=$A_POS"
fi

# D should only be built once
D_COUNT=$(echo "$STDERR5" | grep -c "\[building\] d")
if [ "$D_COUNT" -eq 1 ]; then
    pass_test "T5: d built exactly once"
else
    fail_test "T5: d built exactly once" "built $D_COUNT times"
fi

# ============================================================
# Test 6: Cycle detection
# ============================================================
TEST_DIR6="$WORKDIR/t6"
mkdir -p "$TEST_DIR6"

cat > "$TEST_DIR6/a.c" << 'CEOF'
int main() { return 0; }
CEOF
cp "$TEST_DIR6/a.c" "$TEST_DIR6/b.c"
cp "$TEST_DIR6/a.c" "$TEST_DIR6/c.c"

cat > "$TEST_DIR6/manifest.json" << 'JEOF'
{
  "store_root": "./store",
  "targets": [
    {"name": "a", "sources": ["a.c"], "compiler": "gcc", "flags": [], "output": "a_out", "deps": ["b"]},
    {"name": "b", "sources": ["b.c"], "compiler": "gcc", "flags": [], "output": "b_out", "deps": ["c"]},
    {"name": "c", "sources": ["c.c"], "compiler": "gcc", "flags": [], "output": "c_out", "deps": ["a"]}
  ]
}
JEOF

$BV build "$TEST_DIR6/manifest.json" >"$WORKDIR/t6_stdout.txt" 2>"$WORKDIR/t6_stderr.txt"
EC6=$?
if [ $EC6 -eq 1 ]; then
    pass_test "T6: cycle detection exits 1"
else
    fail_test "T6: cycle detection exits 1" "exit code $EC6"
fi

if grep -q "dependency cycle detected:" "$WORKDIR/t6_stderr.txt"; then
    pass_test "T6: cycle error message present"
else
    fail_test "T6: cycle error message present" "$(cat $WORKDIR/t6_stderr.txt)"
fi

if grep -q " -> " "$WORKDIR/t6_stderr.txt"; then
    pass_test "T6: cycle shows arrow path"
else
    fail_test "T6: cycle shows arrow path" "$(cat $WORKDIR/t6_stderr.txt)"
fi

# ============================================================
# Test 7: Unknown dependency
# ============================================================
TEST_DIR7="$WORKDIR/t7"
mkdir -p "$TEST_DIR7"
cat > "$TEST_DIR7/a.c" << 'CEOF'
int main() { return 0; }
CEOF

cat > "$TEST_DIR7/manifest.json" << 'JEOF'
{
  "store_root": "./store",
  "targets": [
    {"name": "a", "sources": ["a.c"], "compiler": "gcc", "flags": [], "output": "a_out", "deps": ["nonexistent"]}
  ]
}
JEOF

$BV build "$TEST_DIR7/manifest.json" >"$WORKDIR/t7_stdout.txt" 2>"$WORKDIR/t7_stderr.txt"
EC7=$?
if [ $EC7 -eq 1 ]; then
    pass_test "T7: unknown dep exits 1"
else
    fail_test "T7: unknown dep exits 1" "exit code $EC7"
fi

if grep -q "depends on unknown target" "$WORKDIR/t7_stderr.txt"; then
    pass_test "T7: unknown dep error message"
else
    fail_test "T7: unknown dep error message" "$(cat $WORKDIR/t7_stderr.txt)"
fi

# ============================================================
# Test 8: Duplicate target name
# ============================================================
TEST_DIR8="$WORKDIR/t8"
mkdir -p "$TEST_DIR8"
cat > "$TEST_DIR8/a.c" << 'CEOF'
int main() { return 0; }
CEOF

cat > "$TEST_DIR8/manifest.json" << 'JEOF'
{
  "store_root": "./store",
  "targets": [
    {"name": "dup", "sources": ["a.c"], "compiler": "gcc", "flags": [], "output": "d1"},
    {"name": "dup", "sources": ["a.c"], "compiler": "gcc", "flags": [], "output": "d2"}
  ]
}
JEOF

$BV build "$TEST_DIR8/manifest.json" >/dev/null 2>"$WORKDIR/t8_stderr.txt"
EC8=$?
if [ $EC8 -eq 1 ]; then
    pass_test "T8: duplicate name exits 1"
else
    fail_test "T8: duplicate name exits 1" "exit code $EC8"
fi

if grep -q "duplicate target name: 'dup'" "$WORKDIR/t8_stderr.txt"; then
    pass_test "T8: duplicate name error message"
else
    fail_test "T8: duplicate name error message" "$(cat $WORKDIR/t8_stderr.txt)"
fi

# ============================================================
# Test 9: Missing source file
# ============================================================
TEST_DIR9="$WORKDIR/t9"
mkdir -p "$TEST_DIR9"

cat > "$TEST_DIR9/manifest.json" << 'JEOF'
{
  "store_root": "./store",
  "targets": [
    {"name": "missing", "sources": ["nosuch.c"], "compiler": "gcc", "flags": [], "output": "out"}
  ]
}
JEOF

$BV build "$TEST_DIR9/manifest.json" >/dev/null 2>"$WORKDIR/t9_stderr.txt"
EC9=$?
if [ $EC9 -eq 1 ]; then
    pass_test "T9: missing source exits 1"
else
    fail_test "T9: missing source exits 1" "exit code $EC9"
fi

if grep -q "source file not found" "$WORKDIR/t9_stderr.txt"; then
    pass_test "T9: missing source error message"
else
    fail_test "T9: missing source error message" "$(cat $WORKDIR/t9_stderr.txt)"
fi

# ============================================================
# Test 10: Verify command (reproducibility)
# ============================================================
TEST_DIR10="$WORKDIR/t10"
mkdir -p "$TEST_DIR10"

cat > "$TEST_DIR10/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("deterministic\n"); return 0; }
CEOF

cat > "$TEST_DIR10/manifest.json" << 'JEOF'
{
  "store_root": "./store",
  "targets": [
    {"name": "prog", "sources": ["prog.c"], "compiler": "gcc", "flags": ["-O0"], "output": "prog"}
  ]
}
JEOF

OUTPUT10=$($BV verify "$TEST_DIR10/manifest.json" 2>/dev/null)
EC10=$?
if [ $EC10 -eq 0 ]; then
    pass_test "T10: verify exits 0"
else
    fail_test "T10: verify exits 0" "exit code $EC10"
fi

REPRO=$(json_field_raw "$OUTPUT10" '["reproducible"]')
if [ "$REPRO" = "true" ]; then
    pass_test "T10: simple program is reproducible"
else
    fail_test "T10: simple program is reproducible" "got: $REPRO"
fi

T10_FIRST=$(json_field_raw "$OUTPUT10" '["targets"][0]["first_hash"]')
T10_SECOND=$(json_field_raw "$OUTPUT10" '["targets"][0]["second_hash"]')
if [ ${#T10_FIRST} -eq 64 ] && [ "$T10_FIRST" = "$T10_SECOND" ]; then
    pass_test "T10: verify hashes match"
else
    fail_test "T10: verify hashes match" "first=$T10_FIRST second=$T10_SECOND"
fi

# ============================================================
# Test 11: Inspect command
# ============================================================
OUTPUT11=$($BV inspect "$TEST_DIR5/manifest.json" 2>/dev/null)
EC11=$?
if [ $EC11 -eq 0 ]; then
    pass_test "T11: inspect exits 0"
else
    fail_test "T11: inspect exits 0" "exit code $EC11"
fi

BUILD_ORDER=$(json_field_raw "$OUTPUT11" '["build_order"]')
# d must come before b, c; b and c before a
BO_VALID=$(echo "$BUILD_ORDER" | python3 -c "
import sys, json
order = json.load(sys.stdin)
idx = {n:i for i,n in enumerate(order)}
ok = True
if idx.get('d',99) >= idx.get('b',0): ok = False
if idx.get('d',99) >= idx.get('c',0): ok = False
if idx.get('b',99) >= idx.get('a',0): ok = False
if idx.get('c',99) >= idx.get('a',0): ok = False
print('true' if ok else 'false')
" 2>/dev/null)
if [ "$BO_VALID" = "true" ]; then
    pass_test "T11: inspect build_order valid"
else
    fail_test "T11: inspect build_order valid" "order=$BUILD_ORDER"
fi

# Check transitive deps for 'a'
A_TDEPS=$(echo "$OUTPUT11" | python3 -c "
import sys, json
data = json.load(sys.stdin)
for t in data['targets']:
    if t['name'] == 'a':
        print(json.dumps(sorted(t['transitive_deps'])))
        break
" 2>/dev/null)
if echo "$A_TDEPS" | python3 -c "import sys,json; d=json.load(sys.stdin); exit(0 if set(d)=={'b','c','d'} else 1)" 2>/dev/null; then
    pass_test "T11: a's transitive_deps = {b,c,d}"
else
    fail_test "T11: a's transitive_deps = {b,c,d}" "got: $A_TDEPS"
fi

# Check transitive deps for 'b'
B_TDEPS=$(echo "$OUTPUT11" | python3 -c "
import sys, json
data = json.load(sys.stdin)
for t in data['targets']:
    if t['name'] == 'b':
        print(json.dumps(sorted(t['transitive_deps'])))
        break
" 2>/dev/null)
if echo "$B_TDEPS" | python3 -c "import sys,json; d=json.load(sys.stdin); exit(0 if set(d)=={'d'} else 1)" 2>/dev/null; then
    pass_test "T11: b's transitive_deps = {d}"
else
    fail_test "T11: b's transitive_deps = {d}" "got: $B_TDEPS"
fi

# Check inspect fingerprints are 64 hex chars
A_FP11=$(echo "$OUTPUT11" | python3 -c "
import sys, json
data = json.load(sys.stdin)
for t in data['targets']:
    if t['name'] == 'a':
        print(t['fingerprint'])
        break
" 2>/dev/null)
if [ ${#A_FP11} -eq 64 ]; then
    pass_test "T11: inspect fingerprint is 64 hex chars"
else
    fail_test "T11: inspect fingerprint is 64 hex chars" "got length ${#A_FP11}"
fi

# ============================================================
# Test 12: Audit command - matching baseline
# ============================================================
TEST_DIR12="$WORKDIR/t12"
mkdir -p "$TEST_DIR12"

cat > "$TEST_DIR12/prog.c" << 'CEOF'
#include <stdio.h>
int main() { printf("audit me\n"); return 0; }
CEOF

cat > "$TEST_DIR12/manifest.json" << 'JEOF'
{
  "store_root": "./store",
  "targets": [
    {"name": "prog", "sources": ["prog.c"], "compiler": "gcc", "flags": ["-O0"], "output": "prog"}
  ]
}
JEOF

BUILD12=$($BV build "$TEST_DIR12/manifest.json" 2>/dev/null)
FP12=$(json_field_raw "$BUILD12" '["targets"][0]["fingerprint"]')
OH12=$(json_field_raw "$BUILD12" '["targets"][0]["output_hash"]')

cat > "$TEST_DIR12/baseline.json" << BEOF
{"targets":{"prog":{"fingerprint":"$FP12","output_hash":"$OH12"}}}
BEOF

AUDIT12=$($BV audit "$TEST_DIR12/manifest.json" --baseline "$TEST_DIR12/baseline.json" 2>/dev/null)
EC12=$?
if [ $EC12 -eq 0 ]; then
    pass_test "T12: audit exits 0"
else
    fail_test "T12: audit exits 0" "exit code $EC12"
fi

MATCHES12=$(json_field_raw "$AUDIT12" '["matches"]')
if [ "$MATCHES12" = "true" ]; then
    pass_test "T12: audit matches with correct baseline"
else
    fail_test "T12: audit matches with correct baseline" "got: $MATCHES12"
fi

# ============================================================
# Test 13: Audit command - mismatching baseline
# ============================================================
cat > "$TEST_DIR12/bad_baseline.json" << 'BEOF'
{"targets":{"prog":{"fingerprint":"0000000000000000000000000000000000000000000000000000000000000000","output_hash":"1111111111111111111111111111111111111111111111111111111111111111"}}}
BEOF

AUDIT13=$($BV audit "$TEST_DIR12/manifest.json" --baseline "$TEST_DIR12/bad_baseline.json" 2>/dev/null)
MATCHES13=$(json_field_raw "$AUDIT13" '["matches"]')
if [ "$MATCHES13" = "false" ]; then
    pass_test "T13: audit reports mismatch with wrong baseline"
else
    fail_test "T13: audit reports mismatch with wrong baseline" "got: $MATCHES13"
fi

FP_MATCH13=$(json_field_raw "$AUDIT13" '["targets"][0]["fingerprint_match"]')
if [ "$FP_MATCH13" = "false" ]; then
    pass_test "T13: fingerprint_match is false"
else
    fail_test "T13: fingerprint_match is false" "got: $FP_MATCH13"
fi

# ============================================================
# Test 14: GC command
# ============================================================
TEST_DIR14="$WORKDIR/t14"
mkdir -p "$TEST_DIR14"

cat > "$TEST_DIR14/a.c" << 'CEOF'
int main() { return 0; }
CEOF

cat > "$TEST_DIR14/manifest.json" << 'JEOF'
{
  "store_root": "./store",
  "targets": [
    {"name": "a", "sources": ["a.c"], "compiler": "gcc", "flags": ["-O0"], "output": "a_out"}
  ]
}
JEOF

$BV build "$TEST_DIR14/manifest.json" >/dev/null 2>/dev/null

# Add a fake stale entry to store
STORE14="$TEST_DIR14/store"
mkdir -p "$STORE14/objects/ff/ff00000000000000000000000000000000000000000000000000000000000000"
echo "stale artifact data" > "$STORE14/objects/ff/ff00000000000000000000000000000000000000000000000000000000000000/artifact"
echo '{"name":"old","fingerprint":"ff00000000000000000000000000000000000000000000000000000000000000","output_hash":"0000","compiler":"gcc","flags":[],"sources":[],"build_timestamp":"2024-01-01T00:00:00Z"}' > "$STORE14/objects/ff/ff00000000000000000000000000000000000000000000000000000000000000/metadata.json"

GC14=$($BV gc --manifest "$TEST_DIR14/manifest.json" "$STORE14" 2>/dev/null)
EC14=$?
if [ $EC14 -eq 0 ]; then
    pass_test "T14: gc exits 0"
else
    fail_test "T14: gc exits 0" "exit code $EC14"
fi

REMOVED14=$(json_field_raw "$GC14" '["removed"]')
RETAINED14=$(json_field_raw "$GC14" '["retained"]')
if [ "$REMOVED14" = "1" ]; then
    pass_test "T14: gc removed 1 stale entry"
else
    fail_test "T14: gc removed 1 stale entry" "removed=$REMOVED14"
fi

if [ "$RETAINED14" = "1" ]; then
    pass_test "T14: gc retained 1 current entry"
else
    fail_test "T14: gc retained 1 current entry" "retained=$RETAINED14"
fi

FREED14=$(json_field_raw "$GC14" '["freed_bytes"]')
if [ "$FREED14" -gt 0 ] 2>/dev/null; then
    pass_test "T14: gc freed >0 bytes"
else
    fail_test "T14: gc freed >0 bytes" "freed=$FREED14"
fi

# Verify stale entry is actually removed
if [ ! -d "$STORE14/objects/ff/ff00000000000000000000000000000000000000000000000000000000000000" ]; then
    pass_test "T14: stale entry dir removed from disk"
else
    fail_test "T14: stale entry dir removed from disk" "dir still exists"
fi

# ============================================================
# Test 15: Env capture affects fingerprint
# ============================================================
TEST_DIR15="$WORKDIR/t15"
mkdir -p "$TEST_DIR15"

cat > "$TEST_DIR15/prog.c" << 'CEOF'
int main() { return 0; }
CEOF

cat > "$TEST_DIR15/manifest.json" << 'JEOF'
{
  "store_root": "./store",
  "targets": [
    {"name": "prog", "sources": ["prog.c"], "compiler": "gcc", "flags": ["-O0"], "output": "prog", "env_capture": ["BUILD_PROFILE"]}
  ]
}
JEOF

export BUILD_PROFILE="debug"
OUT15A=$($BV build "$TEST_DIR15/manifest.json" 2>/dev/null)
FP15A=$(json_field_raw "$OUT15A" '["targets"][0]["fingerprint"]')

# Clear cache
rm -rf "$TEST_DIR15/store"

export BUILD_PROFILE="release"
OUT15B=$($BV build "$TEST_DIR15/manifest.json" 2>/dev/null)
FP15B=$(json_field_raw "$OUT15B" '["targets"][0]["fingerprint"]')
unset BUILD_PROFILE

if [ "$FP15A" != "$FP15B" ]; then
    pass_test "T15: env_capture changes fingerprint"
else
    fail_test "T15: env_capture changes fingerprint" "same fp: $FP15A"
fi

# ============================================================
# Test 16: Content-addressed store layout
# ============================================================
TEST_DIR16="$WORKDIR/t16"
mkdir -p "$TEST_DIR16"

cat > "$TEST_DIR16/prog.c" << 'CEOF'
int main() { return 42; }
CEOF

cat > "$TEST_DIR16/manifest.json" << 'JEOF'
{
  "store_root": "./store",
  "targets": [
    {"name": "prog", "sources": ["prog.c"], "compiler": "gcc", "flags": ["-O0"], "output": "prog"}
  ]
}
JEOF

OUT16=$($BV build "$TEST_DIR16/manifest.json" 2>/dev/null)
FP16=$(json_field_raw "$OUT16" '["targets"][0]["fingerprint"]')
PREFIX16="${FP16:0:2}"

ARTIFACT_PATH="$TEST_DIR16/store/objects/$PREFIX16/$FP16/artifact"
META_PATH="$TEST_DIR16/store/objects/$PREFIX16/$FP16/metadata.json"

if [ -f "$ARTIFACT_PATH" ]; then
    pass_test "T16: artifact file exists at correct path"
else
    fail_test "T16: artifact file exists at correct path" "not found: $ARTIFACT_PATH"
fi

if [ -f "$META_PATH" ]; then
    pass_test "T16: metadata.json exists at correct path"
else
    fail_test "T16: metadata.json exists at correct path" "not found: $META_PATH"
fi

META16=$(cat "$META_PATH" 2>/dev/null)
META_FP16=$(json_field_raw "$META16" '["fingerprint"]')
if [ "$META_FP16" = "$FP16" ]; then
    pass_test "T16: metadata fingerprint matches"
else
    fail_test "T16: metadata fingerprint matches" "meta=$META_FP16 expected=$FP16"
fi

META_NAME16=$(json_field_raw "$META16" '["name"]')
if [ "$META_NAME16" = "prog" ]; then
    pass_test "T16: metadata name correct"
else
    fail_test "T16: metadata name correct" "got: $META_NAME16"
fi

META_OH16=$(json_field_raw "$META16" '["output_hash"]')
OH16=$(json_field_raw "$OUT16" '["targets"][0]["output_hash"]')
if [ "$META_OH16" = "$OH16" ]; then
    pass_test "T16: metadata output_hash matches build output"
else
    fail_test "T16: metadata output_hash matches build output" "meta=$META_OH16 build=$OH16"
fi

# ============================================================
# Test 17: Invalid JSON manifest
# ============================================================
TEST_DIR17="$WORKDIR/t17"
mkdir -p "$TEST_DIR17"
echo "not json at all {{{" > "$TEST_DIR17/manifest.json"

$BV build "$TEST_DIR17/manifest.json" >/dev/null 2>"$WORKDIR/t17_stderr.txt"
EC17=$?
if [ $EC17 -eq 1 ]; then
    pass_test "T17: invalid JSON exits 1"
else
    fail_test "T17: invalid JSON exits 1" "exit code $EC17"
fi

if grep -q "invalid manifest" "$WORKDIR/t17_stderr.txt"; then
    pass_test "T17: invalid manifest error message"
else
    fail_test "T17: invalid manifest error message" "$(cat $WORKDIR/t17_stderr.txt)"
fi

# ============================================================
# Test 18: Missing manifest file
# ============================================================
$BV build "/nonexistent/manifest.json" >/dev/null 2>"$WORKDIR/t18_stderr.txt"
EC18=$?
if [ $EC18 -eq 1 ]; then
    pass_test "T18: missing manifest exits 1"
else
    fail_test "T18: missing manifest exits 1" "exit code $EC18"
fi

if grep -q "manifest not found" "$WORKDIR/t18_stderr.txt"; then
    pass_test "T18: manifest not found error message"
else
    fail_test "T18: manifest not found error message" "$(cat $WORKDIR/t18_stderr.txt)"
fi

# ============================================================
# Test 19: Verify with multiple targets
# ============================================================
OUTPUT19=$($BV verify "$TEST_DIR4/manifest.json" 2>/dev/null)
EC19=$?
if [ $EC19 -eq 0 ]; then
    pass_test "T19: multi-target verify exits 0"
else
    fail_test "T19: multi-target verify exits 0" "exit code $EC19"
fi

T19_COUNT=$(echo "$OUTPUT19" | python3 -c "import sys,json; print(len(json.load(sys.stdin)['targets']))" 2>/dev/null)
if [ "$T19_COUNT" = "2" ]; then
    pass_test "T19: verify has 2 target entries"
else
    fail_test "T19: verify has 2 target entries" "got: $T19_COUNT"
fi

REPRO19=$(json_field_raw "$OUTPUT19" '["reproducible"]')
if [ "$REPRO19" = "true" ]; then
    pass_test "T19: multi-target verify reproducible"
else
    fail_test "T19: multi-target verify reproducible" "got: $REPRO19"
fi

# ============================================================
# Test 20: Compile failure handling
# ============================================================
TEST_DIR20="$WORKDIR/t20"
mkdir -p "$TEST_DIR20"

cat > "$TEST_DIR20/bad.c" << 'CEOF'
#include <stdio.h>
int main() {
    this is not valid C code
}
CEOF

cat > "$TEST_DIR20/manifest.json" << 'JEOF'
{
  "store_root": "./store",
  "targets": [
    {"name": "bad", "sources": ["bad.c"], "compiler": "gcc", "flags": ["-O0"], "output": "bad"}
  ]
}
JEOF

$BV build "$TEST_DIR20/manifest.json" >/dev/null 2>"$WORKDIR/t20_stderr.txt"
EC20=$?
if [ $EC20 -eq 1 ]; then
    pass_test "T20: compile failure exits 1"
else
    fail_test "T20: compile failure exits 1" "exit code $EC20"
fi

if grep -q "\[failed\] bad:" "$WORKDIR/t20_stderr.txt"; then
    pass_test "T20: compile failure stderr message"
else
    fail_test "T20: compile failure stderr message" "$(cat $WORKDIR/t20_stderr.txt)"
fi

# ============================================================
# Test 21: Fingerprint includes dep output hash
# ============================================================
TEST_DIR21="$WORKDIR/t21"
mkdir -p "$TEST_DIR21"

cat > "$TEST_DIR21/dep.c" << 'CEOF'
int main() { return 0; }
CEOF
cat > "$TEST_DIR21/app.c" << 'CEOF'
int main() { return 1; }
CEOF

cat > "$TEST_DIR21/manifest.json" << 'JEOF'
{
  "store_root": "./store",
  "targets": [
    {"name": "dep", "sources": ["dep.c"], "compiler": "gcc", "flags": ["-O0"], "output": "dep_out"},
    {"name": "app", "sources": ["app.c"], "compiler": "gcc", "flags": ["-O0"], "output": "app_out", "deps": ["dep"]}
  ]
}
JEOF

OUT21A=$($BV build "$TEST_DIR21/manifest.json" 2>/dev/null)
APP_FP_A=$(echo "$OUT21A" | python3 -c "
import sys, json
data = json.load(sys.stdin)
for t in data['targets']:
    if t['name'] == 'app':
        print(t['fingerprint'])
" 2>/dev/null)

# Change dep source, clear store
cat > "$TEST_DIR21/dep.c" << 'CEOF'
int main() { return 99; }
CEOF
rm -rf "$TEST_DIR21/store"

OUT21B=$($BV build "$TEST_DIR21/manifest.json" 2>/dev/null)
APP_FP_B=$(echo "$OUT21B" | python3 -c "
import sys, json
data = json.load(sys.stdin)
for t in data['targets']:
    if t['name'] == 'app':
        print(t['fingerprint'])
" 2>/dev/null)

if [ "$APP_FP_A" != "$APP_FP_B" ]; then
    pass_test "T21: app fingerprint changes when dep source changes"
else
    fail_test "T21: app fingerprint changes when dep source changes" "same fp: $APP_FP_A"
fi

# ============================================================
# Test 22: Audit with missing target in baseline
# ============================================================
TEST_DIR22="$WORKDIR/t22"
mkdir -p "$TEST_DIR22"

cat > "$TEST_DIR22/a.c" << 'CEOF'
int main() { return 0; }
CEOF

cat > "$TEST_DIR22/manifest.json" << 'JEOF'
{
  "store_root": "./store",
  "targets": [
    {"name": "a", "sources": ["a.c"], "compiler": "gcc", "flags": ["-O0"], "output": "a_out"}
  ]
}
JEOF

cat > "$TEST_DIR22/baseline.json" << 'BEOF'
{"targets":{}}
BEOF

AUDIT22=$($BV audit "$TEST_DIR22/manifest.json" --baseline "$TEST_DIR22/baseline.json" 2>/dev/null)
MATCHES22=$(json_field_raw "$AUDIT22" '["matches"]')
if [ "$MATCHES22" = "false" ]; then
    pass_test "T22: audit with missing baseline target is non-match"
else
    fail_test "T22: audit with missing baseline target is non-match" "got: $MATCHES22"
fi

BL_FP22=$(json_field_raw "$AUDIT22" '["targets"][0]["baseline_fingerprint"]')
if [ "$BL_FP22" = "" ]; then
    pass_test "T22: missing baseline gives empty baseline_fingerprint"
else
    fail_test "T22: missing baseline gives empty baseline_fingerprint" "got: $BL_FP22"
fi

# ============================================================
# Test 23: Store root absolute path in build output
# ============================================================
SR16=$(json_field_raw "$OUT16" '["store_root"]')
if [[ "$SR16" = /* ]]; then
    pass_test "T23: store_root in output is absolute path"
else
    fail_test "T23: store_root in output is absolute path" "got: $SR16"
fi

# ============================================================
# Test 24: Multi-source target
# ============================================================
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
{
  "store_root": "./store",
  "targets": [
    {"name": "multi", "sources": ["main.c", "util.c"], "compiler": "gcc", "flags": ["-O0"], "output": "multi"}
  ]
}
JEOF

OUT24=$($BV build "$TEST_DIR24/manifest.json" 2>/dev/null)
EC24=$?
if [ $EC24 -eq 0 ]; then
    pass_test "T24: multi-source build exits 0"
else
    fail_test "T24: multi-source build exits 0" "exit code $EC24"
fi

FP24=$(json_field_raw "$OUT24" '["targets"][0]["fingerprint"]')
if [ ${#FP24} -eq 64 ]; then
    pass_test "T24: multi-source fingerprint is 64 hex chars"
else
    fail_test "T24: multi-source fingerprint is 64 hex chars" "got length ${#FP24}"
fi

# Second build should be cache hit
OUT24B=$($BV build "$TEST_DIR24/manifest.json" 2>/dev/null)
CACHED24=$(json_field_raw "$OUT24B" '["targets"][0]["cached"]')
FP24B=$(json_field_raw "$OUT24B" '["targets"][0]["fingerprint"]')
if [ "$CACHED24" = "true" ] && [ "$FP24" = "$FP24B" ]; then
    pass_test "T24: multi-source cache hit and fingerprint stable"
else
    fail_test "T24: multi-source cache hit and fingerprint stable" "cached=$CACHED24 fp_match=$( [ "$FP24" = "$FP24B" ] && echo true || echo false)"
fi

# Reversed source order in manifest should give same fingerprint (sorted alphabetically)
cat > "$TEST_DIR24/manifest_rev.json" << 'JEOF'
{
  "store_root": "./store",
  "targets": [
    {"name": "multi", "sources": ["util.c", "main.c"], "compiler": "gcc", "flags": ["-O0"], "output": "multi"}
  ]
}
JEOF

OUT24C=$($BV build "$TEST_DIR24/manifest_rev.json" 2>/dev/null)
FP24C=$(json_field_raw "$OUT24C" '["targets"][0]["fingerprint"]')
if [ "$FP24" = "$FP24C" ]; then
    pass_test "T24: source order in manifest doesn't affect fingerprint"
else
    fail_test "T24: source order in manifest doesn't affect fingerprint" "original=$FP24 reversed=$FP24C"
fi

# ============================================================
# Test 25: Metadata.json field completeness
# ============================================================
META_COMPILER=$(json_field_raw "$META16" '["compiler"]')
if [ "$META_COMPILER" = "gcc" ]; then
    pass_test "T25: metadata.compiler is correct"
else
    fail_test "T25: metadata.compiler is correct" "got: $META_COMPILER"
fi

META_FLAGS=$(echo "$META16" | python3 -c "import sys,json; d=json.load(sys.stdin); print(json.dumps(d['flags']))" 2>/dev/null)
if echo "$META_FLAGS" | python3 -c "import sys,json; f=json.load(sys.stdin); exit(0 if '-O0' in f else 1)" 2>/dev/null; then
    pass_test "T25: metadata.flags contains -O0"
else
    fail_test "T25: metadata.flags contains -O0" "got: $META_FLAGS"
fi

META_SOURCES=$(echo "$META16" | python3 -c "import sys,json; d=json.load(sys.stdin); print(json.dumps(d['sources']))" 2>/dev/null)
if echo "$META_SOURCES" | python3 -c "import sys,json; s=json.load(sys.stdin); exit(0 if 'prog.c' in s else 1)" 2>/dev/null; then
    pass_test "T25: metadata.sources contains prog.c"
else
    fail_test "T25: metadata.sources contains prog.c" "got: $META_SOURCES"
fi

META_TS=$(json_field_raw "$META16" '["build_timestamp"]')
if echo "$META_TS" | python3 -c "
import sys
ts = sys.stdin.read().strip()
ok = len(ts) > 10 and 'T' in ts and (ts.endswith('Z') or '+' in ts)
exit(0 if ok else 1)
" 2>/dev/null; then
    pass_test "T25: metadata.build_timestamp is RFC3339-like"
else
    fail_test "T25: metadata.build_timestamp is RFC3339-like" "got: $META_TS"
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
