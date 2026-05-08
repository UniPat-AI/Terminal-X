#!/bin/bash
# Round 8 test: LSM-Tree KV Storage Engine with BACKUP and RESTORE
# Includes ALL Round 1-7 tests (Tests 1-153) plus new Round 8 tests (Tests 154-170).

PASS=0
FAIL=0
TOTAL=0
DATA_DIR="/tmp/kvtest_$$"
BINARY="/app/kvstore"

cleanup() {
    rm -rf "$DATA_DIR" "/tmp/kvtest_"* 2>/dev/null
}

run_kv() {
    local data_dir="$1"
    local input="$2"
    echo "$input" | "$BINARY" --data-dir "$data_dir" 2>/dev/null
}

# Strip sequence numbers from OK lines: "OK 3" -> "OK"
normalize_ok() {
    sed 's/^OK [0-9][0-9]*/OK/'
}

assert_eq() {
    local test_name="$1"
    local expected="$2"
    local actual="$3"
    TOTAL=$((TOTAL + 1))
    if [ "$expected" = "$actual" ]; then
        PASS=$((PASS + 1))
        echo "PASS: $test_name"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $test_name"
        echo "  Expected: $(echo "$expected" | head -5)"
        echo "  Actual:   $(echo "$actual" | head -5)"
    fi
}

assert_contains() {
    local test_name="$1"
    local needle="$2"
    local haystack="$3"
    TOTAL=$((TOTAL + 1))
    if echo "$haystack" | grep -qF "$needle"; then
        PASS=$((PASS + 1))
        echo "PASS: $test_name"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $test_name"
        echo "  Expected to contain: $needle"
        echo "  Actual: $(echo "$haystack" | head -3)"
    fi
}

assert_not_contains() {
    local test_name="$1"
    local needle="$2"
    local haystack="$3"
    TOTAL=$((TOTAL + 1))
    if echo "$haystack" | grep -qF "$needle"; then
        FAIL=$((FAIL + 1))
        echo "FAIL: $test_name"
        echo "  Expected NOT to contain: $needle"
        echo "  Actual: $(echo "$haystack" | head -3)"
    else
        PASS=$((PASS + 1))
        echo "PASS: $test_name"
    fi
}

assert_line_count() {
    local test_name="$1"
    local expected="$2"
    local output="$3"
    TOTAL=$((TOTAL + 1))
    local actual
    if [ -z "$output" ]; then
        actual=0
    else
        actual=$(echo "$output" | wc -l)
    fi
    if [ "$actual" -eq "$expected" ]; then
        PASS=$((PASS + 1))
        echo "PASS: $test_name"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $test_name"
        echo "  Expected $expected lines, got $actual"
        echo "  Output: $(echo "$output" | head -5)"
    fi
}

assert_match() {
    local test_name="$1"
    local pattern="$2"
    local actual="$3"
    TOTAL=$((TOTAL + 1))
    if echo "$actual" | grep -qE "$pattern"; then
        PASS=$((PASS + 1))
        echo "PASS: $test_name"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $test_name"
        echo "  Expected to match pattern: $pattern"
        echo "  Actual: $(echo "$actual" | head -3)"
    fi
}

# Build the binary
echo "=== Building kvstore binary ==="
cd /app
go build -o "$BINARY" ./cmd/kvstore 2>&1
if [ $? -ne 0 ]; then
    echo "FAIL: Build failed"
    mkdir -p /logs/verifier
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi
echo "Build successful"

cleanup

########################################
# TEST 1: Basic PUT and GET
########################################
echo ""
echo "=== Test 1: Basic PUT and GET ==="
DIR="$DATA_DIR/t1"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT alpha hello world
PUT beta 42
PUT gamma testing 123
GET alpha
GET beta
GET gamma
GET nonexistent")

LINE1=$(echo "$OUTPUT" | sed -n '1p')
LINE2=$(echo "$OUTPUT" | sed -n '2p')
LINE3=$(echo "$OUTPUT" | sed -n '3p')
assert_eq "PUT alpha seqnum" "OK 1" "$LINE1"
assert_eq "PUT beta seqnum" "OK 2" "$LINE2"
assert_eq "PUT gamma seqnum" "OK 3" "$LINE3"

LINE4=$(echo "$OUTPUT" | sed -n '4p')
LINE5=$(echo "$OUTPUT" | sed -n '5p')
LINE6=$(echo "$OUTPUT" | sed -n '6p')
LINE7=$(echo "$OUTPUT" | sed -n '7p')
assert_eq "GET alpha" "hello world" "$LINE4"
assert_eq "GET beta" "42" "$LINE5"
assert_eq "GET gamma" "testing 123" "$LINE6"
assert_eq "GET nonexistent" "NOT_FOUND" "$LINE7"

########################################
# TEST 2: PUT overwrite
########################################
echo ""
echo "=== Test 2: PUT overwrite ==="
DIR="$DATA_DIR/t2"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT key1 original
GET key1
PUT key1 updated
GET key1")

LINE1=$(echo "$OUTPUT" | sed -n '1p')
LINE2=$(echo "$OUTPUT" | sed -n '2p')
LINE3=$(echo "$OUTPUT" | sed -n '3p')
LINE4=$(echo "$OUTPUT" | sed -n '4p')

assert_match "PUT key1 first is OK 1" "^OK 1$" "$LINE1"
assert_eq "GET key1 original" "original" "$LINE2"
assert_match "PUT key1 second is OK 2" "^OK 2$" "$LINE3"
assert_eq "GET key1 updated" "updated" "$LINE4"

########################################
# TEST 3: DELETE operation
########################################
echo ""
echo "=== Test 3: DELETE operation ==="
DIR="$DATA_DIR/t3"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT delme value1
GET delme
DELETE delme
GET delme")

LINE1=$(echo "$OUTPUT" | sed -n '1p')
LINE2=$(echo "$OUTPUT" | sed -n '2p')
LINE3=$(echo "$OUTPUT" | sed -n '3p')
LINE4=$(echo "$OUTPUT" | sed -n '4p')

assert_match "PUT outputs OK with seqnum" "^OK [0-9]+" "$LINE1"
assert_eq "GET before delete" "value1" "$LINE2"
assert_match "DELETE outputs OK with seqnum" "^OK [0-9]+" "$LINE3"
assert_eq "GET after delete" "NOT_FOUND" "$LINE4"

########################################
# TEST 4: DELETE_RANGE operation
########################################
echo ""
echo "=== Test 4: DELETE_RANGE operation ==="
DIR="$DATA_DIR/t4"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT aa val_aa
PUT bb val_bb
PUT cc val_cc
PUT dd val_dd
PUT ee val_ee
DELETE_RANGE bb dd
SCAN aa ef")

DR_LINE=$(echo "$OUTPUT" | sed -n '6p')
assert_match "DELETE_RANGE outputs OK with seqnum" "^OK [0-9]+" "$DR_LINE"

SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')
assert_contains "SCAN has aa after DELETE_RANGE" "aa	val_aa" "$SCAN_OUTPUT"
assert_contains "SCAN has ee after DELETE_RANGE" "ee	val_ee" "$SCAN_OUTPUT"
assert_not_contains "SCAN excludes bb (range deleted)" "bb	" "$SCAN_OUTPUT"
assert_not_contains "SCAN excludes cc (range deleted)" "cc	" "$SCAN_OUTPUT"
assert_not_contains "SCAN excludes dd (range deleted)" "dd	" "$SCAN_OUTPUT"

########################################
# TEST 5: Error handling
########################################
echo ""
echo "=== Test 5: Error handling ==="
DIR="$DATA_DIR/t5"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "BADCOMMAND
GET
PUT key1 val1
GET key1")

LINE1=$(echo "$OUTPUT" | sed -n '1p')
LINE2=$(echo "$OUTPUT" | sed -n '2p')
LINE4=$(echo "$OUTPUT" | sed -n '4p')

assert_eq "Unknown command error" "ERROR: unknown command" "$LINE1"
assert_eq "Wrong arg count error" "ERROR: wrong number of arguments" "$LINE2"
assert_eq "Continues after error" "val1" "$LINE4"

########################################
# TEST 6: Basic SCAN
########################################
echo ""
echo "=== Test 6: Basic SCAN ==="
DIR="$DATA_DIR/t6"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT apple fruit
PUT banana yellow
PUT cherry red
PUT date brown
PUT elderberry purple
SCAN banana datf")

SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')
assert_contains "SCAN has banana" "banana	yellow" "$SCAN_OUTPUT"
assert_contains "SCAN has cherry" "cherry	red" "$SCAN_OUTPUT"
assert_contains "SCAN has date" "date	brown" "$SCAN_OUTPUT"
assert_not_contains "SCAN excludes apple" "apple" "$SCAN_OUTPUT"
assert_not_contains "SCAN excludes elderberry" "elderberry" "$SCAN_OUTPUT"

FIRST_KEY=$(echo "$SCAN_OUTPUT" | head -1 | cut -f1)
LAST_KEY=$(echo "$SCAN_OUTPUT" | tail -1 | cut -f1)
assert_eq "SCAN first key is banana" "banana" "$FIRST_KEY"
assert_eq "SCAN last key is date" "date" "$LAST_KEY"

########################################
# TEST 7: SCAN --prefix
########################################
echo ""
echo "=== Test 7: SCAN --prefix ==="
DIR="$DATA_DIR/t7"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT user_1 alice
PUT user_2 bob
PUT admin_1 root
PUT admin_2 admin
SCAN a z --prefix user_")

SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')
assert_contains "SCAN prefix has user_1" "user_1	alice" "$SCAN_OUTPUT"
assert_contains "SCAN prefix has user_2" "user_2	bob" "$SCAN_OUTPUT"
assert_not_contains "SCAN prefix excludes admin_1" "admin_1" "$SCAN_OUTPUT"
assert_not_contains "SCAN prefix excludes admin_2" "admin_2" "$SCAN_OUTPUT"

########################################
# TEST 8: SCAN --limit
########################################
echo ""
echo "=== Test 8: SCAN --limit ==="
DIR="$DATA_DIR/t8"
mkdir -p "$DIR"

INPUT="PUT k01 v01
PUT k02 v02
PUT k03 v03
PUT k04 v04
PUT k05 v05
PUT k06 v06
PUT k07 v07
PUT k08 v08
PUT k09 v09
PUT k10 v10
SCAN k01 k10 --limit 3"

OUTPUT=$(run_kv "$DIR" "$INPUT")
SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')
SCAN_COUNT=$(echo "$SCAN_OUTPUT" | wc -l)
assert_eq "SCAN --limit 3 returns 3 entries" "3" "$SCAN_COUNT"

FIRST=$(echo "$SCAN_OUTPUT" | head -1 | cut -f1)
assert_eq "SCAN limit first is k01" "k01" "$FIRST"

########################################
# TEST 9: SCAN --reverse
########################################
echo ""
echo "=== Test 9: SCAN --reverse ==="
DIR="$DATA_DIR/t9"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT aa 1
PUT bb 2
PUT cc 3
PUT dd 4
PUT ee 5
SCAN aa ef --reverse")

SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')
FIRST_KEY=$(echo "$SCAN_OUTPUT" | head -1 | cut -f1)
LAST_KEY=$(echo "$SCAN_OUTPUT" | tail -1 | cut -f1)
assert_eq "SCAN reverse first key is ee" "ee" "$FIRST_KEY"
assert_eq "SCAN reverse last key is aa" "aa" "$LAST_KEY"

OUTPUT2=$(run_kv "$DIR" "SCAN aa ef --reverse --limit 2")
SCAN_OUTPUT2=$(echo "$OUTPUT2" | grep -P '^\S+\t')
SCAN_COUNT2=$(echo "$SCAN_OUTPUT2" | wc -l)
assert_eq "SCAN reverse limit returns 2 entries" "2" "$SCAN_COUNT2"
FIRST2=$(echo "$SCAN_OUTPUT2" | head -1 | cut -f1)
SECOND2=$(echo "$SCAN_OUTPUT2" | sed -n '2p' | cut -f1)
assert_eq "SCAN reverse limit first is ee" "ee" "$FIRST2"
assert_eq "SCAN reverse limit second is dd" "dd" "$SECOND2"

########################################
# TEST 10: Persistence across restart
########################################
echo ""
echo "=== Test 10: Persistence across restart ==="
DIR="$DATA_DIR/t10"
mkdir -p "$DIR"

run_kv "$DIR" "PUT persist1 value1
PUT persist2 value2
PUT persist3 value3
FLUSH" > /dev/null

OUTPUT=$(run_kv "$DIR" "GET persist1
GET persist2
GET persist3")

EXPECTED="value1
value2
value3"
assert_eq "Persistence after restart" "$EXPECTED" "$OUTPUT"

########################################
# TEST 11: WAL recovery (no explicit flush)
########################################
echo ""
echo "=== Test 11: WAL recovery ==="
DIR="$DATA_DIR/t11"
mkdir -p "$DIR"

run_kv "$DIR" "PUT walkey1 walval1
PUT walkey2 walval2" > /dev/null

OUTPUT=$(run_kv "$DIR" "GET walkey1
GET walkey2")

EXPECTED="walval1
walval2"
assert_eq "WAL recovery" "$EXPECTED" "$OUTPUT"

########################################
# TEST 12: Persistence of deletes
########################################
echo ""
echo "=== Test 12: Persistence of deletes ==="
DIR="$DATA_DIR/t12"
mkdir -p "$DIR"

run_kv "$DIR" "PUT dkey1 dval1
PUT dkey2 dval2
DELETE dkey1
FLUSH" > /dev/null

OUTPUT=$(run_kv "$DIR" "GET dkey1
GET dkey2")

EXPECTED="NOT_FOUND
dval2"
assert_eq "Persistence of deletes" "$EXPECTED" "$OUTPUT"

########################################
# TEST 13: Multiple restarts
########################################
echo ""
echo "=== Test 13: Multiple restarts ==="
DIR="$DATA_DIR/t13"
mkdir -p "$DIR"

run_kv "$DIR" "PUT session1_key value1
FLUSH" > /dev/null

run_kv "$DIR" "PUT session2_key value2
FLUSH" > /dev/null

run_kv "$DIR" "PUT session3_key value3" > /dev/null

OUTPUT=$(run_kv "$DIR" "GET session1_key
GET session2_key
GET session3_key")

EXPECTED="value1
value2
value3"
assert_eq "Multiple restarts preserve data" "$EXPECTED" "$OUTPUT"

########################################
# TEST 14: FLUSH creates SSTables
########################################
echo ""
echo "=== Test 14: FLUSH creates SSTables ==="
DIR="$DATA_DIR/t14"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT k1 v1
PUT k2 v2
FLUSH
STATS")

STATS_OUTPUT=$(echo "$OUTPUT" | grep "=")

L0_COUNT=$(echo "$STATS_OUTPUT" | grep "l0_sstable_count=" | cut -d= -f2)
TOTAL=$((TOTAL + 1))
if [ "$L0_COUNT" -ge 1 ] 2>/dev/null; then
    PASS=$((PASS + 1))
    echo "PASS: L0 SSTable count >= 1 after flush (got $L0_COUNT)"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: L0 SSTable count should be >= 1 after flush (got '$L0_COUNT')"
fi

MT_SIZE=$(echo "$STATS_OUTPUT" | grep "memtable_size=" | cut -d= -f2)
assert_eq "MemTable empty after flush" "0" "$MT_SIZE"

########################################
# TEST 15: COMPACT operation
########################################
echo ""
echo "=== Test 15: COMPACT operation ==="
DIR="$DATA_DIR/t15"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a1 val1
FLUSH
PUT b1 val2
FLUSH
PUT c1 val3
FLUSH
PUT d1 val4
FLUSH
PUT e1 val5
FLUSH
COMPACT
STATS
GET a1
GET b1
GET c1
GET d1
GET e1")

L0_AFTER=$(echo "$OUTPUT" | grep "l0_sstable_count=" | cut -d= -f2)
assert_eq "L0 count is 0 after compact" "0" "$L0_AFTER"

assert_contains "Data survived compact (a1)" "val1" "$OUTPUT"
assert_contains "Data survived compact (b1)" "val2" "$OUTPUT"
assert_contains "Data survived compact (c1)" "val3" "$OUTPUT"
assert_contains "Data survived compact (d1)" "val4" "$OUTPUT"
assert_contains "Data survived compact (e1)" "val5" "$OUTPUT"

########################################
# TEST 16: Compaction with overwrites/deletes
########################################
echo ""
echo "=== Test 16: Compaction with overwrites and deletes ==="
DIR="$DATA_DIR/t16"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT apple red
PUT banana yellow
FLUSH
PUT apple green
PUT cherry pink
FLUSH
DELETE banana
FLUSH
COMPACT
GET apple
GET banana
GET cherry")

GET_APPLE=$(echo "$OUTPUT" | tail -3 | head -1)
GET_BANANA=$(echo "$OUTPUT" | tail -2 | head -1)
GET_CHERRY=$(echo "$OUTPUT" | tail -1)

assert_eq "Compacted overwrite: apple=green" "green" "$GET_APPLE"
assert_eq "Compacted delete: banana=NOT_FOUND" "NOT_FOUND" "$GET_BANANA"
assert_eq "Compacted cherry=pink" "pink" "$GET_CHERRY"

########################################
# TEST 17: Auto-flush on memtable threshold
########################################
echo ""
echo "=== Test 17: Auto-flush when MemTable reaches threshold ==="
DIR="$DATA_DIR/t17"
mkdir -p "$DIR"

AUTO_INPUT=""
for i in $(seq 1 100); do
    KEY=$(printf "autokey_%04d" $i)
    VAL=$(printf "autoval_%04d_padding_to_make_this_long_enough_for_threshold" $i)
    AUTO_INPUT="${AUTO_INPUT}PUT ${KEY} ${VAL}
"
done
AUTO_INPUT="${AUTO_INPUT}STATS"

OUTPUT=$(run_kv "$DIR" "$AUTO_INPUT")
SST_COUNT=$(echo "$OUTPUT" | grep "total_sstable_count=" | cut -d= -f2)

TOTAL=$((TOTAL + 1))
if [ "$SST_COUNT" -ge 1 ] 2>/dev/null; then
    PASS=$((PASS + 1))
    echo "PASS: Auto-flush triggered (SSTable count=$SST_COUNT)"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: Auto-flush not triggered (SSTable count='$SST_COUNT')"
fi

########################################
# TEST 18: Basic snapshot
########################################
echo ""
echo "=== Test 18: Basic snapshot ==="
DIR="$DATA_DIR/t18"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT key1 val1
SNAPSHOT
PUT key1 val2
SNAP_GET 1 key1
GET key1")

SNAP_LINE=$(echo "$OUTPUT" | sed -n '2p')
SNAP_GET_LINE=$(echo "$OUTPUT" | sed -n '4p')
GET_LINE=$(echo "$OUTPUT" | sed -n '5p')

assert_eq "SNAPSHOT returns SNAP:1" "SNAP:1" "$SNAP_LINE"
assert_eq "SNAP_GET sees old value" "val1" "$SNAP_GET_LINE"
assert_eq "GET sees new value" "val2" "$GET_LINE"

########################################
# TEST 19: Snapshot isolation from deletes
########################################
echo ""
echo "=== Test 19: Snapshot isolation from deletes ==="
DIR="$DATA_DIR/t19"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT key1 val1
SNAPSHOT
DELETE key1
SNAP_GET 1 key1
GET key1")

SNAP_GET_LINE=$(echo "$OUTPUT" | sed -n '4p')
GET_LINE=$(echo "$OUTPUT" | sed -n '5p')

assert_eq "SNAP_GET sees value before delete" "val1" "$SNAP_GET_LINE"
assert_eq "GET sees NOT_FOUND after delete" "NOT_FOUND" "$GET_LINE"

########################################
# TEST 20: SNAP_SCAN
########################################
echo ""
echo "=== Test 20: SNAP_SCAN ==="
DIR="$DATA_DIR/t20"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT aa 1
PUT bb 2
PUT cc 3
PUT dd 4
PUT ee 5
SNAPSHOT
PUT ff 6
PUT gg 7
DELETE bb
SNAP_SCAN 1 aa zz")

SNAP_SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')
assert_contains "SNAP_SCAN has aa" "aa	1" "$SNAP_SCAN_OUTPUT"
assert_contains "SNAP_SCAN has bb (not deleted in snapshot)" "bb	2" "$SNAP_SCAN_OUTPUT"
assert_contains "SNAP_SCAN has cc" "cc	3" "$SNAP_SCAN_OUTPUT"
assert_contains "SNAP_SCAN has dd" "dd	4" "$SNAP_SCAN_OUTPUT"
assert_contains "SNAP_SCAN has ee" "ee	5" "$SNAP_SCAN_OUTPUT"
assert_not_contains "SNAP_SCAN excludes ff (added after snapshot)" "ff	" "$SNAP_SCAN_OUTPUT"
assert_not_contains "SNAP_SCAN excludes gg (added after snapshot)" "gg	" "$SNAP_SCAN_OUTPUT"

########################################
# TEST 21: SNAP_RELEASE and invalid snapshot
########################################
echo ""
echo "=== Test 21: SNAP_RELEASE and invalid snapshot ==="
DIR="$DATA_DIR/t21"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT key1 val1
SNAPSHOT
SNAP_RELEASE 1
SNAP_GET 1 key1
SNAP_GET 999 key1")

RELEASE_LINE=$(echo "$OUTPUT" | sed -n '3p')
INVALID1=$(echo "$OUTPUT" | sed -n '4p')
INVALID2=$(echo "$OUTPUT" | sed -n '5p')

assert_eq "SNAP_RELEASE outputs OK" "OK" "$RELEASE_LINE"
assert_eq "SNAP_GET released snapshot is error" "ERROR: invalid snapshot" "$INVALID1"
assert_eq "SNAP_GET nonexistent snapshot is error" "ERROR: invalid snapshot" "$INVALID2"

########################################
# TEST 22: Multiple snapshots
########################################
echo ""
echo "=== Test 22: Multiple snapshots ==="
DIR="$DATA_DIR/t22"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT k1 v1
SNAPSHOT
PUT k1 v2
SNAPSHOT
PUT k1 v3
SNAP_GET 1 k1
SNAP_GET 2 k1
GET k1")

SNAP1_LINE=$(echo "$OUTPUT" | sed -n '2p')
SNAP2_LINE=$(echo "$OUTPUT" | sed -n '4p')
SNAPGET1=$(echo "$OUTPUT" | sed -n '6p')
SNAPGET2=$(echo "$OUTPUT" | sed -n '7p')
GETLINE=$(echo "$OUTPUT" | sed -n '8p')

assert_eq "First SNAPSHOT is SNAP:1" "SNAP:1" "$SNAP1_LINE"
assert_eq "Second SNAPSHOT is SNAP:2" "SNAP:2" "$SNAP2_LINE"
assert_eq "SNAP_GET 1 sees v1" "v1" "$SNAPGET1"
assert_eq "SNAP_GET 2 sees v2" "v2" "$SNAPGET2"
assert_eq "GET sees v3" "v3" "$GETLINE"

########################################
# TEST 23: Basic transaction
########################################
echo ""
echo "=== Test 23: Basic transaction ==="
DIR="$DATA_DIR/t23"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "BEGIN
TX_PUT 1 key1 hello
TX_GET 1 key1
COMMIT 1
GET key1")

BEGIN_LINE=$(echo "$OUTPUT" | sed -n '1p')
TXPUT_LINE=$(echo "$OUTPUT" | sed -n '2p')
TXGET_LINE=$(echo "$OUTPUT" | sed -n '3p')
COMMIT_LINE=$(echo "$OUTPUT" | sed -n '4p')
GET_LINE=$(echo "$OUTPUT" | sed -n '5p')

assert_eq "BEGIN returns TX:1" "TX:1" "$BEGIN_LINE"
assert_eq "TX_PUT returns OK" "OK" "$TXPUT_LINE"
assert_eq "TX_GET sees buffered write" "hello" "$TXGET_LINE"
assert_match "COMMIT returns OK with seqnum" "^OK [0-9]+" "$COMMIT_LINE"
assert_eq "GET sees committed value" "hello" "$GET_LINE"

########################################
# TEST 24: Transaction isolation
########################################
echo ""
echo "=== Test 24: Transaction isolation ==="
DIR="$DATA_DIR/t24"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT key1 before
BEGIN
TX_PUT 1 key1 after
TX_GET 1 key1
GET key1
COMMIT 1
GET key1")

TXGET_LINE=$(echo "$OUTPUT" | sed -n '4p')
GET_BEFORE_LINE=$(echo "$OUTPUT" | sed -n '5p')
GET_AFTER_LINE=$(echo "$OUTPUT" | sed -n '7p')

assert_eq "TX_GET sees own write" "after" "$TXGET_LINE"
assert_eq "GET outside tx sees old value" "before" "$GET_BEFORE_LINE"
assert_eq "GET after commit sees new value" "after" "$GET_AFTER_LINE"

########################################
# TEST 25: Transaction rollback
########################################
echo ""
echo "=== Test 25: Transaction rollback ==="
DIR="$DATA_DIR/t25"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "BEGIN
TX_PUT 1 rollkey rollval
TX_GET 1 rollkey
ROLLBACK 1
GET rollkey
TX_GET 1 rollkey")

TXGET_LINE=$(echo "$OUTPUT" | sed -n '3p')
ROLLBACK_LINE=$(echo "$OUTPUT" | sed -n '4p')
GET_LINE=$(echo "$OUTPUT" | sed -n '5p')
INVALID_LINE=$(echo "$OUTPUT" | sed -n '6p')

assert_eq "TX_GET before rollback sees val" "rollval" "$TXGET_LINE"
assert_eq "ROLLBACK returns OK" "OK" "$ROLLBACK_LINE"
assert_eq "GET after rollback is NOT_FOUND" "NOT_FOUND" "$GET_LINE"
assert_eq "TX_GET after rollback is error" "ERROR: invalid transaction" "$INVALID_LINE"

########################################
# TEST 26: Transaction conflict
########################################
echo ""
echo "=== Test 26: Transaction conflict ==="
DIR="$DATA_DIR/t26"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT key1 v1
BEGIN
BEGIN
TX_PUT 1 key1 v2
TX_PUT 2 key1 v3
COMMIT 1
COMMIT 2")

COMMIT1_LINE=$(echo "$OUTPUT" | sed -n '6p')
COMMIT2_LINE=$(echo "$OUTPUT" | sed -n '7p')

assert_match "COMMIT 1 succeeds" "^OK [0-9]+" "$COMMIT1_LINE"
assert_eq "COMMIT 2 conflicts" "CONFLICT" "$COMMIT2_LINE"

########################################
# TEST 27: TX_DELETE in transaction
########################################
echo ""
echo "=== Test 27: TX_DELETE in transaction ==="
DIR="$DATA_DIR/t27"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "BEGIN
TX_PUT 1 k1 v1
TX_DELETE 1 k1
TX_GET 1 k1
COMMIT 1
GET k1")

TXDEL_LINE=$(echo "$OUTPUT" | sed -n '3p')
TXGET_LINE=$(echo "$OUTPUT" | sed -n '4p')
GET_LINE=$(echo "$OUTPUT" | sed -n '6p')

assert_eq "TX_DELETE returns OK" "OK" "$TXDEL_LINE"
assert_eq "TX_GET after TX_DELETE is NOT_FOUND" "NOT_FOUND" "$TXGET_LINE"
assert_eq "GET after commit with delete is NOT_FOUND" "NOT_FOUND" "$GET_LINE"

########################################
# TEST 28: TX_SCAN
########################################
echo ""
echo "=== Test 28: TX_SCAN ==="
DIR="$DATA_DIR/t28"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a 1
PUT b 2
PUT c 3
BEGIN
TX_PUT 1 d 4
TX_DELETE 1 b
TX_SCAN 1 a z")

TX_SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')
assert_contains "TX_SCAN has a" "a	1" "$TX_SCAN_OUTPUT"
assert_not_contains "TX_SCAN excludes deleted b" "b	2" "$TX_SCAN_OUTPUT"
assert_contains "TX_SCAN has c" "c	3" "$TX_SCAN_OUTPUT"
assert_contains "TX_SCAN has d (added by tx)" "d	4" "$TX_SCAN_OUTPUT"

########################################
# TEST 29: Basic BATCH
########################################
echo ""
echo "=== Test 29: Basic BATCH ==="
DIR="$DATA_DIR/t29"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "BATCH 3
PUT k1 v1
PUT k2 v2
DELETE k3
GET k1
GET k2")

BATCH_LINE=$(echo "$OUTPUT" | sed -n '1p')
GET_K1=$(echo "$OUTPUT" | sed -n '2p')
GET_K2=$(echo "$OUTPUT" | sed -n '3p')

assert_match "BATCH outputs OK with seqnum" "^OK [0-9]+" "$BATCH_LINE"
assert_eq "GET k1 after batch" "v1" "$GET_K1"
assert_eq "GET k2 after batch" "v2" "$GET_K2"

########################################
# TEST 30: BATCH atomicity with snapshots
########################################
echo ""
echo "=== Test 30: BATCH atomicity ==="
DIR="$DATA_DIR/t30"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "SNAPSHOT
BATCH 2
PUT a 1
PUT b 2
SNAPSHOT
SNAP_GET 1 a
SNAP_GET 1 b
SNAP_GET 2 a
SNAP_GET 2 b")

SNAP1_A=$(echo "$OUTPUT" | sed -n '4p')
SNAP1_B=$(echo "$OUTPUT" | sed -n '5p')
SNAP2_A=$(echo "$OUTPUT" | sed -n '6p')
SNAP2_B=$(echo "$OUTPUT" | sed -n '7p')

assert_eq "Snapshot before BATCH: a NOT_FOUND" "NOT_FOUND" "$SNAP1_A"
assert_eq "Snapshot before BATCH: b NOT_FOUND" "NOT_FOUND" "$SNAP1_B"
assert_eq "Snapshot after BATCH: a visible" "1" "$SNAP2_A"
assert_eq "Snapshot after BATCH: b visible" "2" "$SNAP2_B"

########################################
# TEST 31: Range tombstone across flush
########################################
echo ""
echo "=== Test 31: Range tombstone across flush ==="
DIR="$DATA_DIR/t31"
mkdir -p "$DIR"

run_kv "$DIR" "PUT aa 1
PUT bb 2
PUT cc 3
PUT dd 4
PUT ee 5
FLUSH
DELETE_RANGE bb dd
FLUSH" > /dev/null

OUTPUT=$(run_kv "$DIR" "SCAN aa zz")
SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')

assert_contains "After restart: aa survives range delete" "aa	1" "$SCAN_OUTPUT"
assert_not_contains "After restart: bb is range deleted" "bb	" "$SCAN_OUTPUT"
assert_not_contains "After restart: cc is range deleted" "cc	" "$SCAN_OUTPUT"
assert_not_contains "After restart: dd is range deleted" "dd	" "$SCAN_OUTPUT"
assert_contains "After restart: ee survives range delete" "ee	5" "$SCAN_OUTPUT"

########################################
# TEST 32: Range tombstone with newer PUT
########################################
echo ""
echo "=== Test 32: Range tombstone with newer PUT ==="
DIR="$DATA_DIR/t32"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a 1
PUT b 2
PUT c 3
DELETE_RANGE a c
PUT b new
GET a
GET b
GET c")

GET_A=$(echo "$OUTPUT" | tail -3 | head -1)
GET_B=$(echo "$OUTPUT" | tail -2 | head -1)
GET_C=$(echo "$OUTPUT" | tail -1)

assert_eq "Range deleted: a NOT_FOUND" "NOT_FOUND" "$GET_A"
assert_eq "Newer PUT survives range tombstone: b=new" "new" "$GET_B"
assert_eq "Range deleted: c NOT_FOUND" "NOT_FOUND" "$GET_C"

########################################
# TEST 33: STATS format
########################################
echo ""
echo "=== Test 33: STATS format ==="
DIR="$DATA_DIR/t33"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a value
STATS")

assert_contains "STATS has memtable_size" "memtable_size=" "$OUTPUT"
assert_contains "STATS has l0_sstable_count" "l0_sstable_count=" "$OUTPUT"
assert_contains "STATS has total_sstable_count" "total_sstable_count=" "$OUTPUT"
assert_contains "STATS has total_keys" "total_keys=" "$OUTPUT"
assert_contains "STATS has wal_size" "wal_size=" "$OUTPUT"
assert_contains "STATS has current_seqnum" "current_seqnum=" "$OUTPUT"
assert_contains "STATS has open_snapshots" "open_snapshots=" "$OUTPUT"
assert_contains "STATS has open_transactions" "open_transactions=" "$OUTPUT"

########################################
# TEST 34: Large dataset (500 keys)
########################################
echo ""
echo "=== Test 34: Large dataset (500 keys) ==="
DIR="$DATA_DIR/t34"
mkdir -p "$DIR"

LARGE_INPUT=""
for i in $(seq 1 500); do
    KEY=$(printf "key_%05d" $i)
    VAL="value_for_${i}_with_some_padding_data"
    LARGE_INPUT="${LARGE_INPUT}PUT ${KEY} ${VAL}
"
done
LARGE_INPUT="${LARGE_INPUT}FLUSH
STATS
GET key_00001
GET key_00250
GET key_00500
SCAN key_00100 key_00106"

OUTPUT=$(run_kv "$DIR" "$LARGE_INPUT")

assert_contains "Large dataset GET first" "value_for_1_with_some_padding_data" "$OUTPUT"
assert_contains "Large dataset GET middle" "value_for_250_with_some_padding_data" "$OUTPUT"
assert_contains "Large dataset GET last" "value_for_500_with_some_padding_data" "$OUTPUT"

TOTAL_KEYS_VAL=$(echo "$OUTPUT" | grep "total_keys=" | cut -d= -f2)
assert_eq "Total keys count is 500" "500" "$TOTAL_KEYS_VAL"

SCAN_RESULT=$(echo "$OUTPUT" | grep -P '^key_001')
assert_contains "Large SCAN has key_00100" "key_00100" "$SCAN_RESULT"
assert_contains "Large SCAN has key_00105" "key_00105" "$SCAN_RESULT"

########################################
# TEST 35: SCAN excludes all tombstoned entries
########################################
echo ""
echo "=== Test 35: SCAN excludes all tombstoned entries ==="
DIR="$DATA_DIR/t35"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT aa 1
PUT bb 2
PUT cc 3
PUT dd 4
DELETE bb
SCAN aa de")

SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')
assert_contains "SCAN has aa" "aa	1" "$SCAN_OUTPUT"
assert_not_contains "SCAN excludes deleted bb" "bb	2" "$SCAN_OUTPUT"
assert_contains "SCAN has cc" "cc	3" "$SCAN_OUTPUT"
assert_contains "SCAN has dd" "dd	4" "$SCAN_OUTPUT"

########################################
# TEST 36: SCAN with --prefix --limit --reverse combined
########################################
echo ""
echo "=== Test 36: SCAN with --prefix --limit --reverse ==="
DIR="$DATA_DIR/t36"
mkdir -p "$DIR"

INPUT="PUT admin_01 a1
PUT admin_02 a2
PUT admin_03 a3
PUT admin_04 a4
PUT admin_05 a5
PUT user_01 u1
PUT user_02 u2
PUT user_03 u3
PUT user_04 u4
PUT user_05 u5
PUT user_06 u6
PUT user_07 u7
PUT user_08 u8
PUT user_09 u9
PUT user_10 u10
SCAN a z --prefix user_ --limit 3 --reverse"

OUTPUT=$(run_kv "$DIR" "$INPUT")
SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')

SCAN_COUNT=$(echo "$SCAN_OUTPUT" | wc -l)
assert_eq "Combined flags: 3 results" "3" "$SCAN_COUNT"

FIRST=$(echo "$SCAN_OUTPUT" | head -1 | cut -f1)
SECOND=$(echo "$SCAN_OUTPUT" | sed -n '2p' | cut -f1)
THIRD=$(echo "$SCAN_OUTPUT" | sed -n '3p' | cut -f1)
assert_eq "Combined flags first is user_10" "user_10" "$FIRST"
assert_eq "Combined flags second is user_09" "user_09" "$SECOND"
assert_eq "Combined flags third is user_08" "user_08" "$THIRD"

assert_not_contains "Combined flags: no admin keys" "admin_" "$SCAN_OUTPUT"

########################################
# TEST 37: SSTable binary footer verification
########################################
echo ""
echo "=== Test 37: SSTable binary footer verification ==="
DIR="$DATA_DIR/t37"
mkdir -p "$DIR"

run_kv "$DIR" "PUT key1 value1
PUT key2 value2
PUT key3 value3
FLUSH" > /dev/null

SST_FILE=$(ls "$DIR"/*.sst 2>/dev/null | head -1)
if [ -z "$SST_FILE" ]; then
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
    echo "FAIL: No SSTable file found"
else
    MAGIC=$(python3 -c "
import struct, sys
with open('$SST_FILE', 'rb') as f:
    f.seek(-8, 2)
    magic = struct.unpack('<Q', f.read(8))[0]
    print(hex(magic))
")
    assert_eq "SSTable magic number" "0x4c534d5453535400" "$MAGIC"

    FOOTER_DATA=$(python3 -c "
import struct, sys
with open('$SST_FILE', 'rb') as f:
    fsize = f.seek(0, 2)
    f.seek(-76, 2)
    data = f.read(76)
    idx_off, idx_sz = struct.unpack_from('<QI', data, 0)
    bloom_off, bloom_sz = struct.unpack_from('<QI', data, 12)
    rt_off, rt_sz = struct.unpack_from('<QI', data, 24)
    key_count, data_size = struct.unpack_from('<QQ', data, 36)
    min_seq, max_seq = struct.unpack_from('<QQ', data, 52)
    magic = struct.unpack_from('<Q', data, 68)[0]
    valid = 1 if (idx_off + idx_sz <= fsize and bloom_off + bloom_sz <= fsize and rt_off + rt_sz <= fsize) else 0
    print(f'{key_count} {min_seq} {max_seq} {valid} {hex(magic)}')
")
    KEY_COUNT=$(echo "$FOOTER_DATA" | awk '{print $1}')
    MIN_SEQ=$(echo "$FOOTER_DATA" | awk '{print $2}')
    MAX_SEQ=$(echo "$FOOTER_DATA" | awk '{print $3}')
    VALID=$(echo "$FOOTER_DATA" | awk '{print $4}')
    FMAGIC=$(echo "$FOOTER_DATA" | awk '{print $5}')

    assert_eq "SSTable footer key_count" "3" "$KEY_COUNT"
    assert_eq "SSTable footer min_seqnum is 1" "1" "$MIN_SEQ"
    assert_eq "SSTable footer max_seqnum is 3" "3" "$MAX_SEQ"
    assert_eq "SSTable footer sections within file" "1" "$VALID"
    assert_eq "SSTable footer magic at offset 68" "0x4c534d5453535400" "$FMAGIC"
fi

########################################
# TEST 38: WAL binary format verification (with expire_at)
########################################
echo ""
echo "=== Test 38: WAL binary format verification ==="
DIR="$DATA_DIR/t38"
mkdir -p "$DIR"

{ echo "PUT testkey testvalue"; sleep 5; } | "$BINARY" --data-dir "$DIR" 2>/dev/null &
WAL_PID=$!
sleep 1
kill -9 $WAL_PID 2>/dev/null
wait $WAL_PID 2>/dev/null

WAL_FILE=$(ls "$DIR"/wal* 2>/dev/null | head -1)
if [ -z "$WAL_FILE" ]; then
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
    echo "FAIL: No WAL file found"
else
    # New format: entry_type(1) + op(1) + seqnum(8) + expire_at(8) + key_len(4) + key + val_len(4) + value + crc(4)
    WAL_RESULT=$(python3 -c "
import struct, sys, binascii
with open('$WAL_FILE', 'rb') as f:
    data = f.read()
if len(data) < 30:
    print('TOO_SHORT')
    sys.exit(0)
pos = 0
entry_type = data[pos]; pos += 1
op = data[pos]; pos += 1
seqnum = struct.unpack_from('<Q', data, pos)[0]; pos += 8
expire_at = struct.unpack_from('<Q', data, pos)[0]; pos += 8
key_len = struct.unpack_from('<I', data, pos)[0]; pos += 4
key = data[pos:pos+key_len].decode('utf-8'); pos += key_len
val_len = struct.unpack_from('<I', data, pos)[0]; pos += 4
val = data[pos:pos+val_len].decode('utf-8'); pos += val_len
crc_stored = struct.unpack_from('<I', data, pos)[0]; pos += 4
crc_computed = binascii.crc32(data[:pos-4]) & 0xffffffff
print(f'{entry_type} {op} {seqnum} {expire_at} {key} {val} {1 if crc_stored == crc_computed else 0}')
")
    ETYPE=$(echo "$WAL_RESULT" | awk '{print $1}')
    OPT=$(echo "$WAL_RESULT" | awk '{print $2}')
    SEQ=$(echo "$WAL_RESULT" | awk '{print $3}')
    EA=$(echo "$WAL_RESULT" | awk '{print $4}')
    WKEY=$(echo "$WAL_RESULT" | awk '{print $5}')
    WVAL=$(echo "$WAL_RESULT" | awk '{print $6}')
    CRC_OK=$(echo "$WAL_RESULT" | awk '{print $7}')

    assert_eq "WAL entry_type is 1 (single)" "1" "$ETYPE"
    assert_eq "WAL op is 1 (PUT)" "1" "$OPT"
    assert_eq "WAL seqnum is 1" "1" "$SEQ"
    assert_eq "WAL expire_at is 0 (no TTL)" "0" "$EA"
    assert_eq "WAL key is testkey" "testkey" "$WKEY"
    assert_eq "WAL value is testvalue" "testvalue" "$WVAL"
    assert_eq "WAL CRC-32 matches" "1" "$CRC_OK"
fi

########################################
# TEST 39: Bloom filter false positive rate
########################################
echo ""
echo "=== Test 39: Bloom filter false positive rate ==="
DIR="$DATA_DIR/t39"
mkdir -p "$DIR"

BLOOM_INPUT=""
for i in $(seq 1 1000); do
    BLOOM_INPUT="${BLOOM_INPUT}PUT bloom_key_$(printf '%04d' $i) val_$i
"
done
BLOOM_INPUT="${BLOOM_INPUT}FLUSH"
run_kv "$DIR" "$BLOOM_INPUT" > /dev/null

BLOOM_TEST=""
for i in $(seq 1 1000); do
    BLOOM_TEST="${BLOOM_TEST}GET nonexist_$(printf '%04d' $i)
"
done
BLOOM_OUTPUT=$(run_kv "$DIR" "$BLOOM_TEST")

NOT_FOUND_COUNT=$(echo "$BLOOM_OUTPUT" | grep -c "NOT_FOUND")
assert_eq "Bloom filter: all 1000 non-existent keys return NOT_FOUND" "1000" "$NOT_FOUND_COUNT"

SST_FILE=$(ls "$DIR"/*.sst 2>/dev/null | head -1)
if [ -n "$SST_FILE" ]; then
    BLOOM_SIZE=$(python3 -c "
import struct
with open('$SST_FILE', 'rb') as f:
    f.seek(-76, 2)
    data = f.read(76)
    bloom_off, bloom_sz = struct.unpack_from('<QI', data, 12)
    print(bloom_sz)
")
    TOTAL=$((TOTAL + 1))
    if [ "$BLOOM_SIZE" -gt 0 ] 2>/dev/null; then
        PASS=$((PASS + 1))
        echo "PASS: Bloom filter section size > 0 ($BLOOM_SIZE bytes)"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: Bloom filter section size should be > 0 (got $BLOOM_SIZE)"
    fi
fi

########################################
# TEST 40: Compaction preserves snapshot visibility
########################################
echo ""
echo "=== Test 40: Compaction preserves snapshot visibility ==="
DIR="$DATA_DIR/t40"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a val_a_old
PUT b val_b_old
PUT c val_c_old
FLUSH
SNAPSHOT
PUT a val_a_new
PUT b val_b_new
PUT d val_d_new
FLUSH
COMPACT
SNAP_GET 1 a
SNAP_GET 1 b
SNAP_GET 1 c
SNAP_GET 1 d
GET a
GET b")

SNAP_A=$(echo "$OUTPUT" | sed -n '11p')
SNAP_B=$(echo "$OUTPUT" | sed -n '12p')
SNAP_C=$(echo "$OUTPUT" | sed -n '13p')
SNAP_D=$(echo "$OUTPUT" | sed -n '14p')
GET_A=$(echo "$OUTPUT" | sed -n '15p')
GET_B=$(echo "$OUTPUT" | sed -n '16p')

assert_eq "Snapshot sees old value a after compact" "val_a_old" "$SNAP_A"
assert_eq "Snapshot sees old value b after compact" "val_b_old" "$SNAP_B"
assert_eq "Snapshot sees old value c after compact" "val_c_old" "$SNAP_C"
assert_eq "Snapshot sees NOT_FOUND for d (added after snapshot)" "NOT_FOUND" "$SNAP_D"
assert_eq "GET sees new value a after compact" "val_a_new" "$GET_A"
assert_eq "GET sees new value b after compact" "val_b_new" "$GET_B"

########################################
# TEST 41: TX_DELETE_RANGE conflict detection
########################################
echo ""
echo "=== Test 41: TX_DELETE_RANGE conflict detection ==="
DIR="$DATA_DIR/t41"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT k1 v1
PUT k2 v2
PUT k3 v3
BEGIN
BEGIN
TX_DELETE_RANGE 1 k1 k3
TX_PUT 2 k2 updated
COMMIT 1
COMMIT 2")

LINE8=$(echo "$OUTPUT" | sed -n '8p')
LINE9=$(echo "$OUTPUT" | sed -n '9p')

assert_match "TX_DELETE_RANGE commit succeeds" "^OK [0-9]" "$LINE8"
assert_eq "TX_PUT k2 conflicts with DELETE_RANGE" "CONFLICT" "$LINE9"

########################################
# TEST 42: BATCH with DELETE_RANGE
########################################
echo ""
echo "=== Test 42: BATCH with DELETE_RANGE ==="
DIR="$DATA_DIR/t42"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a 1
PUT b 2
PUT c 3
PUT d 4
PUT e 5
BATCH 3
PUT f 6
DELETE_RANGE b d
DELETE a
GET a
GET b
GET c
GET d
GET e
GET f")

BATCH_LINE=$(echo "$OUTPUT" | sed -n '6p')
GET_A=$(echo "$OUTPUT" | sed -n '7p')
GET_B=$(echo "$OUTPUT" | sed -n '8p')
GET_C=$(echo "$OUTPUT" | sed -n '9p')
GET_D=$(echo "$OUTPUT" | sed -n '10p')
GET_E=$(echo "$OUTPUT" | sed -n '11p')
GET_F=$(echo "$OUTPUT" | sed -n '12p')

assert_match "BATCH with DELETE_RANGE outputs OK" "^OK [0-9]" "$BATCH_LINE"
assert_eq "BATCH: a is deleted" "NOT_FOUND" "$GET_A"
assert_eq "BATCH: b is range-deleted" "NOT_FOUND" "$GET_B"
assert_eq "BATCH: c is range-deleted" "NOT_FOUND" "$GET_C"
assert_eq "BATCH: d is range-deleted" "NOT_FOUND" "$GET_D"
assert_eq "BATCH: e survives" "5" "$GET_E"
assert_eq "BATCH: f is added" "6" "$GET_F"

########################################
# TEST 43: Precise STATS verification
########################################
echo ""
echo "=== Test 43: Precise STATS verification ==="
DIR="$DATA_DIR/t43"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT x 1
PUT y 2
PUT z 3
DELETE y
SNAPSHOT
BEGIN
STATS")

STATS_OUTPUT=$(echo "$OUTPUT" | grep "=")
SEQNUM=$(echo "$STATS_OUTPUT" | grep "current_seqnum" | cut -d= -f2)
TOTAL_KEYS=$(echo "$STATS_OUTPUT" | grep "^total_keys" | cut -d= -f2)
OPEN_SNAP=$(echo "$STATS_OUTPUT" | grep "open_snapshots" | cut -d= -f2)
OPEN_TX=$(echo "$STATS_OUTPUT" | grep "open_transactions" | cut -d= -f2)

assert_eq "STATS current_seqnum is 4" "4" "$SEQNUM"
assert_eq "STATS total_keys is 2 (x,z live)" "2" "$TOTAL_KEYS"
assert_eq "STATS open_snapshots is 1" "1" "$OPEN_SNAP"
assert_eq "STATS open_transactions is 1" "1" "$OPEN_TX"

########################################
# TEST 44: Sequence number continuity across restart
########################################
echo ""
echo "=== Test 44: Sequence number continuity across restart ==="
DIR="$DATA_DIR/t44"
mkdir -p "$DIR"

run_kv "$DIR" "PUT s1 val1
PUT s2 val2
PUT s3 val3" > /dev/null

OUTPUT=$(run_kv "$DIR" "PUT s4 val4
PUT s5 val5
STATS")

LINE1=$(echo "$OUTPUT" | sed -n '1p')
LINE2=$(echo "$OUTPUT" | sed -n '2p')
SEQNUM=$(echo "$OUTPUT" | grep "current_seqnum" | cut -d= -f2)

assert_match "Seqnum continues: s4 gets OK 4" "^OK 4$" "$LINE1"
assert_match "Seqnum continues: s5 gets OK 5" "^OK 5$" "$LINE2"
assert_eq "current_seqnum is 5 after restart" "5" "$SEQNUM"

########################################
# TEST 45: Snapshot + range tombstone interaction
########################################
echo ""
echo "=== Test 45: Snapshot + range tombstone interaction ==="
DIR="$DATA_DIR/t45"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a 1
PUT b 2
PUT c 3
PUT d 4
PUT e 5
SNAPSHOT
DELETE_RANGE b d
GET b
GET c
SNAP_GET 1 b
SNAP_GET 1 c
SNAP_SCAN 1 a f")

GET_B=$(echo "$OUTPUT" | sed -n '8p')
GET_C=$(echo "$OUTPUT" | sed -n '9p')
SNAP_B=$(echo "$OUTPUT" | sed -n '10p')
SNAP_C=$(echo "$OUTPUT" | sed -n '11p')
SNAP_SCAN=$(echo "$OUTPUT" | grep -P '^\S+\t')

assert_eq "GET b after range delete is NOT_FOUND" "NOT_FOUND" "$GET_B"
assert_eq "GET c after range delete is NOT_FOUND" "NOT_FOUND" "$GET_C"
assert_eq "SNAP_GET b still visible in snapshot" "2" "$SNAP_B"
assert_eq "SNAP_GET c still visible in snapshot" "3" "$SNAP_C"
assert_contains "SNAP_SCAN has a" "a	1" "$SNAP_SCAN"
assert_contains "SNAP_SCAN has b (not deleted in snapshot)" "b	2" "$SNAP_SCAN"
assert_contains "SNAP_SCAN has c (not deleted in snapshot)" "c	3" "$SNAP_SCAN"
assert_contains "SNAP_SCAN has d" "d	4" "$SNAP_SCAN"
assert_contains "SNAP_SCAN has e" "e	5" "$SNAP_SCAN"

########################################
# TEST 46: Complex multi-transaction with TX_SCAN
########################################
echo ""
echo "=== Test 46: Complex multi-transaction with TX_SCAN ==="
DIR="$DATA_DIR/t46"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT item_01 apple
PUT item_02 banana
PUT item_03 cherry
PUT item_04 date
PUT item_05 elderberry
BEGIN
TX_PUT 1 item_02 BANANA
TX_DELETE 1 item_04
TX_PUT 1 item_06 fig
TX_SCAN 1 item_01 item_06 --prefix item_ --limit 4")

TX_SCAN_OUT=$(echo "$OUTPUT" | grep -P '^item_\d+\t')
TX_SCAN_COUNT=$(echo "$TX_SCAN_OUT" | wc -l)

assert_eq "TX_SCAN with prefix+limit returns 4" "4" "$TX_SCAN_COUNT"
FIRST_KEY=$(echo "$TX_SCAN_OUT" | head -1 | cut -f1)
FIRST_VAL=$(echo "$TX_SCAN_OUT" | head -1 | cut -f2)
SECOND_VAL=$(echo "$TX_SCAN_OUT" | sed -n '2p' | cut -f2)
assert_eq "TX_SCAN first key" "item_01" "$FIRST_KEY"
assert_eq "TX_SCAN first val is apple" "apple" "$FIRST_VAL"
assert_eq "TX_SCAN sees buffered BANANA" "BANANA" "$SECOND_VAL"
assert_not_contains "TX_SCAN excludes deleted item_04" "item_04" "$TX_SCAN_OUT"

########################################
# TEST 47: WAL batch entry format (with expire_at)
########################################
echo ""
echo "=== Test 47: WAL batch entry format ==="
DIR="$DATA_DIR/t47"
mkdir -p "$DIR"

{ printf "BATCH 2\nPUT bk1 bv1\nPUT bk2 bv2\n"; sleep 5; } | "$BINARY" --data-dir "$DIR" 2>/dev/null &
WAL_BATCH_PID=$!
sleep 1
kill -9 $WAL_BATCH_PID 2>/dev/null
wait $WAL_BATCH_PID 2>/dev/null

WAL_FILE=$(ls "$DIR"/wal* 2>/dev/null | head -1)
if [ -z "$WAL_FILE" ]; then
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
    echo "FAIL: No WAL file found for batch test"
else
    # New format: entry_type(1) + seqnum(8) + op_count(4) + [op(1) + expire_at(8) + key_len(4) + key + val_len(4) + val]... + crc(4)
    BATCH_RESULT=$(python3 -c "
import struct, sys, binascii
with open('$WAL_FILE', 'rb') as f:
    data = f.read()
if len(data) < 14:
    print('TOO_SHORT')
    sys.exit(0)
pos = 0
entry_type = data[pos]; pos += 1
seqnum = struct.unpack_from('<Q', data, pos)[0]; pos += 8
op_count = struct.unpack_from('<I', data, pos)[0]; pos += 4
keys = []
expire_ats = []
for i in range(op_count):
    op = data[pos]; pos += 1
    ea = struct.unpack_from('<Q', data, pos)[0]; pos += 8
    kl = struct.unpack_from('<I', data, pos)[0]; pos += 4
    k = data[pos:pos+kl].decode(); pos += kl
    vl = struct.unpack_from('<I', data, pos)[0]; pos += 4
    v = data[pos:pos+vl].decode(); pos += vl
    keys.append(k)
    expire_ats.append(ea)
crc_stored = struct.unpack_from('<I', data, pos)[0]; pos += 4
crc_computed = binascii.crc32(data[:pos-4]) & 0xffffffff
print(f'{entry_type} {seqnum} {op_count} {keys[0]} {keys[1]} {expire_ats[0]} {expire_ats[1]} {1 if crc_stored == crc_computed else 0}')
")
    BETYPE=$(echo "$BATCH_RESULT" | awk '{print $1}')
    BESEQ=$(echo "$BATCH_RESULT" | awk '{print $2}')
    BECOUNT=$(echo "$BATCH_RESULT" | awk '{print $3}')
    BEK1=$(echo "$BATCH_RESULT" | awk '{print $4}')
    BEK2=$(echo "$BATCH_RESULT" | awk '{print $5}')
    BEEA1=$(echo "$BATCH_RESULT" | awk '{print $6}')
    BEEA2=$(echo "$BATCH_RESULT" | awk '{print $7}')
    BECRC=$(echo "$BATCH_RESULT" | awk '{print $8}')

    assert_eq "WAL batch entry_type is 2" "2" "$BETYPE"
    assert_eq "WAL batch seqnum is 1" "1" "$BESEQ"
    assert_eq "WAL batch op_count is 2" "2" "$BECOUNT"
    assert_eq "WAL batch key1 is bk1" "bk1" "$BEK1"
    assert_eq "WAL batch key2 is bk2" "bk2" "$BEK2"
    assert_eq "WAL batch expire_at1 is 0" "0" "$BEEA1"
    assert_eq "WAL batch expire_at2 is 0" "0" "$BEEA2"
    assert_eq "WAL batch CRC-32 matches" "1" "$BECRC"
fi

########################################
# TEST 48: SSTable index section verification
########################################
echo ""
echo "=== Test 48: SSTable index section verification ==="
DIR="$DATA_DIR/t48"
mkdir -p "$DIR"

run_kv "$DIR" "PUT alpha val_a
PUT beta val_b
PUT gamma val_g
FLUSH" > /dev/null

SST_FILE=$(ls "$DIR"/*.sst 2>/dev/null | head -1)
if [ -z "$SST_FILE" ]; then
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
    echo "FAIL: No SSTable for index test"
else
    IDX_RESULT=$(python3 -c "
import struct
with open('$SST_FILE', 'rb') as f:
    fsize = f.seek(0, 2)
    f.seek(-76, 2)
    footer = f.read(76)
    idx_off, idx_sz = struct.unpack_from('<QI', footer, 0)
    f.seek(idx_off)
    idx_data = f.read(idx_sz)
pos = 0
fkl = struct.unpack_from('<I', idx_data, pos)[0]; pos += 4
fk = idx_data[pos:pos+fkl].decode(); pos += fkl
block_off = struct.unpack_from('<Q', idx_data, pos)[0]; pos += 8
block_sz = struct.unpack_from('<I', idx_data, pos)[0]; pos += 4
print(f'{fk} {block_off} {1 if block_sz > 0 else 0}')
")
    FIRST_KEY=$(echo "$IDX_RESULT" | awk '{print $1}')
    BLOCK_OFF=$(echo "$IDX_RESULT" | awk '{print $2}')
    BLOCK_VALID=$(echo "$IDX_RESULT" | awk '{print $3}')

    assert_eq "SSTable index first key is alpha" "alpha" "$FIRST_KEY"
    assert_eq "SSTable index block_offset is 0" "0" "$BLOCK_OFF"
    assert_eq "SSTable index block_size > 0" "1" "$BLOCK_VALID"
fi

########################################
# TEST 49: Range tombstone section in SSTable
########################################
echo ""
echo "=== Test 49: Range tombstone section in SSTable ==="
DIR="$DATA_DIR/t49"
mkdir -p "$DIR"

run_kv "$DIR" "PUT a 1
PUT b 2
PUT c 3
PUT d 4
DELETE_RANGE b c
FLUSH" > /dev/null

SST_FILE=$(ls "$DIR"/*.sst 2>/dev/null | head -1)
if [ -z "$SST_FILE" ]; then
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
    echo "FAIL: No SSTable for range tombstone section test"
else
    RT_RESULT=$(python3 -c "
import struct
with open('$SST_FILE', 'rb') as f:
    fsize = f.seek(0, 2)
    f.seek(-76, 2)
    footer = f.read(76)
    rt_off, rt_sz = struct.unpack_from('<QI', footer, 24)
    f.seek(rt_off)
    rt_data = f.read(rt_sz)
pos = 0
count = struct.unpack_from('<I', rt_data, pos)[0]; pos += 4
if count > 0:
    skl = struct.unpack_from('<I', rt_data, pos)[0]; pos += 4
    sk = rt_data[pos:pos+skl].decode(); pos += skl
    ekl = struct.unpack_from('<I', rt_data, pos)[0]; pos += 4
    ek = rt_data[pos:pos+ekl].decode(); pos += ekl
    seq = struct.unpack_from('<Q', rt_data, pos)[0]; pos += 8
    print(f'{count} {sk} {ek} {seq}')
else:
    print(f'{count}')
")
    RT_COUNT=$(echo "$RT_RESULT" | awk '{print $1}')
    RT_START=$(echo "$RT_RESULT" | awk '{print $2}')
    RT_END=$(echo "$RT_RESULT" | awk '{print $3}')
    RT_SEQ=$(echo "$RT_RESULT" | awk '{print $4}')

    assert_eq "SSTable range tombstone count is 1" "1" "$RT_COUNT"
    assert_eq "SSTable range tombstone start_key is b" "b" "$RT_START"
    assert_eq "SSTable range tombstone end_key is c" "c" "$RT_END"
    assert_eq "SSTable range tombstone seqnum is 5" "5" "$RT_SEQ"
fi

########################################
# TEST 50: SSTable data block entry format (with expire_at)
########################################
echo ""
echo "=== Test 50: SSTable data block entry format ==="
DIR="$DATA_DIR/t50"
mkdir -p "$DIR"

run_kv "$DIR" "PUT hello world
FLUSH" > /dev/null

SST_FILE=$(ls "$DIR"/*.sst 2>/dev/null | head -1)
if [ -z "$SST_FILE" ]; then
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
    echo "FAIL: No SSTable for data block test"
else
    # Entry format: key_len(4) + key + val_len(4) + value + op_type(1) + seqnum(8) + expire_at(8)
    ENTRY_RESULT=$(python3 -c "
import struct
with open('$SST_FILE', 'rb') as f:
    data = f.read()
pos = 0
kl = struct.unpack_from('<I', data, pos)[0]; pos += 4
k = data[pos:pos+kl].decode(); pos += kl
vl = struct.unpack_from('<I', data, pos)[0]; pos += 4
v = data[pos:pos+vl].decode(); pos += vl
op = data[pos]; pos += 1
seq = struct.unpack_from('<Q', data, pos)[0]; pos += 8
expire_at = struct.unpack_from('<Q', data, pos)[0]; pos += 8
print(f'{k} {v} {op} {seq} {expire_at}')
")
    EKEY=$(echo "$ENTRY_RESULT" | awk '{print $1}')
    EVAL=$(echo "$ENTRY_RESULT" | awk '{print $2}')
    EOP=$(echo "$ENTRY_RESULT" | awk '{print $3}')
    ESEQ=$(echo "$ENTRY_RESULT" | awk '{print $4}')
    EEA=$(echo "$ENTRY_RESULT" | awk '{print $5}')

    assert_eq "SSTable entry key is hello" "hello" "$EKEY"
    assert_eq "SSTable entry value is world" "world" "$EVAL"
    assert_eq "SSTable entry op_type is 1 (PUT)" "1" "$EOP"
    assert_eq "SSTable entry seqnum is 1" "1" "$ESEQ"
    assert_eq "SSTable entry expire_at is 0 (no TTL)" "0" "$EEA"
fi

########################################
########################################
#
# ROUND 2 TESTS: TTL (Time-to-Live) Support
#
########################################
########################################

echo ""
echo "=============================================="
echo "=== Round 2 Tests: TTL Support ==="
echo "=============================================="

########################################
# TEST 51: Basic PUT with --ttl and GET (before expiry)
########################################
echo ""
echo "=== Test 51: Basic PUT with --ttl and GET (before expiry) ==="
DIR="$DATA_DIR/t51"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT mykey myvalue --ttl 60
GET mykey")

LINE1=$(echo "$OUTPUT" | sed -n '1p')
LINE2=$(echo "$OUTPUT" | sed -n '2p')

assert_match "PUT with --ttl returns OK" "^OK [0-9]+" "$LINE1"
assert_eq "GET before TTL expiry returns value" "myvalue" "$LINE2"

########################################
# TEST 52: Key expiration after TTL
########################################
echo ""
echo "=== Test 52: Key expiration after TTL ==="
DIR="$DATA_DIR/t52"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT ttlkey ttlval --ttl 1
GET ttlkey")
LINE2=$(echo "$OUTPUT" | sed -n '2p')
assert_eq "GET before TTL expiry" "ttlval" "$LINE2"

sleep 2

OUTPUT2=$(run_kv "$DIR" "GET ttlkey")
assert_eq "GET after TTL expiry returns NOT_FOUND" "NOT_FOUND" "$OUTPUT2"

########################################
# TEST 53: TTL command - remaining time
########################################
echo ""
echo "=== Test 53: TTL command ==="
DIR="$DATA_DIR/t53"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT ttlkey somevalue --ttl 60
TTL ttlkey")

TTL_LINE=$(echo "$OUTPUT" | sed -n '2p')
TOTAL=$((TOTAL + 1))
# TTL should be between 50 and 60 (allowing for execution time)
if [ "$TTL_LINE" -ge 50 ] 2>/dev/null && [ "$TTL_LINE" -le 60 ] 2>/dev/null; then
    PASS=$((PASS + 1))
    echo "PASS: TTL returns reasonable remaining time ($TTL_LINE)"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: TTL expected 50-60, got '$TTL_LINE'"
fi

########################################
# TEST 54: TTL command - no TTL returns -1
########################################
echo ""
echo "=== Test 54: TTL command - no TTL returns -1 ==="
DIR="$DATA_DIR/t54"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT noexpire value
TTL noexpire")

TTL_LINE=$(echo "$OUTPUT" | sed -n '2p')
assert_eq "TTL returns -1 for key without TTL" "-1" "$TTL_LINE"

########################################
# TEST 55: TTL command - nonexistent key returns NOT_FOUND
########################################
echo ""
echo "=== Test 55: TTL command - nonexistent key ==="
DIR="$DATA_DIR/t55"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "TTL nonexistent")
assert_eq "TTL returns NOT_FOUND for nonexistent key" "NOT_FOUND" "$OUTPUT"

########################################
# TEST 56: PUT without --ttl clears previous TTL
########################################
echo ""
echo "=== Test 56: PUT without --ttl clears previous TTL ==="
DIR="$DATA_DIR/t56"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT mykey myvalue --ttl 2
PUT mykey newvalue
TTL mykey
GET mykey")

TTL_LINE=$(echo "$OUTPUT" | sed -n '3p')
GET_LINE=$(echo "$OUTPUT" | sed -n '4p')

assert_eq "TTL cleared by PUT without --ttl" "-1" "$TTL_LINE"
assert_eq "GET returns new value" "newvalue" "$GET_LINE"

# Wait for the original TTL to expire and verify key still exists
sleep 3
OUTPUT2=$(run_kv "$DIR" "GET mykey")
assert_eq "Key persists after original TTL because TTL was cleared" "newvalue" "$OUTPUT2"

########################################
# TEST 57: TX_PUT with --ttl
########################################
echo ""
echo "=== Test 57: TX_PUT with --ttl ==="
DIR="$DATA_DIR/t57"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "BEGIN
TX_PUT 1 txkey txval --ttl 60
TX_GET 1 txkey
COMMIT 1
GET txkey
TTL txkey")

TXGET_LINE=$(echo "$OUTPUT" | sed -n '3p')
GET_LINE=$(echo "$OUTPUT" | sed -n '5p')
TTL_LINE=$(echo "$OUTPUT" | sed -n '6p')

assert_eq "TX_GET sees buffered write with TTL" "txval" "$TXGET_LINE"
assert_eq "GET sees committed value" "txval" "$GET_LINE"
TOTAL=$((TOTAL + 1))
if [ "$TTL_LINE" -ge 50 ] 2>/dev/null && [ "$TTL_LINE" -le 60 ] 2>/dev/null; then
    PASS=$((PASS + 1))
    echo "PASS: TTL on tx-committed key is reasonable ($TTL_LINE)"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: TTL expected 50-60, got '$TTL_LINE'"
fi

########################################
# TEST 58: BATCH PUT with --ttl
########################################
echo ""
echo "=== Test 58: BATCH PUT with --ttl ==="
DIR="$DATA_DIR/t58"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "BATCH 2
PUT bk1 bv1 --ttl 1
PUT bk2 bv2 --ttl 60
GET bk1
GET bk2
TTL bk2")

BATCH_LINE=$(echo "$OUTPUT" | sed -n '1p')
GET1_LINE=$(echo "$OUTPUT" | sed -n '2p')
GET2_LINE=$(echo "$OUTPUT" | sed -n '3p')
TTL2_LINE=$(echo "$OUTPUT" | sed -n '4p')

assert_match "BATCH with TTL returns OK" "^OK [0-9]+" "$BATCH_LINE"
assert_eq "GET bk1 before expiry" "bv1" "$GET1_LINE"
assert_eq "GET bk2 before expiry" "bv2" "$GET2_LINE"
TOTAL=$((TOTAL + 1))
if [ "$TTL2_LINE" -ge 50 ] 2>/dev/null && [ "$TTL2_LINE" -le 60 ] 2>/dev/null; then
    PASS=$((PASS + 1))
    echo "PASS: TTL on batch key is reasonable ($TTL2_LINE)"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: TTL expected 50-60, got '$TTL2_LINE'"
fi

# Wait for bk1 to expire
sleep 2

OUTPUT2=$(run_kv "$DIR" "GET bk1
GET bk2")
GET1_AFTER=$(echo "$OUTPUT2" | sed -n '1p')
GET2_AFTER=$(echo "$OUTPUT2" | sed -n '2p')
assert_eq "GET bk1 after TTL expiry" "NOT_FOUND" "$GET1_AFTER"
assert_eq "GET bk2 still alive" "bv2" "$GET2_AFTER"

########################################
# TEST 59: SCAN excludes expired keys
########################################
echo ""
echo "=== Test 59: SCAN excludes expired keys ==="
DIR="$DATA_DIR/t59"
mkdir -p "$DIR"

run_kv "$DIR" "PUT aa val_aa --ttl 1
PUT bb val_bb
PUT cc val_cc --ttl 1
PUT dd val_dd" > /dev/null

sleep 2

OUTPUT=$(run_kv "$DIR" "SCAN aa de")
SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')
assert_not_contains "SCAN excludes expired aa" "aa	" "$SCAN_OUTPUT"
assert_contains "SCAN has bb (no TTL)" "bb	val_bb" "$SCAN_OUTPUT"
assert_not_contains "SCAN excludes expired cc" "cc	" "$SCAN_OUTPUT"
assert_contains "SCAN has dd (no TTL)" "dd	val_dd" "$SCAN_OUTPUT"

########################################
# TEST 60: SNAP_GET sees expired key if snapshot taken before expiry
########################################
echo ""
echo "=== Test 60: SNAP_GET sees expired key (snapshot before expiry) ==="
DIR="$DATA_DIR/t60"
mkdir -p "$DIR"

# Use a FIFO to feed commands with a sleep in between, keeping one process
FIFO60="$DATA_DIR/fifo60"
mkfifo "$FIFO60"
"$BINARY" --data-dir "$DIR" < "$FIFO60" > "$DATA_DIR/t60_out.txt" 2>/dev/null &
BG_PID=$!
exec 7>"$FIFO60"

echo "PUT snapttl snapval --ttl 2" >&7
echo "SNAPSHOT" >&7
sleep 3
echo "GET snapttl" >&7
echo "SNAP_GET 1 snapttl" >&7
exec 7>&-
wait $BG_PID 2>/dev/null
rm -f "$FIFO60"

OUTPUT=$(cat "$DATA_DIR/t60_out.txt")
# Output lines: OK 1, SNAP:1, NOT_FOUND, snapval
GET_LINE=$(echo "$OUTPUT" | sed -n '3p')
SNAP_LINE=$(echo "$OUTPUT" | sed -n '4p')

assert_eq "GET returns NOT_FOUND after TTL expiry" "NOT_FOUND" "$GET_LINE"
assert_eq "SNAP_GET still sees expired key via snapshot" "snapval" "$SNAP_LINE"

########################################
# TEST 61: Compaction preserves TTL visibility semantics
########################################
echo ""
echo "=== Test 61: Compaction preserves TTL visibility semantics ==="
DIR="$DATA_DIR/t61"
mkdir -p "$DIR"

run_kv "$DIR" "PUT gckey1 gcval1 --ttl 1
PUT gckey2 gcval2
FLUSH" > /dev/null

sleep 2

OUTPUT=$(run_kv "$DIR" "COMPACT
GET gckey1
GET gckey2")
GET1=$(echo "$OUTPUT" | sed -n '2p')
GET2=$(echo "$OUTPUT" | sed -n '3p')

assert_eq "Expired key NOT_FOUND after compact" "NOT_FOUND" "$GET1"
assert_eq "Non-expired key survives compact" "gcval2" "$GET2"

########################################
# TEST 62: STATS expired_keys and total_keys count
########################################
echo ""
echo "=== Test 62: STATS expired_keys and total_keys ==="
DIR="$DATA_DIR/t62"
mkdir -p "$DIR"

run_kv "$DIR" "PUT live1 val1
PUT live2 val2
PUT expiring1 val3 --ttl 1
PUT expiring2 val4 --ttl 1" > /dev/null

sleep 2

OUTPUT=$(run_kv "$DIR" "STATS")
TOTAL_KEYS=$(echo "$OUTPUT" | grep "^total_keys=" | cut -d= -f2)
EXPIRED_KEYS=$(echo "$OUTPUT" | grep "^expired_keys=" | cut -d= -f2)

assert_eq "STATS total_keys excludes expired (2 live)" "2" "$TOTAL_KEYS"
assert_eq "STATS expired_keys counts expired (2 expired)" "2" "$EXPIRED_KEYS"
assert_contains "STATS has expired_keys field" "expired_keys=" "$OUTPUT"

########################################
# TEST 63: TTL persistence across restart
########################################
echo ""
echo "=== Test 63: TTL persistence across restart ==="
DIR="$DATA_DIR/t63"
mkdir -p "$DIR"

run_kv "$DIR" "PUT persistttl pval --ttl 60
FLUSH" > /dev/null

OUTPUT=$(run_kv "$DIR" "GET persistttl
TTL persistttl")
GET_LINE=$(echo "$OUTPUT" | sed -n '1p')
TTL_LINE=$(echo "$OUTPUT" | sed -n '2p')

assert_eq "GET sees TTL key after restart" "pval" "$GET_LINE"
TOTAL=$((TOTAL + 1))
if [ "$TTL_LINE" -ge 40 ] 2>/dev/null && [ "$TTL_LINE" -le 60 ] 2>/dev/null; then
    PASS=$((PASS + 1))
    echo "PASS: TTL persisted across restart ($TTL_LINE seconds remaining)"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: TTL not persisted correctly, expected 40-60, got '$TTL_LINE'"
fi

########################################
# TEST 64: WAL binary format includes expire_at for TTL entry
########################################
echo ""
echo "=== Test 64: WAL binary format includes expire_at ==="
DIR="$DATA_DIR/t64"
mkdir -p "$DIR"

{ echo "PUT ttlwalkey ttlwalval --ttl 100"; sleep 5; } | "$BINARY" --data-dir "$DIR" 2>/dev/null &
WAL_PID=$!
sleep 1
kill -9 $WAL_PID 2>/dev/null
wait $WAL_PID 2>/dev/null

WAL_FILE=$(ls "$DIR"/wal* 2>/dev/null | head -1)
if [ -z "$WAL_FILE" ]; then
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
    echo "FAIL: No WAL file found for TTL WAL test"
else
    WAL_RESULT=$(python3 -c "
import struct, sys, binascii, time
with open('$WAL_FILE', 'rb') as f:
    data = f.read()
if len(data) < 30:
    print('TOO_SHORT 0')
    sys.exit(0)
pos = 0
entry_type = data[pos]; pos += 1
op = data[pos]; pos += 1
seqnum = struct.unpack_from('<Q', data, pos)[0]; pos += 8
expire_at = struct.unpack_from('<Q', data, pos)[0]; pos += 8
key_len = struct.unpack_from('<I', data, pos)[0]; pos += 4
key = data[pos:pos+key_len].decode('utf-8'); pos += key_len
val_len = struct.unpack_from('<I', data, pos)[0]; pos += 4
val = data[pos:pos+val_len].decode('utf-8'); pos += val_len
now = int(time.time())
# expire_at should be approximately now + 100
valid_ea = 1 if (expire_at > now + 50 and expire_at <= now + 150) else 0
print(f'{key} {val} {valid_ea} {expire_at}')
")
    WKEY=$(echo "$WAL_RESULT" | awk '{print $1}')
    WVAL=$(echo "$WAL_RESULT" | awk '{print $2}')
    VALID_EA=$(echo "$WAL_RESULT" | awk '{print $3}')

    assert_eq "WAL TTL key" "ttlwalkey" "$WKEY"
    assert_eq "WAL TTL value" "ttlwalval" "$WVAL"
    assert_eq "WAL expire_at is reasonable (now+100)" "1" "$VALID_EA"
fi

########################################
# TEST 65: SSTable data block includes expire_at for TTL entry
########################################
echo ""
echo "=== Test 65: SSTable data block includes expire_at ==="
DIR="$DATA_DIR/t65"
mkdir -p "$DIR"

run_kv "$DIR" "PUT sstttlkey sstttlval --ttl 100
FLUSH" > /dev/null

SST_FILE=$(ls "$DIR"/*.sst 2>/dev/null | head -1)
if [ -z "$SST_FILE" ]; then
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
    echo "FAIL: No SSTable for TTL data block test"
else
    ENTRY_RESULT=$(python3 -c "
import struct, time
with open('$SST_FILE', 'rb') as f:
    data = f.read()
pos = 0
kl = struct.unpack_from('<I', data, pos)[0]; pos += 4
k = data[pos:pos+kl].decode(); pos += kl
vl = struct.unpack_from('<I', data, pos)[0]; pos += 4
v = data[pos:pos+vl].decode(); pos += vl
op = data[pos]; pos += 1
seq = struct.unpack_from('<Q', data, pos)[0]; pos += 8
expire_at = struct.unpack_from('<Q', data, pos)[0]; pos += 8
now = int(time.time())
valid_ea = 1 if (expire_at > now + 50 and expire_at <= now + 150) else 0
print(f'{k} {v} {op} {seq} {valid_ea}')
")
    EKEY=$(echo "$ENTRY_RESULT" | awk '{print $1}')
    EVAL=$(echo "$ENTRY_RESULT" | awk '{print $2}')
    EOP=$(echo "$ENTRY_RESULT" | awk '{print $3}')
    ESEQ=$(echo "$ENTRY_RESULT" | awk '{print $4}')
    VALID_EA=$(echo "$ENTRY_RESULT" | awk '{print $5}')

    assert_eq "SSTable TTL entry key" "sstttlkey" "$EKEY"
    assert_eq "SSTable TTL entry value" "sstttlval" "$EVAL"
    assert_eq "SSTable TTL entry op_type is 1 (PUT)" "1" "$EOP"
    assert_eq "SSTable TTL entry seqnum is 1" "1" "$ESEQ"
    assert_eq "SSTable TTL expire_at is reasonable" "1" "$VALID_EA"
fi

########################################
# TEST 66: TTL command on expired key returns NOT_FOUND
########################################
echo ""
echo "=== Test 66: TTL command on expired key ==="
DIR="$DATA_DIR/t66"
mkdir -p "$DIR"

run_kv "$DIR" "PUT expkey expval --ttl 1" > /dev/null

sleep 2

OUTPUT=$(run_kv "$DIR" "TTL expkey")
assert_eq "TTL on expired key returns NOT_FOUND" "NOT_FOUND" "$OUTPUT"

########################################
# TEST 67: TX_PUT with --ttl expires after commit
########################################
echo ""
echo "=== Test 67: TX_PUT with --ttl expires after commit ==="
DIR="$DATA_DIR/t67"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "BEGIN
TX_PUT 1 txttl txval --ttl 1
COMMIT 1
GET txttl")

GET_LINE=$(echo "$OUTPUT" | sed -n '4p')
assert_eq "GET immediately after TX commit sees value" "txval" "$GET_LINE"

sleep 2

OUTPUT2=$(run_kv "$DIR" "GET txttl")
assert_eq "GET after TTL expiry returns NOT_FOUND" "NOT_FOUND" "$OUTPUT2"

########################################
# TEST 68: Multiple keys with different TTLs
########################################
echo ""
echo "=== Test 68: Multiple keys with different TTLs ==="
DIR="$DATA_DIR/t68"
mkdir -p "$DIR"

run_kv "$DIR" "PUT short shortval --ttl 1
PUT long longval --ttl 60
PUT noexpire noval" > /dev/null

sleep 2

OUTPUT=$(run_kv "$DIR" "GET short
GET long
GET noexpire")

GET_SHORT=$(echo "$OUTPUT" | sed -n '1p')
GET_LONG=$(echo "$OUTPUT" | sed -n '2p')
GET_NOEXP=$(echo "$OUTPUT" | sed -n '3p')

assert_eq "Short TTL key expired" "NOT_FOUND" "$GET_SHORT"
assert_eq "Long TTL key still alive" "longval" "$GET_LONG"
assert_eq "No-expiry key still alive" "noval" "$GET_NOEXP"

########################################
# TEST 69: SNAP_SCAN does not filter expired keys in snapshot view
########################################
echo ""
echo "=== Test 69: SNAP_SCAN sees expired keys from snapshot ==="
DIR="$DATA_DIR/t69"
mkdir -p "$DIR"

# Use a FIFO to keep one process alive across the sleep
FIFO69="$DATA_DIR/fifo69"
mkfifo "$FIFO69"
"$BINARY" --data-dir "$DIR" < "$FIFO69" > "$DATA_DIR/t69_out.txt" 2>/dev/null &
BG_PID=$!
exec 8>"$FIFO69"

echo "PUT aa aaval --ttl 2" >&8
echo "PUT bb bbval" >&8
echo "SNAPSHOT" >&8
sleep 3
echo "SCAN aa bc" >&8
echo "SNAP_SCAN 1 aa bc" >&8
exec 8>&-
wait $BG_PID 2>/dev/null
rm -f "$FIFO69"

OUTPUT=$(cat "$DATA_DIR/t69_out.txt")
# Lines: OK 1, OK 2, SNAP:1, then SCAN results (only bb since aa expired), then SNAP_SCAN results (aa + bb)
# SCAN should only show bb (aa expired) - that's line 4
# SNAP_SCAN should show both aa and bb - lines 5+
SCAN_LINE=$(echo "$OUTPUT" | sed -n '4p')
SNAP_SCAN_OUTPUT=$(echo "$OUTPUT" | tail -n +5)

assert_not_contains "SCAN excludes expired aa" "aa	" "$SCAN_LINE"
assert_contains "SNAP_SCAN sees expired aa in snapshot view" "aa	aaval" "$SNAP_SCAN_OUTPUT"


########################################
########################################
#
# ROUND 3 TESTS: L0 Compaction MVCC Fix + SSTable Checksums + VERIFY
#
########################################
########################################

echo ""
echo "=============================================="
echo "=== Round 3 Tests: L0 Compaction Fix + SSTable Checksums + VERIFY ==="
echo "=============================================="

########################################
# TEST 70: L0 compaction preserves snapshot-visible versions
########################################
echo ""
echo "=== Test 70: L0 compaction preserves snapshot-visible versions ==="
DIR="$DATA_DIR/t70"
mkdir -p "$DIR"

# Use a FIFO to keep one process alive
FIFO70="$DATA_DIR/fifo70"
mkfifo "$FIFO70"
"$BINARY" --data-dir "$DIR" < "$FIFO70" > "$DATA_DIR/t70_out.txt" 2>/dev/null &
BG_PID=$!
exec 9>"$FIFO70"

# Write key a=v1 and flush (SSTable 1)
echo "PUT a v1" >&9
echo "FLUSH" >&9
# Take snapshot
echo "SNAPSHOT" >&9
# Write key a=v2 and flush (SSTable 2)
echo "PUT a v2" >&9
echo "FLUSH" >&9
# Write key a=v3 and flush (SSTable 3)
echo "PUT a v3" >&9
echo "FLUSH" >&9
# Write padding and flush (SSTable 4) - triggers L0 compaction (threshold=4)
echo "PUT padding1 $(head -c 200 /dev/urandom | base64 | head -c 200)" >&9
echo "FLUSH" >&9
# Small sleep to let compaction finish
sleep 1
# Check snapshot still sees v1 and current sees v3
echo "SNAP_GET 1 a" >&9
echo "GET a" >&9

exec 9>&-
wait $BG_PID 2>/dev/null
rm -f "$FIFO70"

OUTPUT=$(cat "$DATA_DIR/t70_out.txt")
# Expected lines: OK 1, OK, SNAP:1, OK 2, OK, OK 3, OK, OK 4, OK, snapval, getval
# Let's count: PUT->OK 1, FLUSH->OK, SNAPSHOT->SNAP:1, PUT->OK 2, FLUSH->OK, PUT->OK 3, FLUSH->OK, PUT->OK 4, FLUSH->OK, SNAP_GET->v1, GET->v3
# That's 11 lines
SNAP_RESULT=$(echo "$OUTPUT" | tail -2 | head -1)
GET_RESULT=$(echo "$OUTPUT" | tail -1)

assert_eq "SNAP_GET sees v1 after L0 compaction" "v1" "$SNAP_RESULT"
assert_eq "GET sees latest v3 after L0 compaction" "v3" "$GET_RESULT"

########################################
# TEST 71: L0 compaction with expired keys and snapshots
########################################
echo ""
echo "=== Test 71: L0 compaction with expired keys and snapshots ==="
DIR="$DATA_DIR/t71"
mkdir -p "$DIR"

FIFO71="$DATA_DIR/fifo71"
mkfifo "$FIFO71"
"$BINARY" --data-dir "$DIR" < "$FIFO71" > "$DATA_DIR/t71_out.txt" 2>/dev/null &
BG_PID=$!
exec 9>"$FIFO71"

echo "PUT ttlkey origval --ttl 60" >&9
echo "FLUSH" >&9
echo "SNAPSHOT" >&9
echo "PUT ttlkey newval" >&9
echo "FLUSH" >&9
echo "PUT pad1 $(head -c 200 /dev/urandom | base64 | head -c 200)" >&9
echo "FLUSH" >&9
echo "PUT pad2 $(head -c 200 /dev/urandom | base64 | head -c 200)" >&9
echo "FLUSH" >&9
sleep 1
echo "SNAP_GET 1 ttlkey" >&9
echo "GET ttlkey" >&9

exec 9>&-
wait $BG_PID 2>/dev/null
rm -f "$FIFO71"

OUTPUT=$(cat "$DATA_DIR/t71_out.txt")
SNAP_RESULT=$(echo "$OUTPUT" | tail -2 | head -1)
GET_RESULT=$(echo "$OUTPUT" | tail -1)

assert_eq "SNAP_GET sees original TTL key after L0 compaction" "origval" "$SNAP_RESULT"
assert_eq "GET sees latest value after L0 compaction" "newval" "$GET_RESULT"

########################################
# TEST 72: L0 compaction without snapshots keeps only newest
########################################
echo ""
echo "=== Test 72: L0 compaction without snapshots keeps only newest ==="
DIR="$DATA_DIR/t72"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a v1
FLUSH
PUT a v2
FLUSH
PUT a v3
FLUSH
PUT padding $(head -c 200 /dev/urandom | base64 | head -c 200)
FLUSH
GET a
STATS")

GET_LINE=$(echo "$OUTPUT" | grep -v "^OK" | grep -v "^memtable" | grep -v "^l0" | grep -v "^total" | grep -v "^expired" | grep -v "^wal" | grep -v "^current" | grep -v "^open" | head -1)
# After 4 flushes, compaction should have run. GET should return v3.
# Let's use a simpler approach
OUTPUT2=$(run_kv "$DIR" "GET a")
assert_eq "GET returns latest value after L0 compaction (no snapshots)" "v3" "$OUTPUT2"

########################################
# TEST 73: SSTable data blocks have CRC-32 checksums (binary verification)
########################################
echo ""
echo "=== Test 73: SSTable data block checksums (binary verification) ==="
DIR="$DATA_DIR/t73"
mkdir -p "$DIR"

run_kv "$DIR" "PUT hello world
FLUSH" > /dev/null

SST_FILE=$(ls "$DIR"/*.sst 2>/dev/null | head -1)
if [ -z "$SST_FILE" ]; then
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
    echo "FAIL: No SSTable file for checksum test"
else
    CRC_RESULT=$(python3 -c "
import struct, binascii
with open('$SST_FILE', 'rb') as f:
    fsize = f.seek(0, 2)
    # Read footer (last 76 bytes)
    f.seek(-76, 2)
    footer = f.read(76)
    idx_off = struct.unpack_from('<Q', footer, 0)[0]
    idx_sz = struct.unpack_from('<I', footer, 8)[0]
    # First data block: from offset 0, size = first index entry's block_size
    f.seek(int(idx_off))
    idx_data = f.read(int(idx_sz))
    # Parse first index entry: key_len(4) + key + block_offset(8) + block_size(4)
    pos = 0
    fkl = struct.unpack_from('<I', idx_data, pos)[0]; pos += 4
    fk = idx_data[pos:pos+fkl]; pos += fkl
    block_off = struct.unpack_from('<Q', idx_data, pos)[0]; pos += 8
    block_sz = struct.unpack_from('<I', idx_data, pos)[0]; pos += 4
    # Read the data block
    f.seek(int(block_off))
    block_data = f.read(int(block_sz))
    # Read the CRC (4 bytes after block)
    crc_stored = struct.unpack('<I', f.read(4))[0]
    # Compute CRC-32
    crc_computed = binascii.crc32(block_data) & 0xFFFFFFFF
    if crc_stored == crc_computed:
        print('MATCH')
    else:
        print(f'MISMATCH stored={crc_stored} computed={crc_computed}')
")
    assert_eq "SSTable data block CRC-32 checksum matches" "MATCH" "$CRC_RESULT"
fi

########################################
# TEST 74: Corrupted data block detected on read
########################################
echo ""
echo "=== Test 74: Corrupted data block detected on read ==="
DIR="$DATA_DIR/t74"
mkdir -p "$DIR"

run_kv "$DIR" "PUT testkey testval
FLUSH" > /dev/null

SST_FILE=$(ls "$DIR"/*.sst 2>/dev/null | head -1)
if [ -z "$SST_FILE" ]; then
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
    echo "FAIL: No SSTable file for corruption test"
else
    # Corrupt byte 10 in the data block
    python3 -c "
with open('$SST_FILE', 'r+b') as f:
    f.seek(10)
    b = f.read(1)
    f.seek(10)
    f.write(bytes([(b[0] ^ 0xFF)]))
"
    OUTPUT=$(run_kv "$DIR" "GET testkey" 2>&1)
    # The output should contain an error about corruption
    TOTAL=$((TOTAL + 1))
    if echo "$OUTPUT" | grep -qi "corrupt\|ERROR"; then
        PASS=$((PASS + 1))
        echo "PASS: Corrupted SSTable detected on read"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: Corrupted SSTable not detected, got: $OUTPUT"
    fi
fi

########################################
# TEST 75: Index block_size excludes CRC checksum
########################################
echo ""
echo "=== Test 75: Index block_size excludes CRC checksum ==="
DIR="$DATA_DIR/t75"
mkdir -p "$DIR"

run_kv "$DIR" "PUT testkey testvalue
FLUSH" > /dev/null

SST_FILE=$(ls "$DIR"/*.sst 2>/dev/null | head -1)
if [ -z "$SST_FILE" ]; then
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
    echo "FAIL: No SSTable file for block_size test"
else
    BSIZE_RESULT=$(python3 -c "
import struct
with open('$SST_FILE', 'rb') as f:
    fsize = f.seek(0, 2)
    f.seek(-76, 2)
    footer = f.read(76)
    idx_off = struct.unpack_from('<Q', footer, 0)[0]
    idx_sz = struct.unpack_from('<I', footer, 8)[0]
    f.seek(int(idx_off))
    idx_data = f.read(int(idx_sz))
    pos = 0
    fkl = struct.unpack_from('<I', idx_data, pos)[0]; pos += 4
    pos += fkl  # skip key
    block_off = struct.unpack_from('<Q', idx_data, pos)[0]; pos += 8
    block_sz = struct.unpack_from('<I', idx_data, pos)[0]; pos += 4
    # The block data ends at block_off + block_sz
    # Then 4 bytes of CRC follow
    # Then either next block or index section
    # idx_off should == block_off + block_sz + 4 (for single-block SSTable)
    expected_idx_start = block_off + block_sz + 4
    if expected_idx_start == idx_off:
        print('CORRECT')
    else:
        print(f'WRONG expected_idx_at={expected_idx_start} actual_idx_off={idx_off}')
")
    assert_eq "Index block_size excludes CRC (offset math correct)" "CORRECT" "$BSIZE_RESULT"
fi

########################################
# TEST 76: VERIFY on clean data returns OK
########################################
echo ""
echo "=== Test 76: VERIFY on clean data returns OK ==="
DIR="$DATA_DIR/t76"
mkdir -p "$DIR"

run_kv "$DIR" "PUT key1 val1
PUT key2 val2
FLUSH" > /dev/null

OUTPUT=$(run_kv "$DIR" "VERIFY")
assert_eq "VERIFY on clean data returns OK" "OK" "$OUTPUT"

########################################
# TEST 77: VERIFY detects corrupted SSTable
########################################
echo ""
echo "=== Test 77: VERIFY detects corrupted SSTable ==="
DIR="$DATA_DIR/t77"
mkdir -p "$DIR"

run_kv "$DIR" "PUT key1 val1
FLUSH" > /dev/null

SST_FILE=$(ls "$DIR"/*.sst 2>/dev/null | head -1)
SST_NAME=$(basename "$SST_FILE")
if [ -z "$SST_FILE" ]; then
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
    echo "FAIL: No SSTable file for VERIFY corruption test"
else
    python3 -c "
with open('$SST_FILE', 'r+b') as f:
    f.seek(5)
    b = f.read(1)
    f.seek(5)
    f.write(bytes([(b[0] ^ 0xFF)]))
"
    OUTPUT=$(run_kv "$DIR" "VERIFY")
    assert_contains "VERIFY reports CORRUPT" "CORRUPT:" "$OUTPUT"
    assert_contains "VERIFY reports filename" "$SST_NAME" "$OUTPUT"
    assert_contains "VERIFY reports VERIFY_FAILED" "VERIFY_FAILED: 1 file(s) corrupted" "$OUTPUT"
fi

########################################
# TEST 78: VERIFY detects invalid footer magic
########################################
echo ""
echo "=== Test 78: VERIFY detects invalid footer magic ==="
DIR="$DATA_DIR/t78"
mkdir -p "$DIR"

run_kv "$DIR" "PUT key1 val1
FLUSH" > /dev/null

SST_FILE=$(ls "$DIR"/*.sst 2>/dev/null | head -1)
if [ -z "$SST_FILE" ]; then
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
    echo "FAIL: No SSTable file for magic test"
else
    python3 -c "
with open('$SST_FILE', 'r+b') as f:
    f.seek(-8, 2)
    f.write(b'\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x00')
"
    OUTPUT=$(run_kv "$DIR" "VERIFY")
    assert_contains "VERIFY detects bad magic" "CORRUPT:" "$OUTPUT"
    assert_contains "VERIFY reports failure" "VERIFY_FAILED:" "$OUTPUT"
fi

########################################
# TEST 79: VERIFY with multiple SSTables (one clean, one corrupt)
########################################
echo ""
echo "=== Test 79: VERIFY with multiple SSTables (one clean, one corrupt) ==="
DIR="$DATA_DIR/t79"
mkdir -p "$DIR"

run_kv "$DIR" "PUT aaa val1
FLUSH
PUT bbb val2
FLUSH" > /dev/null

SST_FILES=($(ls "$DIR"/*.sst 2>/dev/null | sort))
if [ "${#SST_FILES[@]}" -lt 2 ]; then
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
    echo "FAIL: Need at least 2 SSTable files for multi-SST verify test"
else
    # Corrupt only the first SSTable
    python3 -c "
with open('${SST_FILES[0]}', 'r+b') as f:
    f.seek(5)
    b = f.read(1)
    f.seek(5)
    f.write(bytes([(b[0] ^ 0xFF)]))
"
    OUTPUT=$(run_kv "$DIR" "VERIFY")
    assert_contains "VERIFY reports 1 corrupted file" "VERIFY_FAILED: 1 file(s) corrupted" "$OUTPUT"
fi

########################################
# TEST 80: Basic operations work with checksum format (regression)
########################################
echo ""
echo "=== Test 80: Basic operations with checksum format ==="
DIR="$DATA_DIR/t80"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT key1 val1
PUT key2 val2
FLUSH
GET key1
GET key2
SCAN key1 key3")

GET1=$(echo "$OUTPUT" | sed -n '4p')
GET2=$(echo "$OUTPUT" | sed -n '5p')
SCAN_OUT=$(echo "$OUTPUT" | tail -n +6)

assert_eq "GET key1 works with checksum SSTable" "val1" "$GET1"
assert_eq "GET key2 works with checksum SSTable" "val2" "$GET2"
assert_contains "SCAN works with checksum SSTable" "key1	val1" "$SCAN_OUT"
assert_contains "SCAN works with checksum SSTable (key2)" "key2	val2" "$SCAN_OUT"

########################################
# TEST 81: Compaction produces valid checksums
########################################
echo ""
echo "=== Test 81: Compaction produces valid checksums ==="
DIR="$DATA_DIR/t81"
mkdir -p "$DIR"

run_kv "$DIR" "PUT aa val1
PUT bb val2
PUT cc val3
FLUSH
COMPACT" > /dev/null

OUTPUT=$(run_kv "$DIR" "VERIFY
GET aa
GET bb
GET cc")

VERIFY_LINE=$(echo "$OUTPUT" | head -1)
GET_AA=$(echo "$OUTPUT" | sed -n '2p')
GET_BB=$(echo "$OUTPUT" | sed -n '3p')
GET_CC=$(echo "$OUTPUT" | sed -n '4p')

assert_eq "VERIFY OK after compaction" "OK" "$VERIFY_LINE"
assert_eq "GET aa after compaction" "val1" "$GET_AA"
assert_eq "GET bb after compaction" "val2" "$GET_BB"
assert_eq "GET cc after compaction" "val3" "$GET_CC"

########################################
#                                      #
#    ROUND 4 TESTS: MERGE OPERATOR     #
#    Tests 82-99                        #
#                                      #
########################################

########################################
# TEST 82: Basic MERGE - single operand
########################################
echo ""
echo "=== Test 82: Basic MERGE - single operand ==="
DIR="$DATA_DIR/t82"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "MERGE k a
GET k")

MERGE_LINE=$(echo "$OUTPUT" | sed -n '1p')
GET_LINE=$(echo "$OUTPUT" | sed -n '2p')

assert_match "MERGE returns OK with seqnum" "^OK [0-9]+" "$MERGE_LINE"
assert_eq "GET after single MERGE" "a" "$GET_LINE"

########################################
# TEST 83: Multiple MERGEs stack
########################################
echo ""
echo "=== Test 83: Multiple MERGEs stack ==="
DIR="$DATA_DIR/t83"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "MERGE k a
MERGE k b
MERGE k c
GET k")

GET_LINE=$(echo "$OUTPUT" | sed -n '4p')

assert_eq "GET after multiple MERGEs" "a,b,c" "$GET_LINE"

########################################
# TEST 84: PUT then MERGE
########################################
echo ""
echo "=== Test 84: PUT then MERGE ==="
DIR="$DATA_DIR/t84"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT k x
MERGE k y
MERGE k z
GET k")

GET_LINE=$(echo "$OUTPUT" | sed -n '4p')

assert_eq "GET after PUT then MERGEs" "x,y,z" "$GET_LINE"

########################################
# TEST 85: MERGE after DELETE starts fresh
########################################
echo ""
echo "=== Test 85: MERGE after DELETE starts fresh ==="
DIR="$DATA_DIR/t85"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT k x
MERGE k y
DELETE k
MERGE k z
GET k")

GET_LINE=$(echo "$OUTPUT" | sed -n '5p')

assert_eq "GET after DELETE then MERGE" "z" "$GET_LINE"

########################################
# TEST 86: MERGE output format
########################################
echo ""
echo "=== Test 86: MERGE output format ==="
DIR="$DATA_DIR/t86"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "MERGE k a
MERGE k b
MERGE k c")

LINE1=$(echo "$OUTPUT" | sed -n '1p')
LINE2=$(echo "$OUTPUT" | sed -n '2p')
LINE3=$(echo "$OUTPUT" | sed -n '3p')

assert_eq "First MERGE returns OK 1" "OK 1" "$LINE1"
assert_eq "Second MERGE returns OK 2" "OK 2" "$LINE2"
assert_eq "Third MERGE returns OK 3" "OK 3" "$LINE3"

########################################
# TEST 87: SCAN returns merged values
########################################
echo ""
echo "=== Test 87: SCAN returns merged values ==="
DIR="$DATA_DIR/t87"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a va
MERGE b op1
MERGE b op2
PUT c vc
SCAN a d")

SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')

assert_contains "SCAN has a" "a	va" "$SCAN_OUTPUT"
assert_contains "SCAN has b with merged value" "b	op1,op2" "$SCAN_OUTPUT"
assert_contains "SCAN has c" "c	vc" "$SCAN_OUTPUT"

########################################
# TEST 88: Snapshot sees merge state at snapshot time
########################################
echo ""
echo "=== Test 88: Snapshot sees merge state at snapshot time ==="
DIR="$DATA_DIR/t88"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT k x
MERGE k y
SNAPSHOT
MERGE k z
SNAP_GET 1 k
GET k")

SNAP_GET_LINE=$(echo "$OUTPUT" | sed -n '5p')
GET_LINE=$(echo "$OUTPUT" | sed -n '6p')

assert_eq "SNAP_GET sees merge state at snapshot time" "x,y" "$SNAP_GET_LINE"
assert_eq "GET sees full merge chain" "x,y,z" "$GET_LINE"

########################################
# TEST 89: TX_MERGE in transaction
########################################
echo ""
echo "=== Test 89: TX_MERGE in transaction ==="
DIR="$DATA_DIR/t89"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "BEGIN
TX_MERGE 1 k a
TX_MERGE 1 k b
TX_GET 1 k
COMMIT 1
GET k")

TXGET_LINE=$(echo "$OUTPUT" | sed -n '4p')
COMMIT_LINE=$(echo "$OUTPUT" | sed -n '5p')
GET_LINE=$(echo "$OUTPUT" | sed -n '6p')

assert_eq "TX_GET sees merged value in transaction" "a,b" "$TXGET_LINE"
assert_match "COMMIT returns OK with seqnum" "^OK [0-9]+" "$COMMIT_LINE"
assert_eq "GET sees committed merge value" "a,b" "$GET_LINE"

########################################
# TEST 90: TX_MERGE after TX_PUT
########################################
echo ""
echo "=== Test 90: TX_MERGE after TX_PUT ==="
DIR="$DATA_DIR/t90"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "BEGIN
TX_PUT 1 k base
TX_MERGE 1 k extra
TX_GET 1 k
COMMIT 1
GET k")

TXGET_LINE=$(echo "$OUTPUT" | sed -n '4p')
GET_LINE=$(echo "$OUTPUT" | sed -n '6p')

assert_eq "TX_GET sees PUT+MERGE in transaction" "base,extra" "$TXGET_LINE"
assert_eq "GET sees committed PUT+MERGE" "base,extra" "$GET_LINE"

########################################
# TEST 91: BATCH MERGE
########################################
echo ""
echo "=== Test 91: BATCH MERGE ==="
DIR="$DATA_DIR/t91"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "BATCH 3
PUT k1 v1
MERGE k2 a
MERGE k2 b
GET k1
GET k2")

BATCH_LINE=$(echo "$OUTPUT" | sed -n '1p')
GET_K1=$(echo "$OUTPUT" | sed -n '2p')
GET_K2=$(echo "$OUTPUT" | sed -n '3p')

assert_match "BATCH with MERGE outputs OK with seqnum" "^OK [0-9]+" "$BATCH_LINE"
assert_eq "GET k1 after batch" "v1" "$GET_K1"
assert_eq "GET k2 after batch with merges" "a,b" "$GET_K2"

########################################
# TEST 92: MERGE survives flush and restart
########################################
echo ""
echo "=== Test 92: MERGE survives flush and restart ==="
DIR="$DATA_DIR/t92"
mkdir -p "$DIR"

run_kv "$DIR" "MERGE k a
FLUSH" > /dev/null

OUTPUT=$(run_kv "$DIR" "MERGE k b
GET k")

GET_LINE=$(echo "$OUTPUT" | sed -n '2p')

assert_eq "GET after flush, restart, and second MERGE" "a,b" "$GET_LINE"

########################################
# TEST 93: MERGE across multiple SSTables
########################################
echo ""
echo "=== Test 93: MERGE across multiple SSTables ==="
DIR="$DATA_DIR/t93"
mkdir -p "$DIR"

run_kv "$DIR" "MERGE k a
FLUSH" > /dev/null

run_kv "$DIR" "MERGE k b
FLUSH" > /dev/null

OUTPUT=$(run_kv "$DIR" "GET k")

assert_eq "GET merges across multiple SSTables" "a,b" "$OUTPUT"

########################################
# TEST 94: STATS merge_operations count
########################################
echo ""
echo "=== Test 94: STATS merge_operations count ==="
DIR="$DATA_DIR/t94"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "MERGE x a
MERGE y b
MERGE z c
STATS")

MERGE_OPS=$(echo "$OUTPUT" | grep "merge_operations=" | cut -d= -f2)

assert_eq "STATS merge_operations is 3" "3" "$MERGE_OPS"

########################################
# TEST 95: Compaction collapses MERGEs without snapshots
########################################
echo ""
echo "=== Test 95: Compaction collapses MERGEs without snapshots ==="
DIR="$DATA_DIR/t95"
mkdir -p "$DIR"

run_kv "$DIR" "MERGE k a
MERGE k b
FLUSH
COMPACT" > /dev/null

OUTPUT=$(run_kv "$DIR" "GET k
STATS")

GET_LINE=$(echo "$OUTPUT" | sed -n '1p')
MERGE_OPS=$(echo "$OUTPUT" | grep "merge_operations=" | cut -d= -f2)

assert_eq "GET after compaction collapses merges" "a,b" "$GET_LINE"
assert_eq "STATS merge_operations is 0 after compaction" "0" "$MERGE_OPS"

########################################
# TEST 96: Compaction preserves MERGE intermediates with snapshot
########################################
echo ""
echo "=== Test 96: Compaction preserves MERGE intermediates with snapshot ==="
DIR="$DATA_DIR/t96"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "MERGE k a
SNAPSHOT
MERGE k b
FLUSH
COMPACT
GET k
SNAP_GET 1 k")

GET_LINE=$(echo "$OUTPUT" | sed -n '6p')
SNAP_GET_LINE=$(echo "$OUTPUT" | sed -n '7p')

assert_eq "GET sees full merged value after compaction" "a,b" "$GET_LINE"
assert_eq "SNAP_GET sees value at snapshot time" "a" "$SNAP_GET_LINE"

########################################
# TEST 97: DELETE after MERGE clears everything
########################################
echo ""
echo "=== Test 97: DELETE after MERGE clears everything ==="
DIR="$DATA_DIR/t97"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "MERGE k a
MERGE k b
DELETE k
GET k")

GET_LINE=$(echo "$OUTPUT" | sed -n '4p')

assert_eq "GET after MERGE then DELETE" "NOT_FOUND" "$GET_LINE"

########################################
# TEST 98: Regression - GET nonexistent key
########################################
echo ""
echo "=== Test 98: Regression - GET nonexistent key ==="
DIR="$DATA_DIR/t98"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "GET nonexistent")

assert_eq "GET nonexistent key returns NOT_FOUND" "NOT_FOUND" "$OUTPUT"

########################################
# TEST 99: WAL binary format includes merge entries (op_type=4)
########################################
echo ""
echo "=== Test 99: WAL binary format includes merge entries ==="
DIR="$DATA_DIR/t99"
mkdir -p "$DIR"

{ echo "MERGE mergekey mergeval"; sleep 5; } | "$BINARY" --data-dir "$DIR" 2>/dev/null &
WAL_PID=$!
sleep 1
kill -9 $WAL_PID 2>/dev/null
wait $WAL_PID 2>/dev/null

WAL_FILE=$(ls "$DIR"/wal* 2>/dev/null | head -1)
if [ -z "$WAL_FILE" ]; then
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
    echo "FAIL: No WAL file found for MERGE entry"
else
    WAL_RESULT=$(python3 -c "
import struct, sys, binascii
with open('$WAL_FILE', 'rb') as f:
    data = f.read()
if len(data) < 30:
    print('TOO_SHORT')
    sys.exit(0)
pos = 0
entry_type = data[pos]; pos += 1
op = data[pos]; pos += 1
seqnum = struct.unpack_from('<Q', data, pos)[0]; pos += 8
expire_at = struct.unpack_from('<Q', data, pos)[0]; pos += 8
key_len = struct.unpack_from('<I', data, pos)[0]; pos += 4
key = data[pos:pos+key_len].decode('utf-8'); pos += key_len
val_len = struct.unpack_from('<I', data, pos)[0]; pos += 4
val = data[pos:pos+val_len].decode('utf-8'); pos += val_len
crc_stored = struct.unpack_from('<I', data, pos)[0]; pos += 4
crc_computed = binascii.crc32(data[:pos-4]) & 0xffffffff
print(f'{entry_type} {op} {seqnum} {key} {val} {1 if crc_stored == crc_computed else 0}')
")
    OPT=$(echo "$WAL_RESULT" | awk '{print $2}')
    WKEY=$(echo "$WAL_RESULT" | awk '{print $4}')
    WVAL=$(echo "$WAL_RESULT" | awk '{print $5}')
    CRC_OK=$(echo "$WAL_RESULT" | awk '{print $6}')

    assert_eq "WAL op is 4 (MERGE)" "4" "$OPT"
    assert_eq "WAL key is mergekey" "mergekey" "$WKEY"
    assert_eq "WAL value is mergeval" "mergeval" "$WVAL"
    assert_eq "WAL CRC-32 matches for MERGE entry" "1" "$CRC_OK"
fi

########################################
#                                      #
#  ROUND 5 TESTS: PREFIX COMPRESSION   #
#  + SCAN EXCLUSIVE END                #
#  Tests 100-117                       #
#                                      #
########################################

echo ""
echo "=============================================="
echo "=== Round 5 Tests: Shared-Prefix Compression + SCAN Exclusive End ==="
echo "=============================================="

########################################
# TEST 100: Basic shared-prefix compression (binary verification)
########################################
echo ""
echo "=== Test 100: Basic shared-prefix compression (binary verification) ==="
DIR="$DATA_DIR/t100"
mkdir -p "$DIR"

run_kv "$DIR" "PUT prefix_a val1
PUT prefix_b val2
FLUSH" > /dev/null

SST_FILE=$(ls "$DIR"/*.sst 2>/dev/null | head -1)
if [ -z "$SST_FILE" ]; then
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
    echo "FAIL: No SSTable file found for prefix compression test"
else
    PREFIX_RESULT=$(python3 -c "
import struct
with open('$SST_FILE', 'rb') as f:
    fsize = f.seek(0, 2)
    # Read footer (last 76 bytes)
    f.seek(-76, 2)
    footer = f.read(76)
    idx_off = struct.unpack_from('<Q', footer, 0)[0]
    idx_sz = struct.unpack_from('<I', footer, 8)[0]
    # Parse first index entry to get block offset and size
    f.seek(int(idx_off))
    idx_data = f.read(int(idx_sz))
    ipos = 0
    fkl = struct.unpack_from('<I', idx_data, ipos)[0]; ipos += 4
    fk = idx_data[ipos:ipos+fkl]; ipos += fkl
    block_off = struct.unpack_from('<Q', idx_data, ipos)[0]; ipos += 8
    block_sz = struct.unpack_from('<I', idx_data, ipos)[0]; ipos += 4
    # Read the data block
    f.seek(int(block_off))
    block = f.read(int(block_sz))

# Parse first entry: no shared_prefix_len, full key
# Format: key_len(4) + key + val_len(4) + value + op_type(1) + seqnum(8) + expire_at(8)
pos = 0
kl1 = struct.unpack_from('<I', block, pos)[0]; pos += 4
k1 = block[pos:pos+kl1].decode(); pos += kl1
vl1 = struct.unpack_from('<I', block, pos)[0]; pos += 4
v1 = block[pos:pos+vl1].decode(); pos += vl1
op1 = block[pos]; pos += 1
seq1 = struct.unpack_from('<Q', block, pos)[0]; pos += 8
ea1 = struct.unpack_from('<Q', block, pos)[0]; pos += 8

# Parse second entry: shared_prefix_len(2) + key_len(4, suffix only) + key_suffix + rest
spl = struct.unpack_from('<H', block, pos)[0]; pos += 2
kl2 = struct.unpack_from('<I', block, pos)[0]; pos += 4
ks2 = block[pos:pos+kl2].decode(); pos += kl2
full_key2 = k1[:spl] + ks2
vl2 = struct.unpack_from('<I', block, pos)[0]; pos += 4
v2 = block[pos:pos+vl2].decode(); pos += vl2
op2 = block[pos]; pos += 1
seq2 = struct.unpack_from('<Q', block, pos)[0]; pos += 8
ea2 = struct.unpack_from('<Q', block, pos)[0]; pos += 8

print(f'{k1} {v1} {spl} {kl2} {ks2} {full_key2} {v2}')
")
    E1_KEY=$(echo "$PREFIX_RESULT" | awk '{print $1}')
    E1_VAL=$(echo "$PREFIX_RESULT" | awk '{print $2}')
    SHARED_PFX_LEN=$(echo "$PREFIX_RESULT" | awk '{print $3}')
    SUFFIX_KEY_LEN=$(echo "$PREFIX_RESULT" | awk '{print $4}')
    SUFFIX=$(echo "$PREFIX_RESULT" | awk '{print $5}')
    FULL_KEY2=$(echo "$PREFIX_RESULT" | awk '{print $6}')
    E2_VAL=$(echo "$PREFIX_RESULT" | awk '{print $7}')

    assert_eq "First entry full key is prefix_a" "prefix_a" "$E1_KEY"
    assert_eq "First entry value is val1" "val1" "$E1_VAL"
    assert_eq "Second entry shared_prefix_len is 7" "7" "$SHARED_PFX_LEN"
    assert_eq "Second entry suffix key_len is 1" "1" "$SUFFIX_KEY_LEN"
    assert_eq "Second entry suffix is b" "b" "$SUFFIX"
    assert_eq "Reconstructed full key2 is prefix_b" "prefix_b" "$FULL_KEY2"
    assert_eq "Second entry value is val2" "val2" "$E2_VAL"
fi

########################################
# TEST 101: Data read with prefix compression works
########################################
echo ""
echo "=== Test 101: Data read with prefix compression works ==="
DIR="$DATA_DIR/t101"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT prefix_a val1
PUT prefix_b val2
FLUSH
GET prefix_a
GET prefix_b")

GET_A=$(echo "$OUTPUT" | sed -n '4p')
GET_B=$(echo "$OUTPUT" | sed -n '5p')

assert_eq "GET prefix_a after flush with prefix compression" "val1" "$GET_A"
assert_eq "GET prefix_b after flush with prefix compression" "val2" "$GET_B"

########################################
# TEST 102: SCAN reads compressed blocks correctly
########################################
echo ""
echo "=== Test 102: SCAN reads compressed blocks correctly ==="
DIR="$DATA_DIR/t102"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT aa val1
PUT ab val2
PUT ac val3
FLUSH
SCAN aa ad")

SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')
assert_contains "SCAN compressed has aa" "aa	val1" "$SCAN_OUTPUT"
assert_contains "SCAN compressed has ab" "ab	val2" "$SCAN_OUTPUT"
assert_contains "SCAN compressed has ac" "ac	val3" "$SCAN_OUTPUT"

########################################
# TEST 103: Compaction with prefix compression
########################################
echo ""
echo "=== Test 103: Compaction with prefix compression ==="
DIR="$DATA_DIR/t103"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT x1 v1
PUT x2 v2
FLUSH
COMPACT
GET x1
GET x2
VERIFY")

GET_X1=$(echo "$OUTPUT" | grep -v "^OK" | grep -v "^COMPACT" | sed -n '1p')
GET_X2=$(echo "$OUTPUT" | grep -v "^OK" | grep -v "^COMPACT" | sed -n '2p')

# Simpler approach: just run GET in a new session after compact
OUTPUT2=$(run_kv "$DIR" "GET x1
GET x2
VERIFY")

LINE1=$(echo "$OUTPUT2" | sed -n '1p')
LINE2=$(echo "$OUTPUT2" | sed -n '2p')
LINE3=$(echo "$OUTPUT2" | sed -n '3p')

assert_eq "GET x1 after compaction with prefix compression" "v1" "$LINE1"
assert_eq "GET x2 after compaction with prefix compression" "v2" "$LINE2"
assert_eq "VERIFY after compaction" "OK" "$LINE3"

########################################
# TEST 104: Mixed key prefixes in same block
########################################
echo ""
echo "=== Test 104: Mixed key prefixes in same block ==="
DIR="$DATA_DIR/t104"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT abc val1
PUT xyz val2
FLUSH
GET abc
GET xyz")

GET_ABC=$(echo "$OUTPUT" | sed -n '4p')
GET_XYZ=$(echo "$OUTPUT" | sed -n '5p')

assert_eq "GET abc with mixed prefixes" "val1" "$GET_ABC"
assert_eq "GET xyz with mixed prefixes" "val2" "$GET_XYZ"

########################################
# TEST 105: CRC covers compressed bytes
########################################
echo ""
echo "=== Test 105: CRC covers compressed bytes ==="
DIR="$DATA_DIR/t105"
mkdir -p "$DIR"

run_kv "$DIR" "PUT prefix_a val1
PUT prefix_b val2
FLUSH" > /dev/null

SST_FILE=$(ls "$DIR"/*.sst 2>/dev/null | head -1)
if [ -z "$SST_FILE" ]; then
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
    echo "FAIL: No SSTable file for CRC compressed test"
else
    CRC_RESULT=$(python3 -c "
import struct, binascii
with open('$SST_FILE', 'rb') as f:
    fsize = f.seek(0, 2)
    # Read footer (last 76 bytes)
    f.seek(-76, 2)
    footer = f.read(76)
    idx_off = struct.unpack_from('<Q', footer, 0)[0]
    idx_sz = struct.unpack_from('<I', footer, 8)[0]
    # Parse first index entry to get block offset and size
    f.seek(int(idx_off))
    idx_data = f.read(int(idx_sz))
    ipos = 0
    fkl = struct.unpack_from('<I', idx_data, ipos)[0]; ipos += 4
    fk = idx_data[ipos:ipos+fkl]; ipos += fkl
    block_off = struct.unpack_from('<Q', idx_data, ipos)[0]; ipos += 8
    block_sz = struct.unpack_from('<I', idx_data, ipos)[0]; ipos += 4
    # Read the data block
    f.seek(int(block_off))
    block_data = f.read(int(block_sz))
    # Read the stored CRC (4 bytes after block)
    crc_stored = struct.unpack('<I', f.read(4))[0]
    # Compute CRC-32 over the compressed block bytes
    crc_computed = binascii.crc32(block_data) & 0xFFFFFFFF
    if crc_stored == crc_computed:
        print('MATCH')
    else:
        print(f'MISMATCH stored={crc_stored} computed={crc_computed}')
")
    assert_eq "CRC-32 matches compressed block bytes" "MATCH" "$CRC_RESULT"
fi

########################################
# TEST 106: SCAN exclusive end - basic
########################################
echo ""
echo "=== Test 106: SCAN exclusive end - basic ==="
DIR="$DATA_DIR/t106"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a v1
PUT b v2
PUT c v3
SCAN a c")

SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')
assert_contains "SCAN exclusive end has a" "a	v1" "$SCAN_OUTPUT"
assert_contains "SCAN exclusive end has b" "b	v2" "$SCAN_OUTPUT"
assert_not_contains "SCAN exclusive end excludes c" "c	v3" "$SCAN_OUTPUT"

########################################
# TEST 107: SCAN exclusive end - exact match excluded
########################################
echo ""
echo "=== Test 107: SCAN exclusive end - exact match excluded ==="
DIR="$DATA_DIR/t107"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT x v1
PUT y v2
PUT z v3
SCAN x z")

SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')
assert_contains "SCAN exclusive has x" "x	v1" "$SCAN_OUTPUT"
assert_contains "SCAN exclusive has y" "y	v2" "$SCAN_OUTPUT"
assert_not_contains "SCAN exclusive excludes z" "z	v3" "$SCAN_OUTPUT"

########################################
# TEST 108: SCAN exclusive end - single key range
########################################
echo ""
echo "=== Test 108: SCAN exclusive end - single key range ==="
DIR="$DATA_DIR/t108"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT m val
SCAN m n")

SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')
assert_contains "SCAN single key range has m" "m	val" "$SCAN_OUTPUT"

########################################
# TEST 109: SCAN exclusive end - empty range
########################################
echo ""
echo "=== Test 109: SCAN exclusive end - empty range ==="
DIR="$DATA_DIR/t109"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a v1
SCAN b b")

SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')
if [ -z "$SCAN_OUTPUT" ]; then
    TOTAL=$((TOTAL + 1)); PASS=$((PASS + 1))
    echo "PASS: SCAN b b returns nothing (empty range)"
else
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1))
    echo "FAIL: SCAN b b should return nothing but got: $SCAN_OUTPUT"
fi

########################################
# TEST 110: SNAP_SCAN exclusive end
########################################
echo ""
echo "=== Test 110: SNAP_SCAN exclusive end ==="
DIR="$DATA_DIR/t110"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a v1
PUT b v2
PUT c v3
SNAPSHOT
SNAP_SCAN 1 a c")

SNAP_SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')
assert_contains "SNAP_SCAN exclusive has a" "a	v1" "$SNAP_SCAN_OUTPUT"
assert_contains "SNAP_SCAN exclusive has b" "b	v2" "$SNAP_SCAN_OUTPUT"
assert_not_contains "SNAP_SCAN exclusive excludes c" "c	v3" "$SNAP_SCAN_OUTPUT"

########################################
# TEST 111: TX_SCAN exclusive end
########################################
echo ""
echo "=== Test 111: TX_SCAN exclusive end ==="
DIR="$DATA_DIR/t111"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a v1
PUT b v2
PUT c v3
BEGIN
TX_SCAN 1 a c")

TX_SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')
assert_contains "TX_SCAN exclusive has a" "a	v1" "$TX_SCAN_OUTPUT"
assert_contains "TX_SCAN exclusive has b" "b	v2" "$TX_SCAN_OUTPUT"
assert_not_contains "TX_SCAN exclusive excludes c" "c	v3" "$TX_SCAN_OUTPUT"

########################################
# TEST 112: DELETE_RANGE still inclusive
########################################
echo ""
echo "=== Test 112: DELETE_RANGE still inclusive ==="
DIR="$DATA_DIR/t112"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a v1
PUT b v2
PUT c v3
DELETE_RANGE a c
GET a
GET b
GET c")

GET_A=$(echo "$OUTPUT" | sed -n '5p')
GET_B=$(echo "$OUTPUT" | sed -n '6p')
GET_C=$(echo "$OUTPUT" | sed -n '7p')

assert_eq "DELETE_RANGE inclusive: a is NOT_FOUND" "NOT_FOUND" "$GET_A"
assert_eq "DELETE_RANGE inclusive: b is NOT_FOUND" "NOT_FOUND" "$GET_B"
assert_eq "DELETE_RANGE inclusive: c is NOT_FOUND" "NOT_FOUND" "$GET_C"

########################################
# TEST 113: SCAN with --reverse and exclusive end
########################################
echo ""
echo "=== Test 113: SCAN with --reverse and exclusive end ==="
DIR="$DATA_DIR/t113"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a v1
PUT b v2
PUT c v3
PUT d v4
SCAN a d --reverse")

SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')
assert_not_contains "SCAN reverse exclusive excludes d" "d	v4" "$SCAN_OUTPUT"
assert_contains "SCAN reverse exclusive has c" "c	v3" "$SCAN_OUTPUT"
assert_contains "SCAN reverse exclusive has b" "b	v2" "$SCAN_OUTPUT"
assert_contains "SCAN reverse exclusive has a" "a	v1" "$SCAN_OUTPUT"
FIRST_KEY=$(echo "$SCAN_OUTPUT" | head -1 | cut -f1)
assert_eq "SCAN reverse exclusive first key is c" "c" "$FIRST_KEY"

########################################
# TEST 114: SCAN exclusive end with prefix flag
########################################
echo ""
echo "=== Test 114: SCAN exclusive end with prefix flag ==="
DIR="$DATA_DIR/t114"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT user:1 v1
PUT user:2 v2
PUT user:3 v3
SCAN user:0 user:~ --prefix user:")

SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')
assert_contains "SCAN prefix has user:1" "user:1	v1" "$SCAN_OUTPUT"
assert_contains "SCAN prefix has user:2" "user:2	v2" "$SCAN_OUTPUT"
assert_contains "SCAN prefix has user:3" "user:3	v3" "$SCAN_OUTPUT"

########################################
# TEST 115: MERGE values visible through SCAN with exclusive end
########################################
echo ""
echo "=== Test 115: MERGE values visible through SCAN with exclusive end ==="
DIR="$DATA_DIR/t115"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a va
MERGE b op1
MERGE b op2
SCAN a c")

SCAN_OUTPUT=$(echo "$OUTPUT" | grep -P '^\S+\t')
assert_contains "SCAN with merge has a" "a	va" "$SCAN_OUTPUT"
assert_contains "SCAN with merge has b" "b	op1,op2" "$SCAN_OUTPUT"
assert_not_contains "SCAN with merge excludes c" "c	" "$SCAN_OUTPUT"

########################################
# TEST 116: Prefix compression with merge entries
########################################
echo ""
echo "=== Test 116: Prefix compression with merge entries ==="
DIR="$DATA_DIR/t116"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "MERGE key_a op1
MERGE key_b op2
FLUSH
GET key_a
GET key_b")

GET_A=$(echo "$OUTPUT" | sed -n '4p')
GET_B=$(echo "$OUTPUT" | sed -n '5p')

assert_eq "GET key_a after flush with prefix compression (merge)" "op1" "$GET_A"
assert_eq "GET key_b after flush with prefix compression (merge)" "op2" "$GET_B"

########################################
# TEST 117: Prefix compression survives restart
########################################
echo ""
echo "=== Test 117: Prefix compression survives restart ==="
DIR="$DATA_DIR/t117"
mkdir -p "$DIR"

run_kv "$DIR" "PUT shared_1 v1
PUT shared_2 v2
FLUSH" > /dev/null

OUTPUT=$(run_kv "$DIR" "GET shared_1
GET shared_2")

EXPECTED="v1
v2"
assert_eq "Prefix compression survives restart" "$EXPECTED" "$OUTPUT"

echo ""
echo "=== Round 6 Tests: Server-Side Cursors ==="

########################################
# TEST 118: CURSOR_OPEN returns cursor ID
########################################
echo ""
echo "=== Test 118: CURSOR_OPEN returns cursor ID ==="
DIR="$DATA_DIR/t118"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "CURSOR_OPEN")
assert_eq "CURSOR_OPEN returns cursor ID" "CURSOR:1" "$OUTPUT"

########################################
# TEST 119: CURSOR_NEXT traverses all keys
########################################
echo ""
echo "=== Test 119: CURSOR_NEXT traverses all keys ==="
DIR="$DATA_DIR/t119"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a v1
PUT b v2
PUT c v3
CURSOR_OPEN
CURSOR_NEXT 1
CURSOR_NEXT 1
CURSOR_NEXT 1
CURSOR_NEXT 1")

LINE1=$(echo "$OUTPUT" | sed -n '4p')
LINE2=$(echo "$OUTPUT" | sed -n '5p')
LINE3=$(echo "$OUTPUT" | sed -n '6p')
LINE4=$(echo "$OUTPUT" | sed -n '7p')
LINE5=$(echo "$OUTPUT" | sed -n '8p')

assert_eq "CURSOR_OPEN returns ID" "CURSOR:1" "$LINE1"
assert_eq "CURSOR_NEXT first key" "a	v1" "$LINE2"
assert_eq "CURSOR_NEXT second key" "b	v2" "$LINE3"
assert_eq "CURSOR_NEXT third key" "c	v3" "$LINE4"
assert_eq "CURSOR_NEXT past end" "END" "$LINE5"

########################################
# TEST 120: CURSOR_PREV from beginning returns END
########################################
echo ""
echo "=== Test 120: CURSOR_PREV from beginning returns END ==="
DIR="$DATA_DIR/t120"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a v1
CURSOR_OPEN
CURSOR_PREV 1")

PREV_LINE=$(echo "$OUTPUT" | sed -n '3p')
assert_eq "CURSOR_PREV from beginning returns END" "END" "$PREV_LINE"

########################################
# TEST 121: CURSOR_NEXT then CURSOR_PREV
########################################
echo ""
echo "=== Test 121: CURSOR_NEXT then CURSOR_PREV ==="
DIR="$DATA_DIR/t121"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a v1
PUT b v2
PUT c v3
CURSOR_OPEN
CURSOR_NEXT 1
CURSOR_NEXT 1
CURSOR_PREV 1")

PREV_LINE=$(echo "$OUTPUT" | sed -n '7p')
assert_eq "CURSOR_PREV after two NEXTs returns first key" "a	v1" "$PREV_LINE"

########################################
# TEST 122: CURSOR_SEEK positions at key
########################################
echo ""
echo "=== Test 122: CURSOR_SEEK positions at key ==="
DIR="$DATA_DIR/t122"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a v1
PUT b v2
PUT c v3
CURSOR_OPEN
CURSOR_SEEK 1 b")

SEEK_LINE=$(echo "$OUTPUT" | sed -n '5p')
assert_eq "CURSOR_SEEK positions at exact key" "b	v2" "$SEEK_LINE"

########################################
# TEST 123: CURSOR_SEEK to nonexistent key finds next
########################################
echo ""
echo "=== Test 123: CURSOR_SEEK to nonexistent key finds next ==="
DIR="$DATA_DIR/t123"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a v1
PUT c v3
CURSOR_OPEN
CURSOR_SEEK 1 b")

SEEK_LINE=$(echo "$OUTPUT" | sed -n '4p')
assert_eq "CURSOR_SEEK to nonexistent key finds next" "c	v3" "$SEEK_LINE"

########################################
# TEST 124: CURSOR_NEXT after CURSOR_SEEK
########################################
echo ""
echo "=== Test 124: CURSOR_NEXT after CURSOR_SEEK ==="
DIR="$DATA_DIR/t124"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a v1
PUT b v2
PUT c v3
CURSOR_OPEN
CURSOR_SEEK 1 b
CURSOR_NEXT 1")

SEEK_LINE=$(echo "$OUTPUT" | sed -n '5p')
NEXT_LINE=$(echo "$OUTPUT" | sed -n '6p')
assert_eq "CURSOR_SEEK finds b" "b	v2" "$SEEK_LINE"
assert_eq "CURSOR_NEXT after SEEK returns c" "c	v3" "$NEXT_LINE"

########################################
# TEST 125: CURSOR_CLOSE and invalid cursor
########################################
echo ""
echo "=== Test 125: CURSOR_CLOSE and invalid cursor ==="
DIR="$DATA_DIR/t125"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "CURSOR_OPEN
CURSOR_CLOSE 1
CURSOR_NEXT 1
CURSOR_NEXT 99")

LINE1=$(echo "$OUTPUT" | sed -n '1p')
LINE2=$(echo "$OUTPUT" | sed -n '2p')
LINE3=$(echo "$OUTPUT" | sed -n '3p')
LINE4=$(echo "$OUTPUT" | sed -n '4p')

assert_eq "CURSOR_OPEN returns ID" "CURSOR:1" "$LINE1"
assert_eq "CURSOR_CLOSE returns OK" "OK" "$(echo "$LINE2" | sed 's/^OK [0-9]*/OK/')"
assert_eq "CURSOR_NEXT on closed cursor" "ERROR: invalid cursor" "$LINE3"
assert_eq "CURSOR_NEXT on nonexistent cursor" "ERROR: invalid cursor" "$LINE4"

########################################
# TEST 126: CURSOR_OPEN --prefix
########################################
echo ""
echo "=== Test 126: CURSOR_OPEN --prefix ==="
DIR="$DATA_DIR/t126"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT user:1 v1
PUT user:2 v2
PUT admin:1 v3
CURSOR_OPEN --prefix user:
CURSOR_NEXT 1
CURSOR_NEXT 1
CURSOR_NEXT 1")

OPEN_LINE=$(echo "$OUTPUT" | sed -n '4p')
N1=$(echo "$OUTPUT" | sed -n '5p')
N2=$(echo "$OUTPUT" | sed -n '6p')
N3=$(echo "$OUTPUT" | sed -n '7p')

assert_eq "CURSOR_OPEN --prefix returns ID" "CURSOR:1" "$OPEN_LINE"
assert_eq "Prefix cursor first key" "user:1	v1" "$N1"
assert_eq "Prefix cursor second key" "user:2	v2" "$N2"
assert_eq "Prefix cursor END" "END" "$N3"

########################################
# TEST 127: CURSOR_OPEN --reverse
########################################
echo ""
echo "=== Test 127: CURSOR_OPEN --reverse ==="
DIR="$DATA_DIR/t127"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a v1
PUT b v2
PUT c v3
CURSOR_OPEN --reverse
CURSOR_NEXT 1
CURSOR_NEXT 1
CURSOR_NEXT 1
CURSOR_NEXT 1")

OPEN_LINE=$(echo "$OUTPUT" | sed -n '4p')
N1=$(echo "$OUTPUT" | sed -n '5p')
N2=$(echo "$OUTPUT" | sed -n '6p')
N3=$(echo "$OUTPUT" | sed -n '7p')
N4=$(echo "$OUTPUT" | sed -n '8p')

assert_eq "CURSOR_OPEN --reverse returns ID" "CURSOR:1" "$OPEN_LINE"
assert_eq "Reverse cursor first (c)" "c	v3" "$N1"
assert_eq "Reverse cursor second (b)" "b	v2" "$N2"
assert_eq "Reverse cursor third (a)" "a	v1" "$N3"
assert_eq "Reverse cursor END" "END" "$N4"

########################################
# TEST 128: Cursor sees snapshot (not later writes)
########################################
echo ""
echo "=== Test 128: Cursor sees snapshot (not later writes) ==="
DIR="$DATA_DIR/t128"
mkdir -p "$DIR"

FIFO128="$DATA_DIR/fifo128"
mkfifo "$FIFO128"
"$BINARY" --data-dir "$DIR" < "$FIFO128" > "$DATA_DIR/t128_out.txt" 2>/dev/null &
BG_PID=$!
exec 7>"$FIFO128"

echo "PUT a v1" >&7
echo "CURSOR_OPEN" >&7
echo "PUT b v2" >&7
echo "CURSOR_NEXT 1" >&7
echo "CURSOR_NEXT 1" >&7
exec 7>&-
wait $BG_PID 2>/dev/null
rm -f "$FIFO128"

OUTPUT=$(cat "$DATA_DIR/t128_out.txt")
# Lines: OK, CURSOR:1, OK, a\tv1, END
N1=$(echo "$OUTPUT" | sed -n '4p')
N2=$(echo "$OUTPUT" | sed -n '5p')

assert_eq "Cursor snapshot sees a" "a	v1" "$N1"
assert_eq "Cursor snapshot does not see b" "END" "$N2"

########################################
# TEST 129: Cursor hides deleted keys
########################################
echo ""
echo "=== Test 129: Cursor hides deleted keys ==="
DIR="$DATA_DIR/t129"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a v1
PUT b v2
DELETE a
CURSOR_OPEN
CURSOR_NEXT 1
CURSOR_NEXT 1")

N1=$(echo "$OUTPUT" | sed -n '5p')
N2=$(echo "$OUTPUT" | sed -n '6p')

assert_eq "Cursor skips deleted key, sees b" "b	v2" "$N1"
assert_eq "Cursor END after deleted keys" "END" "$N2"

########################################
# TEST 130: Cursor shows merged values
########################################
echo ""
echo "=== Test 130: Cursor shows merged values ==="
DIR="$DATA_DIR/t130"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT k x
MERGE k y
CURSOR_OPEN
CURSOR_NEXT 1")

N1=$(echo "$OUTPUT" | sed -n '4p')
assert_eq "Cursor shows merged value" "k	x,y" "$N1"

########################################
# TEST 131: Multiple cursors with separate IDs
########################################
echo ""
echo "=== Test 131: Multiple cursors with separate IDs ==="
DIR="$DATA_DIR/t131"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a v1
PUT b v2
CURSOR_OPEN
CURSOR_OPEN
CURSOR_NEXT 1
CURSOR_NEXT 2")

C1=$(echo "$OUTPUT" | sed -n '3p')
C2=$(echo "$OUTPUT" | sed -n '4p')
N1=$(echo "$OUTPUT" | sed -n '5p')
N2=$(echo "$OUTPUT" | sed -n '6p')

assert_eq "First cursor ID" "CURSOR:1" "$C1"
assert_eq "Second cursor ID" "CURSOR:2" "$C2"
assert_eq "Cursor 1 NEXT" "a	v1" "$N1"
assert_eq "Cursor 2 NEXT" "a	v1" "$N2"

########################################
# TEST 132: STATS open_cursors
########################################
echo ""
echo "=== Test 132: STATS open_cursors ==="
DIR="$DATA_DIR/t132"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "CURSOR_OPEN
CURSOR_OPEN
STATS
CURSOR_CLOSE 1
STATS")

STATS1=$(echo "$OUTPUT" | grep -m1 "open_cursors=" | cut -d= -f2)
STATS2=$(echo "$OUTPUT" | grep "open_cursors=" | tail -1 | cut -d= -f2)

assert_eq "STATS open_cursors after 2 opens" "2" "$STATS1"
assert_eq "STATS open_cursors after close 1" "1" "$STATS2"

########################################
# TEST 133: CURSOR_SEEK beyond all keys
########################################
echo ""
echo "=== Test 133: CURSOR_SEEK beyond all keys ==="
DIR="$DATA_DIR/t133"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a v1
PUT b v2
CURSOR_OPEN
CURSOR_SEEK 1 z")

SEEK_LINE=$(echo "$OUTPUT" | sed -n '4p')
assert_eq "CURSOR_SEEK beyond all keys returns END" "END" "$SEEK_LINE"

########################################
# TEST 134: CURSOR_SEEK --reverse finds largest <= seek key
########################################
echo ""
echo "=== Test 134: CURSOR_SEEK --reverse finds largest <= seek key ==="
DIR="$DATA_DIR/t134"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a v1
PUT c v3
PUT e v5
CURSOR_OPEN --reverse
CURSOR_SEEK 1 d")

SEEK_LINE=$(echo "$OUTPUT" | sed -n '5p')
assert_eq "CURSOR_SEEK reverse finds largest <= d" "c	v3" "$SEEK_LINE"

########################################
# TEST 135: Cursor ignores expired TTL keys
########################################
echo ""
echo "=== Test 135: Cursor ignores expired TTL keys ==="
DIR="$DATA_DIR/t135"
mkdir -p "$DIR"

run_kv "$DIR" "PUT a v1 --ttl 1
PUT b v2" > /dev/null

sleep 2

OUTPUT=$(run_kv "$DIR" "CURSOR_OPEN
CURSOR_NEXT 1
CURSOR_NEXT 1")

N1=$(echo "$OUTPUT" | sed -n '2p')
N2=$(echo "$OUTPUT" | sed -n '3p')

assert_eq "Cursor skips expired TTL key" "b	v2" "$N1"
assert_eq "Cursor END after expired keys" "END" "$N2"

########################################
# Round 7 Tests: WAL Rotation + Cursor Fix
########################################

########################################
# TEST 136: WAL segment file naming
########################################
echo ""
echo "=== Test 136: WAL segment file naming ==="
DIR="$DATA_DIR/t136"
mkdir -p "$DIR"

run_kv "$DIR" "PUT key1 val1
PUT key2 val2
PUT key3 val3" > /dev/null

WAL_SEG1="$DIR/wal_000001.log"
WAL_OLD="$DIR/wal.log"

TOTAL=$((TOTAL + 1))
if [ -f "$WAL_SEG1" ]; then
    PASS=$((PASS + 1))
    echo "PASS: wal_000001.log exists"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: wal_000001.log does not exist"
    echo "  Files in dir: $(ls "$DIR")"
fi

TOTAL=$((TOTAL + 1))
if [ ! -f "$WAL_OLD" ]; then
    PASS=$((PASS + 1))
    echo "PASS: wal.log does NOT exist (replaced by segments)"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: wal.log should not exist with segment rotation"
fi

########################################
# TEST 137: WAL rotation on size
########################################
echo ""
echo "=== Test 137: WAL rotation on size ==="
DIR="$DATA_DIR/t137"
mkdir -p "$DIR"

# Write ~70 keys with ~1KB values each to exceed 64KB segment threshold
BIG_INPUT=""
for i in $(seq 1 70); do
    BIG_INPUT="${BIG_INPUT}PUT bigkey_$(printf '%04d' $i) $(printf '%01000d' 0)
"
done
run_kv "$DIR" "$BIG_INPUT" > /dev/null

WAL_SEG2="$DIR/wal_000002.log"
TOTAL=$((TOTAL + 1))
if [ -f "$WAL_SEG2" ]; then
    PASS=$((PASS + 1))
    echo "PASS: wal_000002.log exists (rotation happened)"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: wal_000002.log does not exist (rotation did not happen)"
    echo "  Files: $(ls "$DIR"/wal* 2>/dev/null)"
fi

########################################
# TEST 138: WAL segments cleaned after flush
########################################
echo ""
echo "=== Test 138: WAL segments cleaned after flush ==="
DIR="$DATA_DIR/t138"
mkdir -p "$DIR"

# Write enough for multiple segments
BIG_INPUT=""
for i in $(seq 1 140); do
    BIG_INPUT="${BIG_INPUT}PUT flushkey_$(printf '%04d' $i) $(printf '%01000d' 0)
"
done
BIG_INPUT="${BIG_INPUT}COMPACT"
run_kv "$DIR" "$BIG_INPUT" > /dev/null

# Count WAL segment files after flush
SEG_COUNT=$(ls "$DIR"/wal_*.log 2>/dev/null | wc -l)
TOTAL=$((TOTAL + 1))
if [ "$SEG_COUNT" -ge 1 ] && [ "$SEG_COUNT" -le 2 ]; then
    PASS=$((PASS + 1))
    echo "PASS: After flush, old segments cleaned (remaining: $SEG_COUNT)"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: Expected 1-2 WAL segments after flush, got $SEG_COUNT"
    echo "  Files: $(ls "$DIR"/wal_*.log 2>/dev/null)"
fi

########################################
# TEST 139: Persistence with WAL segments
########################################
echo ""
echo "=== Test 139: Persistence with WAL segments ==="
DIR="$DATA_DIR/t139"
mkdir -p "$DIR"

# Write enough data to create multiple segments
BIG_INPUT=""
for i in $(seq 1 80); do
    BIG_INPUT="${BIG_INPUT}PUT persist_$(printf '%04d' $i) $(printf '%01000d' $i)
"
done
run_kv "$DIR" "$BIG_INPUT" > /dev/null

# Restart and verify data survived
OUTPUT=$(run_kv "$DIR" "GET persist_0001
GET persist_0040
GET persist_0080")

L1=$(echo "$OUTPUT" | sed -n '1p')
L2=$(echo "$OUTPUT" | sed -n '2p')
L3=$(echo "$OUTPUT" | sed -n '3p')

assert_eq "Persist across WAL segments: key 1" "$(printf '%01000d' 1)" "$L1"
assert_eq "Persist across WAL segments: key 40" "$(printf '%01000d' 40)" "$L2"
assert_eq "Persist across WAL segments: key 80" "$(printf '%01000d' 80)" "$L3"

########################################
# TEST 140: WAL segment replay order
########################################
echo ""
echo "=== Test 140: WAL segment replay order ==="
DIR="$DATA_DIR/t140"
mkdir -p "$DIR"

# Write key1 (will be in first segment)
run_kv "$DIR" "PUT first_key first_val" > /dev/null

# Write enough to force rotation, then write key2 in second segment
BIG_INPUT=""
for i in $(seq 1 65); do
    BIG_INPUT="${BIG_INPUT}PUT padding_$(printf '%04d' $i) $(printf '%01000d' 0)
"
done
BIG_INPUT="${BIG_INPUT}PUT second_key second_val"
run_kv "$DIR" "$BIG_INPUT" > /dev/null

# Restart and verify both keys present (replayed in order)
OUTPUT=$(run_kv "$DIR" "GET first_key
GET second_key")

L1=$(echo "$OUTPUT" | sed -n '1p')
L2=$(echo "$OUTPUT" | sed -n '2p')
assert_eq "WAL replay: first_key from segment 1" "first_val" "$L1"
assert_eq "WAL replay: second_key from segment 2" "second_val" "$L2"

########################################
# TEST 141: WAL corruption stops replay at corruption point
########################################
echo ""
echo "=== Test 141: WAL corruption stops replay at corruption point ==="
DIR="$DATA_DIR/t141"
mkdir -p "$DIR"

# Use FIFO to write a few small keys (under memtable flush threshold)
# then kill before flush so data is only in WAL
FIFO141="$DATA_DIR/fifo141"
mkfifo "$FIFO141"
"$BINARY" --data-dir "$DIR" < "$FIFO141" > "$DATA_DIR/t141_out.txt" 2>/dev/null &
BG141=$!
exec 7>"$FIFO141"

echo "PUT key_a val_a" >&7
echo "PUT key_b val_b" >&7
echo "PUT key_c val_c" >&7
sleep 1
kill -9 $BG141 2>/dev/null
wait $BG141 2>/dev/null
exec 7>&-
rm -f "$FIFO141"

# WAL segment should exist with 3 entries
WAL_FILE="$DIR/wal_000001.log"
TOTAL=$((TOTAL + 1))
if [ -f "$WAL_FILE" ]; then
    PASS=$((PASS + 1))
    echo "PASS: WAL file exists before corruption"

    # Get file size, corrupt somewhere in the middle (after first entry)
    FSIZE=$(wc -c < "$WAL_FILE")
    # Each entry is ~30 bytes: entry_type(1)+op(1)+seqnum(8)+expire_at(8)+key_len(4)+key(5)+val_len(4)+val(5)+crc(4)=40
    # Corrupt at byte ~50 (in 2nd entry area)
    if [ "$FSIZE" -gt 60 ]; then
        printf '\xff\xff\xff\xff\xff\xff\xff\xff' | dd of="$WAL_FILE" bs=1 seek=50 conv=notrunc 2>/dev/null
    fi

    # Restart and check: key_a should be recovered (first entry), key_b and key_c may be lost
    OUTPUT=$(run_kv "$DIR" "GET key_a
GET key_b
GET key_c")

    L1=$(echo "$OUTPUT" | sed -n '1p')
    L2=$(echo "$OUTPUT" | sed -n '2p')
    L3=$(echo "$OUTPUT" | sed -n '3p')

    assert_eq "Corruption: key_a survives (before corruption)" "val_a" "$L1"
    # key_b and key_c are at/after corruption point — should be NOT_FOUND
    assert_eq "Corruption: key_c lost (after corruption)" "NOT_FOUND" "$L3"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: No WAL file found after kill"
    TOTAL=$((TOTAL + 2)); FAIL=$((FAIL + 2))
fi

########################################
# TEST 142: First segment corrupted — all WAL data lost
########################################
echo ""
echo "=== Test 142: First segment corrupted ==="
DIR="$DATA_DIR/t142"
mkdir -p "$DIR"

# Use FIFO + small values to keep data under memtable flush threshold
FIFO142="$DATA_DIR/fifo142"
mkfifo "$FIFO142"
"$BINARY" --data-dir "$DIR" < "$FIFO142" > "$DATA_DIR/t142_out.txt" 2>/dev/null &
BG142=$!
exec 7>"$FIFO142"

echo "PUT corr_key1 val1" >&7
echo "PUT corr_key2 val2" >&7
sleep 1
kill -9 $BG142 2>/dev/null
wait $BG142 2>/dev/null
exec 7>&-
rm -f "$FIFO142"

# Corrupt segment 1 from the very beginning
SEG1_FILE="$DIR/wal_000001.log"
if [ -f "$SEG1_FILE" ]; then
    printf '\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00' | dd of="$SEG1_FILE" bs=1 seek=0 conv=notrunc 2>/dev/null
fi

# Restart: nothing should be recovered
OUTPUT=$(run_kv "$DIR" "GET corr_key1
GET corr_key2")

L1=$(echo "$OUTPUT" | sed -n '1p')
L2=$(echo "$OUTPUT" | sed -n '2p')

assert_eq "First seg corrupted: key 1 not found" "NOT_FOUND" "$L1"
assert_eq "First seg corrupted: key 2 not found" "NOT_FOUND" "$L2"

########################################
# TEST 143: WAL segments use 6-digit zero-padded naming
########################################
echo ""
echo "=== Test 143: WAL segments use 6-digit zero-padded naming ==="
DIR="$DATA_DIR/t143"
mkdir -p "$DIR"

# Use FIFO to keep process alive while we check file names
FIFO143="$DATA_DIR/fifo143"
mkfifo "$FIFO143"
"$BINARY" --data-dir "$DIR" < "$FIFO143" > "$DATA_DIR/t143_out.txt" 2>/dev/null &
BG143=$!
exec 7>"$FIFO143"

# Write enough data to trigger at least one segment rotation
for i in $(seq 1 80); do
    echo "PUT sortkey_$(printf '%04d' $i) $(printf '%01000d' 0)" >&7
done
sleep 1

# Check active WAL segment naming while process is alive
WAL_FILES=$(ls "$DIR"/wal_*.log 2>/dev/null)
HAS_WAL=0
BAD_FORMAT=0
for wf in $WAL_FILES; do
    HAS_WAL=1
    BASENAME=$(basename "$wf")
    case "$BASENAME" in
        wal_[0-9][0-9][0-9][0-9][0-9][0-9].log) ;;
        *) BAD_FORMAT=$((BAD_FORMAT + 1)) ;;
    esac
done

kill -9 $BG143 2>/dev/null
wait $BG143 2>/dev/null
exec 7>&-
rm -f "$FIFO143"

TOTAL=$((TOTAL + 1))
if [ "$HAS_WAL" -eq 1 ]; then
    PASS=$((PASS + 1))
    echo "PASS: WAL segment files exist"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: No WAL segment files found"
fi

assert_eq "All WAL segments use 6-digit zero-padded names" "0" "$BAD_FORMAT"

# Verify segment number is > 1 (rotation happened)
HIGHEST_SEG=$(ls "$DIR"/wal_*.log 2>/dev/null | sort | tail -1 | sed 's/.*wal_0*//' | sed 's/\.log//')
TOTAL=$((TOTAL + 1))
if [ -n "$HIGHEST_SEG" ] && [ "$HIGHEST_SEG" -gt 1 ] 2>/dev/null; then
    PASS=$((PASS + 1))
    echo "PASS: Segment rotation happened (highest segment: $HIGHEST_SEG)"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: Expected segment rotation (highest segment: ${HIGHEST_SEG:-none})"
fi

########################################
# TEST 144: WAL segment format unchanged (binary verification)
########################################
echo ""
echo "=== Test 144: WAL segment format unchanged ==="
DIR="$DATA_DIR/t144"
mkdir -p "$DIR"

FIFO144="$DATA_DIR/fifo144"
mkfifo "$FIFO144"
"$BINARY" --data-dir "$DIR" < "$FIFO144" > "$DATA_DIR/t144_out.txt" 2>/dev/null &
BG144=$!
exec 7>"$FIFO144"
echo "PUT testkey testvalue" >&7
sleep 1
kill -9 $BG144 2>/dev/null
wait $BG144 2>/dev/null
exec 7>&-
rm -f "$FIFO144"

WAL_SEG_FILE="$DIR/wal_000001.log"
if [ ! -f "$WAL_SEG_FILE" ]; then
    TOTAL=$((TOTAL + 7)); FAIL=$((FAIL + 7))
    echo "FAIL: No wal_000001.log found for binary verification"
else
    # Same binary format: entry_type(1) + op(1) + seqnum(8) + expire_at(8) + key_len(4) + key + val_len(4) + value + crc(4)
    WAL_RESULT=$(python3 -c "
import struct, sys, binascii
with open('$WAL_SEG_FILE', 'rb') as f:
    data = f.read()
if len(data) < 30:
    print('TOO_SHORT')
    sys.exit(0)
pos = 0
entry_type = data[pos]; pos += 1
op = data[pos]; pos += 1
seqnum = struct.unpack_from('<Q', data, pos)[0]; pos += 8
expire_at = struct.unpack_from('<Q', data, pos)[0]; pos += 8
key_len = struct.unpack_from('<I', data, pos)[0]; pos += 4
key = data[pos:pos+key_len].decode('utf-8'); pos += key_len
val_len = struct.unpack_from('<I', data, pos)[0]; pos += 4
val = data[pos:pos+val_len].decode('utf-8'); pos += val_len
crc_stored = struct.unpack_from('<I', data, pos)[0]; pos += 4
crc_computed = binascii.crc32(data[:pos-4]) & 0xffffffff
print(f'{entry_type} {op} {seqnum} {expire_at} {key} {val} {1 if crc_stored == crc_computed else 0}')
")
    ETYPE=$(echo "$WAL_RESULT" | awk '{print $1}')
    OPT=$(echo "$WAL_RESULT" | awk '{print $2}')
    SEQ=$(echo "$WAL_RESULT" | awk '{print $3}')
    EA=$(echo "$WAL_RESULT" | awk '{print $4}')
    WKEY=$(echo "$WAL_RESULT" | awk '{print $5}')
    WVAL=$(echo "$WAL_RESULT" | awk '{print $6}')
    CRC_OK=$(echo "$WAL_RESULT" | awk '{print $7}')

    assert_eq "WAL seg entry_type is 1 (single)" "1" "$ETYPE"
    assert_eq "WAL seg op is 1 (PUT)" "1" "$OPT"
    assert_eq "WAL seg seqnum is 1" "1" "$SEQ"
    assert_eq "WAL seg expire_at is 0" "0" "$EA"
    assert_eq "WAL seg key is testkey" "testkey" "$WKEY"
    assert_eq "WAL seg value is testvalue" "testvalue" "$WVAL"
    assert_eq "WAL seg CRC-32 matches" "1" "$CRC_OK"
fi

########################################
# TEST 145: Flush only deletes completed segments
########################################
echo ""
echo "=== Test 145: Flush only deletes completed segments ==="
DIR="$DATA_DIR/t145"
mkdir -p "$DIR"

# Write enough for 3+ segments
BIG_INPUT=""
for i in $(seq 1 200); do
    BIG_INPUT="${BIG_INPUT}PUT fkey_$(printf '%04d' $i) $(printf '%01000d' 0)
"
done
BIG_INPUT="${BIG_INPUT}FLUSH"
run_kv "$DIR" "$BIG_INPUT" > /dev/null

# At least one segment file should remain (the active one)
REMAINING=$(ls "$DIR"/wal_*.log 2>/dev/null | wc -l)
TOTAL=$((TOTAL + 1))
if [ "$REMAINING" -ge 1 ]; then
    PASS=$((PASS + 1))
    echo "PASS: At least one WAL segment remains after flush ($REMAINING)"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: No WAL segments remain after flush"
fi

########################################
# TEST 146: STATS still work after rotation
########################################
echo ""
echo "=== Test 146: STATS still work after rotation ==="
DIR="$DATA_DIR/t146"
mkdir -p "$DIR"

BIG_INPUT=""
for i in $(seq 1 70); do
    BIG_INPUT="${BIG_INPUT}PUT statkey_$(printf '%04d' $i) $(printf '%01000d' 0)
"
done
BIG_INPUT="${BIG_INPUT}STATS"
OUTPUT=$(run_kv "$DIR" "$BIG_INPUT")

assert_contains "STATS has total_keys after rotation" "total_keys=" "$OUTPUT"
assert_contains "STATS has wal_size after rotation" "wal_size=" "$OUTPUT"

TOTAL_KEYS_VAL=$(echo "$OUTPUT" | grep "total_keys=" | cut -d= -f2)
TOTAL=$((TOTAL + 1))
if [ "$TOTAL_KEYS_VAL" -ge 70 ] 2>/dev/null; then
    PASS=$((PASS + 1))
    echo "PASS: total_keys >= 70 after rotation ($TOTAL_KEYS_VAL)"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: total_keys should be >= 70, got $TOTAL_KEYS_VAL"
fi

########################################
# TEST 147: WAL rotation with transactions
########################################
echo ""
echo "=== Test 147: WAL rotation with transactions ==="
DIR="$DATA_DIR/t147"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "BEGIN
TX_PUT 1 txkey1 txval1
TX_PUT 1 txkey2 txval2
COMMIT 1
GET txkey1
GET txkey2")

COMMIT_LINE=$(echo "$OUTPUT" | sed -n '4p')
GET1=$(echo "$OUTPUT" | sed -n '5p')
GET2=$(echo "$OUTPUT" | sed -n '6p')

assert_match "TX COMMIT returns OK" "^OK" "$COMMIT_LINE"
assert_eq "TX key1 after commit" "txval1" "$GET1"
assert_eq "TX key2 after commit" "txval2" "$GET2"

# Verify WAL segment exists
TOTAL=$((TOTAL + 1))
if [ -f "$DIR/wal_000001.log" ]; then
    PASS=$((PASS + 1))
    echo "PASS: WAL segment exists after TX commit"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: No WAL segment after TX commit"
fi

# Restart and verify persistence
OUTPUT2=$(run_kv "$DIR" "GET txkey1
GET txkey2")

L1=$(echo "$OUTPUT2" | sed -n '1p')
L2=$(echo "$OUTPUT2" | sed -n '2p')
assert_eq "TX key1 persists after restart" "txval1" "$L1"
assert_eq "TX key2 persists after restart" "txval2" "$L2"

########################################
# TEST 148: CURSOR_SEEK then CURSOR_PREV returns predecessor
########################################
echo ""
echo "=== Test 148: CURSOR_SEEK then CURSOR_PREV returns predecessor ==="
DIR="$DATA_DIR/t148"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a val_a
PUT b val_b
PUT c val_c
PUT d val_d
CURSOR_OPEN
CURSOR_SEEK 1 c
CURSOR_PREV 1")

SEEK_LINE=$(echo "$OUTPUT" | sed -n '6p')
PREV_LINE=$(echo "$OUTPUT" | sed -n '7p')
assert_eq "CURSOR_SEEK to c returns c" "c	val_c" "$SEEK_LINE"
assert_eq "CURSOR_PREV after SEEK c returns b" "b	val_b" "$PREV_LINE"

########################################
# TEST 149: CURSOR_SEEK to first key then CURSOR_PREV returns END
########################################
echo ""
echo "=== Test 149: CURSOR_SEEK to first key then CURSOR_PREV returns END ==="
DIR="$DATA_DIR/t149"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a val_a
PUT b val_b
PUT c val_c
CURSOR_OPEN
CURSOR_SEEK 1 a
CURSOR_PREV 1")

SEEK_LINE=$(echo "$OUTPUT" | sed -n '5p')
PREV_LINE=$(echo "$OUTPUT" | sed -n '6p')
assert_eq "CURSOR_SEEK to a returns a" "a	val_a" "$SEEK_LINE"
assert_eq "CURSOR_PREV at first key returns END" "END" "$PREV_LINE"

########################################
# TEST 150: CURSOR_SEEK then multiple CURSOR_PREVs
########################################
echo ""
echo "=== Test 150: CURSOR_SEEK then multiple CURSOR_PREVs ==="
DIR="$DATA_DIR/t150"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a val_a
PUT b val_b
PUT c val_c
PUT d val_d
CURSOR_OPEN
CURSOR_SEEK 1 d
CURSOR_PREV 1
CURSOR_PREV 1
CURSOR_PREV 1
CURSOR_PREV 1")

SEEK_LINE=$(echo "$OUTPUT" | sed -n '6p')
P1=$(echo "$OUTPUT" | sed -n '7p')
P2=$(echo "$OUTPUT" | sed -n '8p')
P3=$(echo "$OUTPUT" | sed -n '9p')
P4=$(echo "$OUTPUT" | sed -n '10p')

assert_eq "SEEK to d" "d	val_d" "$SEEK_LINE"
assert_eq "PREV 1 returns c" "c	val_c" "$P1"
assert_eq "PREV 2 returns b" "b	val_b" "$P2"
assert_eq "PREV 3 returns a" "a	val_a" "$P3"
assert_eq "PREV 4 returns END" "END" "$P4"

########################################
# TEST 151: CURSOR_SEEK then CURSOR_NEXT still works correctly
########################################
echo ""
echo "=== Test 151: CURSOR_SEEK then CURSOR_NEXT still works ==="
DIR="$DATA_DIR/t151"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a val_a
PUT b val_b
PUT c val_c
CURSOR_OPEN
CURSOR_SEEK 1 b
CURSOR_NEXT 1")

SEEK_LINE=$(echo "$OUTPUT" | sed -n '5p')
NEXT_LINE=$(echo "$OUTPUT" | sed -n '6p')
assert_eq "CURSOR_SEEK to b returns b" "b	val_b" "$SEEK_LINE"
assert_eq "CURSOR_NEXT after SEEK returns c" "c	val_c" "$NEXT_LINE"

########################################
# TEST 152: Reverse cursor SEEK then PREV
########################################
echo ""
echo "=== Test 152: Reverse cursor SEEK then PREV ==="
DIR="$DATA_DIR/t152"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a val_a
PUT b val_b
PUT c val_c
PUT d val_d
CURSOR_OPEN --reverse
CURSOR_SEEK 1 c
CURSOR_PREV 1")

SEEK_LINE=$(echo "$OUTPUT" | sed -n '6p')
PREV_LINE=$(echo "$OUTPUT" | sed -n '7p')
assert_eq "Reverse SEEK to c returns c" "c	val_c" "$SEEK_LINE"
assert_eq "Reverse PREV after SEEK c returns d" "d	val_d" "$PREV_LINE"

########################################
# TEST 153: CURSOR_SEEK, CURSOR_NEXT, CURSOR_PREV round-trip
########################################
echo ""
echo "=== Test 153: CURSOR_SEEK, CURSOR_NEXT, CURSOR_PREV round-trip ==="
DIR="$DATA_DIR/t153"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a val_a
PUT b val_b
PUT c val_c
PUT d val_d
CURSOR_OPEN
CURSOR_SEEK 1 b
CURSOR_NEXT 1
CURSOR_PREV 1")

SEEK_LINE=$(echo "$OUTPUT" | sed -n '6p')
NEXT_LINE=$(echo "$OUTPUT" | sed -n '7p')
PREV_LINE=$(echo "$OUTPUT" | sed -n '8p')

assert_eq "SEEK to b" "b	val_b" "$SEEK_LINE"
assert_eq "NEXT returns c" "c	val_c" "$NEXT_LINE"
assert_eq "PREV returns b (round-trip)" "b	val_b" "$PREV_LINE"

########################################
# Round 8 Tests: BACKUP and RESTORE
########################################

echo ""
echo "=============================================="
echo "=== Round 8 Tests: BACKUP and RESTORE ==="
echo "=============================================="

########################################
# TEST 154: Basic BACKUP outputs OK
########################################
echo ""
echo "=== Test 154: Basic BACKUP outputs OK ==="
DIR="$DATA_DIR/t154"
BACKUP_DIR="$DATA_DIR/backup_t154"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT k1 v1
PUT k2 v2
PUT k3 v3
BACKUP $BACKUP_DIR")

BACKUP_LINE=$(echo "$OUTPUT" | sed -n '4p')
assert_eq "BACKUP outputs OK" "OK" "$BACKUP_LINE"
rm -rf "$BACKUP_DIR"

########################################
# TEST 155: BACKUP creates backup.meta file
########################################
echo ""
echo "=== Test 155: BACKUP creates backup.meta file ==="
DIR="$DATA_DIR/t155"
BACKUP_DIR="$DATA_DIR/backup_t155"
mkdir -p "$DIR"

run_kv "$DIR" "PUT key1 val1
PUT key2 val2
BACKUP $BACKUP_DIR" > /dev/null

TOTAL=$((TOTAL + 1))
if [ -f "$BACKUP_DIR/backup.meta" ]; then
    PASS=$((PASS + 1))
    echo "PASS: backup.meta file exists"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: backup.meta file does not exist"
    echo "  Files in backup dir: $(ls "$BACKUP_DIR" 2>/dev/null)"
fi

META_CONTENT=$(cat "$BACKUP_DIR/backup.meta" 2>/dev/null)
assert_contains "backup.meta contains max_seqnum= header" "max_seqnum=" "$META_CONTENT"
rm -rf "$BACKUP_DIR"

########################################
# TEST 156: BACKUP copies SSTable files, no WAL files
########################################
echo ""
echo "=== Test 156: BACKUP copies SSTable files, no WAL files ==="
DIR="$DATA_DIR/t156"
BACKUP_DIR="$DATA_DIR/backup_t156"
mkdir -p "$DIR"

run_kv "$DIR" "PUT key1 val1
PUT key2 val2
FLUSH
BACKUP $BACKUP_DIR" > /dev/null

SST_COUNT=$(ls "$BACKUP_DIR"/*.sst 2>/dev/null | wc -l)
WAL_COUNT=$(ls "$BACKUP_DIR"/wal*.log 2>/dev/null | wc -l)

TOTAL=$((TOTAL + 1))
if [ "$SST_COUNT" -ge 1 ] 2>/dev/null; then
    PASS=$((PASS + 1))
    echo "PASS: Backup has $SST_COUNT SSTable file(s)"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: No SSTable files in backup"
    echo "  Files: $(ls "$BACKUP_DIR" 2>/dev/null)"
fi

assert_eq "No WAL files in backup" "0" "$WAL_COUNT"
rm -rf "$BACKUP_DIR"

########################################
# TEST 157: BACKUP overwrites existing backup
########################################
echo ""
echo "=== Test 157: BACKUP overwrites existing backup ==="
DIR="$DATA_DIR/t157"
BACKUP_DIR="$DATA_DIR/backup_t157"
mkdir -p "$DIR"

# Create first backup with data_x=100
OUTPUT=$(run_kv "$DIR" "PUT data_x 100
BACKUP $BACKUP_DIR")

# Add more data and create second backup to the SAME path
OUTPUT=$(run_kv "$DIR" "PUT data_x 200
PUT data_y 300
BACKUP $BACKUP_DIR")

BACKUP_LINE=$(echo "$OUTPUT" | sed -n '3p')
assert_eq "Second BACKUP outputs OK" "OK" "$BACKUP_LINE"

# Restore and verify the new data
DIR157B="$DATA_DIR/t157b"
mkdir -p "$DIR157B"
OUTPUT=$(run_kv "$DIR157B" "RESTORE $BACKUP_DIR
GET data_x
GET data_y")

GET_X=$(echo "$OUTPUT" | sed -n '2p')
GET_Y=$(echo "$OUTPUT" | sed -n '3p')
assert_eq "Restored data_x is 200 (from overwritten backup)" "200" "$GET_X"
assert_eq "Restored data_y is 300 (from overwritten backup)" "300" "$GET_Y"
rm -rf "$BACKUP_DIR"

########################################
# TEST 158: Basic RESTORE from backup
########################################
echo ""
echo "=== Test 158: Basic RESTORE from backup ==="
DIR="$DATA_DIR/t158"
BACKUP_DIR="$DATA_DIR/backup_t158"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a val_a
PUT b val_b
PUT c val_c
BACKUP $BACKUP_DIR
DELETE a
DELETE b
DELETE c
RESTORE $BACKUP_DIR
GET a
GET b
GET c")

GET_A=$(echo "$OUTPUT" | sed -n '9p')
GET_B=$(echo "$OUTPUT" | sed -n '10p')
GET_C=$(echo "$OUTPUT" | sed -n '11p')

assert_eq "RESTORE: GET a returns val_a" "val_a" "$GET_A"
assert_eq "RESTORE: GET b returns val_b" "val_b" "$GET_B"
assert_eq "RESTORE: GET c returns val_c" "val_c" "$GET_C"
rm -rf "$BACKUP_DIR"

########################################
# TEST 159: RESTORE outputs OK
########################################
echo ""
echo "=== Test 159: RESTORE outputs OK ==="
DIR="$DATA_DIR/t159"
BACKUP_DIR="$DATA_DIR/backup_t159"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT key1 val1
BACKUP $BACKUP_DIR
RESTORE $BACKUP_DIR")

RESTORE_LINE=$(echo "$OUTPUT" | sed -n '3p')
assert_eq "RESTORE outputs OK" "OK" "$RESTORE_LINE"
rm -rf "$BACKUP_DIR"

########################################
# TEST 160: RESTORE from non-existent path
########################################
echo ""
echo "=== Test 160: RESTORE from non-existent path ==="
DIR="$DATA_DIR/t160"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "RESTORE /tmp/nonexistent_path_160_$$")

assert_eq "RESTORE nonexistent path" "ERROR: backup not found" "$OUTPUT"

########################################
# TEST 161: Writes continue after RESTORE with correct sequence numbers
########################################
echo ""
echo "=== Test 161: Writes continue after RESTORE with correct sequence numbers ==="
DIR="$DATA_DIR/t161"
BACKUP_DIR="$DATA_DIR/backup_t161"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT key1 val1
BACKUP $BACKUP_DIR
RESTORE $BACKUP_DIR
PUT key2 val2
GET key1
GET key2")

GET_1=$(echo "$OUTPUT" | sed -n '5p')
GET_2=$(echo "$OUTPUT" | sed -n '6p')

assert_eq "GET key1 after RESTORE" "val1" "$GET_1"
assert_eq "GET key2 after RESTORE+write" "val2" "$GET_2"
rm -rf "$BACKUP_DIR"

########################################
# TEST 162: RESTORE clears current data
########################################
echo ""
echo "=== Test 162: RESTORE clears current data ==="
DIR="$DATA_DIR/t162"
BACKUP_DIR="$DATA_DIR/backup_t162"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT data_x 100
BACKUP $BACKUP_DIR
PUT data_y 200
RESTORE $BACKUP_DIR
GET data_x
GET data_y")

GET_X=$(echo "$OUTPUT" | sed -n '5p')
GET_Y=$(echo "$OUTPUT" | sed -n '6p')

assert_eq "RESTORE: data_x is 100 (was in backup)" "100" "$GET_X"
assert_eq "RESTORE: data_y is NOT_FOUND (added after backup)" "NOT_FOUND" "$GET_Y"
rm -rf "$BACKUP_DIR"

########################################
# TEST 163: RESTORE invalidates open snapshots
########################################
echo ""
echo "=== Test 163: RESTORE invalidates open snapshots ==="
DIR="$DATA_DIR/t163"
BACKUP_DIR="$DATA_DIR/backup_t163"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a 1
SNAPSHOT
BACKUP $BACKUP_DIR
RESTORE $BACKUP_DIR
SNAP_GET 1 a")

SNAP_GET_LINE=$(echo "$OUTPUT" | sed -n '5p')
assert_eq "SNAP_GET after RESTORE returns error" "ERROR: invalid snapshot" "$SNAP_GET_LINE"
rm -rf "$BACKUP_DIR"

########################################
# TEST 164: RESTORE invalidates open transactions
########################################
echo ""
echo "=== Test 164: RESTORE invalidates open transactions ==="
DIR="$DATA_DIR/t164"
BACKUP_DIR="$DATA_DIR/backup_t164"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT key1 val1
BEGIN
TX_PUT 1 key1 newval
BACKUP $BACKUP_DIR
RESTORE $BACKUP_DIR
COMMIT 1")

COMMIT_LINE=$(echo "$OUTPUT" | sed -n '6p')
assert_eq "COMMIT after RESTORE returns error" "ERROR: invalid transaction" "$COMMIT_LINE"
rm -rf "$BACKUP_DIR"

########################################
# TEST 165: RESTORE invalidates open cursors
########################################
echo ""
echo "=== Test 165: RESTORE invalidates open cursors ==="
DIR="$DATA_DIR/t165"
BACKUP_DIR="$DATA_DIR/backup_t165"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT a 1
PUT b 2
CURSOR_OPEN
BACKUP $BACKUP_DIR
RESTORE $BACKUP_DIR
CURSOR_NEXT 1")

CURSOR_LINE=$(echo "$OUTPUT" | sed -n '6p')
assert_eq "CURSOR_NEXT after RESTORE returns error" "ERROR: invalid cursor" "$CURSOR_LINE"
rm -rf "$BACKUP_DIR"

########################################
# TEST 166: Backup data persists after engine restart
########################################
echo ""
echo "=== Test 166: Backup data persists after engine restart ==="
DIR="$DATA_DIR/t166"
BACKUP_DIR="$DATA_DIR/backup_t166"
mkdir -p "$DIR"

# First session: PUT data and BACKUP
run_kv "$DIR" "PUT persist_a val_a
PUT persist_b val_b
PUT persist_c val_c
BACKUP $BACKUP_DIR" > /dev/null

# Second session (new directory, simulating fresh start): RESTORE from backup
DIR166B="$DATA_DIR/t166b"
mkdir -p "$DIR166B"

OUTPUT=$(run_kv "$DIR166B" "RESTORE $BACKUP_DIR
GET persist_a
GET persist_b
GET persist_c")

GET_A=$(echo "$OUTPUT" | sed -n '2p')
GET_B=$(echo "$OUTPUT" | sed -n '3p')
GET_C=$(echo "$OUTPUT" | sed -n '4p')

assert_eq "After restart+RESTORE: persist_a" "val_a" "$GET_A"
assert_eq "After restart+RESTORE: persist_b" "val_b" "$GET_B"
assert_eq "After restart+RESTORE: persist_c" "val_c" "$GET_C"
rm -rf "$BACKUP_DIR"

########################################
# TEST 167: BACKUP then multiple RESTOREs
########################################
echo ""
echo "=== Test 167: BACKUP then multiple RESTOREs ==="
DIR="$DATA_DIR/t167"
BACKUP_DIR="$DATA_DIR/backup_t167"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT original 100
BACKUP $BACKUP_DIR
PUT original 200
RESTORE $BACKUP_DIR
GET original
PUT original 300
RESTORE $BACKUP_DIR
GET original")

GET1=$(echo "$OUTPUT" | sed -n '5p')
GET2=$(echo "$OUTPUT" | sed -n '8p')

assert_eq "First RESTORE recovers original value" "100" "$GET1"
assert_eq "Second RESTORE recovers original value again" "100" "$GET2"
rm -rf "$BACKUP_DIR"

########################################
# TEST 168: backup.meta format verification
########################################
echo ""
echo "=== Test 168: backup.meta format verification ==="
DIR="$DATA_DIR/t168"
BACKUP_DIR="$DATA_DIR/backup_t168"
mkdir -p "$DIR"

run_kv "$DIR" "PUT key1 val1
PUT key2 val2
FLUSH
BACKUP $BACKUP_DIR" > /dev/null

META_FILE="$BACKUP_DIR/backup.meta"
TOTAL=$((TOTAL + 1))
if [ -f "$META_FILE" ]; then
    PASS=$((PASS + 1))
    echo "PASS: backup.meta exists"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: backup.meta does not exist"
fi

# Verify header line format: max_seqnum=N
HEADER_LINE=$(head -1 "$META_FILE" 2>/dev/null)
assert_match "backup.meta header is max_seqnum=N" "^max_seqnum=[0-9]+" "$HEADER_LINE"

# Verify SSTable lines exist (format: <filename> <level> <max_seqnum>)
SST_LINE_COUNT=$(tail -n +2 "$META_FILE" 2>/dev/null | grep -cE '^.+\.sst [0-9]+ [0-9]+$')
TOTAL=$((TOTAL + 1))
if [ "$SST_LINE_COUNT" -ge 1 ] 2>/dev/null; then
    PASS=$((PASS + 1))
    echo "PASS: backup.meta has $SST_LINE_COUNT SSTable line(s)"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: backup.meta has no valid SSTable lines"
    echo "  Content: $(cat "$META_FILE" 2>/dev/null | head -5)"
fi
rm -rf "$BACKUP_DIR"

########################################
# TEST 169: RESTORE rebuilds bloom filters (GET works for all keys)
########################################
echo ""
echo "=== Test 169: RESTORE rebuilds bloom filters (GET works for all keys) ==="
DIR="$DATA_DIR/t169"
BACKUP_DIR="$DATA_DIR/backup_t169"
mkdir -p "$DIR"

# PUT 100 keys and flush to create SSTables
BF_INPUT=""
for i in $(seq 1 100); do
    BF_INPUT="${BF_INPUT}PUT bfkey_$(printf '%04d' $i) bfval_$i
"
done
BF_INPUT="${BF_INPUT}FLUSH
BACKUP $BACKUP_DIR"
run_kv "$DIR" "$BF_INPUT" > /dev/null

# RESTORE into a fresh directory
DIR169B="$DATA_DIR/t169b"
mkdir -p "$DIR169B"

# GET all 100 keys after RESTORE
BF_TEST="RESTORE $BACKUP_DIR
"
for i in $(seq 1 100); do
    BF_TEST="${BF_TEST}GET bfkey_$(printf '%04d' $i)
"
done
OUTPUT=$(run_kv "$DIR169B" "$BF_TEST")

# Count how many returned their expected value (not NOT_FOUND)
FOUND_COUNT=$(echo "$OUTPUT" | grep -c "^bfval_")
assert_eq "All 100 keys found after RESTORE (bloom filters rebuilt)" "100" "$FOUND_COUNT"
rm -rf "$BACKUP_DIR"

########################################
# TEST 170: BACKUP after COMPACT
########################################
echo ""
echo "=== Test 170: BACKUP after COMPACT ==="
DIR="$DATA_DIR/t170"
BACKUP_DIR="$DATA_DIR/backup_t170"
mkdir -p "$DIR"

OUTPUT=$(run_kv "$DIR" "PUT k1 v1
PUT k2 v2
PUT k3 v3
FLUSH
PUT k4 v4
PUT k5 v5
FLUSH
COMPACT
BACKUP $BACKUP_DIR")

BACKUP_LINE=$(echo "$OUTPUT" | tail -1)
assert_eq "BACKUP after COMPACT outputs OK" "OK" "$BACKUP_LINE"

# RESTORE into fresh directory and verify all keys
DIR170B="$DATA_DIR/t170b"
mkdir -p "$DIR170B"

OUTPUT=$(run_kv "$DIR170B" "RESTORE $BACKUP_DIR
GET k1
GET k2
GET k3
GET k4
GET k5")

GET_1=$(echo "$OUTPUT" | sed -n '2p')
GET_2=$(echo "$OUTPUT" | sed -n '3p')
GET_3=$(echo "$OUTPUT" | sed -n '4p')
GET_4=$(echo "$OUTPUT" | sed -n '5p')
GET_5=$(echo "$OUTPUT" | sed -n '6p')

assert_eq "RESTORE after COMPACT: k1" "v1" "$GET_1"
assert_eq "RESTORE after COMPACT: k2" "v2" "$GET_2"
assert_eq "RESTORE after COMPACT: k3" "v3" "$GET_3"
assert_eq "RESTORE after COMPACT: k4" "v4" "$GET_4"
assert_eq "RESTORE after COMPACT: k5" "v5" "$GET_5"
rm -rf "$BACKUP_DIR"

########################################
# SUMMARY
########################################
echo ""
echo "========================================"
echo "Test Summary: $PASS/$TOTAL passed, $FAIL failed"
echo "========================================"

cleanup

mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then
    echo "1.0" > /logs/verifier/reward.txt
    echo "All tests passed!"
else
    echo "0.0" > /logs/verifier/reward.txt
    echo "Some tests failed."
fi
