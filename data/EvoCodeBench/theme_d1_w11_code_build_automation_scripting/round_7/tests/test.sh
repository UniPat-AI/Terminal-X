#!/bin/bash
# Round 7 Oracle Test
# Tests the three bug fixes:
#   1. Content hash includes build profile
#   2. Journal lockfile uses .forge_journal/.lock
#   3. Cache stamps correct after --changed build
#
# Runs at /app inside Docker.

set -uo pipefail

TOTAL=0
PASSED=0
FAILED=0

pass() {
    local desc="$1"
    ((TOTAL++))
    ((PASSED++))
    echo "PASS: $desc"
}

fail() {
    local desc="$1"
    ((TOTAL++))
    ((FAILED++))
    echo "FAIL: $desc"
}

mkdir -p /logs/verifier

# ------------------------------------------------------------------
# Setup: ensure forge is executable and working
# ------------------------------------------------------------------
cd /app || { echo "FAIL: cannot cd /app"; echo "0.0" > /logs/verifier/reward.txt; exit 0; }

if [[ ! -x ./forge ]]; then
    echo "FAIL: forge not executable"
    echo "0.0" > /logs/verifier/reward.txt
    exit 0
fi

# Source libs to get direct access to functions
export FORGE_ROOT="/app"
source "$FORGE_ROOT/lib/common.sh"   2>/dev/null || true
source "$FORGE_ROOT/lib/manifest.sh" 2>/dev/null || true
source "$FORGE_ROOT/lib/depgraph.sh" 2>/dev/null || true
source "$FORGE_ROOT/lib/builder.sh"  2>/dev/null || true
source "$FORGE_ROOT/lib/cache.sh"    2>/dev/null || true
source "$FORGE_ROOT/lib/artifact.sh" 2>/dev/null || true
source "$FORGE_ROOT/lib/reporter.sh" 2>/dev/null || true
source "$FORGE_ROOT/lib/configgen.sh" 2>/dev/null || true
source "$FORGE_ROOT/lib/parallel.sh" 2>/dev/null || true
source "$FORGE_ROOT/lib/graph.sh"    2>/dev/null || true
source "$FORGE_ROOT/lib/journal.sh"  2>/dev/null || true

# ==================================================================
# Test 1: get_src_hash includes profile (Bug 1 fix)
# ==================================================================
echo ""
echo "=== Bug 1: Profile-Aware Content Hash ==="

# 1a. Different profiles produce different hashes
hash_release=$(get_src_hash "libbase" "release" 2>/dev/null)
hash_debug=$(get_src_hash "libbase" "debug" 2>/dev/null)

if [[ -n "$hash_release" && -n "$hash_debug" && "$hash_release" != "$hash_debug" ]]; then
    pass "1a: get_src_hash(libbase, release) != get_src_hash(libbase, debug)"
else
    fail "1a: get_src_hash should produce different hashes for different profiles (release=$hash_release, debug=$hash_debug)"
fi

# 1b. Same profile produces same hash (determinism)
hash_release2=$(get_src_hash "libbase" "release" 2>/dev/null)
if [[ "$hash_release" == "$hash_release2" ]]; then
    pass "1b: get_src_hash(libbase, release) is deterministic"
else
    fail "1b: get_src_hash should be deterministic"
fi

# 1c. Build release then debug; release should still be cached
./forge clean --all > /dev/null 2>&1
./forge build --all --profile release > /dev/null 2>&1

# Check release is cached
release_status=$(./forge cache status --profile release 2>&1)
if echo "$release_status" | grep -q "cached"; then
    pass "1c: release profile shows cached after build"
else
    fail "1c: release profile should show cached after build"
    echo "  cache status output: $(echo "$release_status" | head -5)"
fi

# Check debug is NOT cached (different profile hash)
debug_status=$(./forge cache status --package libbase --profile debug 2>&1)
if echo "$debug_status" | grep -q "no cache"; then
    pass "1d: debug profile not cached after release-only build"
else
    fail "1d: debug profile should not be cached after release-only build (got: $debug_status)"
fi

# 1e. Build debug; release should still remain cached
./forge build --all --profile debug > /dev/null 2>&1
release_status_after=$(./forge cache status --profile release 2>&1)
if echo "$release_status_after" | grep -q "cached" && ! echo "$release_status_after" | grep -q "stale"; then
    pass "1e: release still cached after building debug"
else
    fail "1e: release should remain cached after building debug (got: $release_status_after)"
fi

# 1f. get_src_hash accepts profile as second argument (API check)
# Calling with one arg should still work (defaults to release)
hash_default=$(get_src_hash "libbase" 2>/dev/null)
if [[ -n "$hash_default" && ${#hash_default} -eq 64 ]]; then
    pass "1f: get_src_hash with default profile returns valid hash"
else
    fail "1f: get_src_hash with default profile should return 64-char hash (got: $hash_default)"
fi

# ==================================================================
# Test 2: Journal lockfile path (Bug 2 fix)
# ==================================================================
echo ""
echo "=== Bug 2: Journal Lock File Path ==="

# 2a. Verify the configured lock file at runtime instead of relying on source layout.
rm -f /app/.forge_journal/.lock /app/.forge_journal/events.jsonl.lock
./forge journal clear > /dev/null 2>&1
./forge clean --all > /dev/null 2>&1
./forge build --package libbase > /dev/null 2>&1
if [[ -f "/app/.forge_journal/.lock" ]]; then
    pass "2a: journal writes create .forge_journal/.lock"
else
    fail "2a: journal writes should use .forge_journal/.lock"
fi

# 2b. Check that it does NOT create events.jsonl.lock (the old buggy path)
if [[ -f "/app/.forge_journal/events.jsonl.lock" ]]; then
    fail "2b: journal writes should not create events.jsonl.lock"
else
    pass "2b: journal writes do not create events.jsonl.lock"
fi

# 2c. Build with parallelism and check all events are present
./forge clean --all > /dev/null 2>&1
./forge journal clear > /dev/null 2>&1
./forge build --all -j 4 > /dev/null 2>&1

JOURNAL_FILE="/app/.forge_journal/events.jsonl"
if [[ -f "$JOURNAL_FILE" ]]; then
    # Count build_start + build_complete events: should be 8 each = 16 total
    start_count=$(jq -c 'select(.event == "build_start")' "$JOURNAL_FILE" 2>/dev/null | wc -l)
    complete_count=$(jq -c 'select(.event == "build_complete")' "$JOURNAL_FILE" 2>/dev/null | wc -l)

    if (( start_count >= 8 )); then
        pass "2c: parallel build produced $start_count build_start events (>= 8)"
    else
        fail "2c: parallel build should produce >= 8 build_start events (got $start_count)"
    fi

    if (( complete_count >= 8 )); then
        pass "2d: parallel build produced $complete_count build_complete events (>= 8)"
    else
        fail "2d: parallel build should produce >= 8 build_complete events (got $complete_count)"
    fi

    # 2e. All lines should be valid JSON
    all_valid=1
    while IFS= read -r line; do
        if [[ -z "$line" ]]; then continue; fi
        if ! echo "$line" | jq . > /dev/null 2>&1; then
            all_valid=0
            break
        fi
    done < "$JOURNAL_FILE"

    if [[ "$all_valid" == "1" ]]; then
        pass "2e: all journal lines valid JSON after parallel build"
    else
        fail "2e: some journal lines are not valid JSON after parallel build"
    fi
else
    fail "2c: journal file does not exist after parallel build"
    fail "2d: journal file does not exist"
    fail "2e: journal file does not exist"
fi

# 2f. Check that the .lock file is in the journal directory (not next to events.jsonl)
# After the build, the lock file should have been created in the right place
if [[ -f "/app/.forge_journal/.lock" ]]; then
    pass "2f: .forge_journal/.lock file exists"
else
    # The lock file may have been cleaned up; check that at least the old one doesn't exist
    if [[ ! -f "/app/.forge_journal/events.jsonl.lock" ]]; then
        pass "2f: no events.jsonl.lock file (correct lock location used)"
    else
        fail "2f: events.jsonl.lock exists instead of .forge_journal/.lock"
    fi
fi

# ==================================================================
# Test 3: Cache stamps correct after --changed build (Bug 3 fix)
# ==================================================================
echo ""
echo "=== Bug 3: Cache Stamps After --changed Build ==="

# 3a. Basic --changed correctness: modify libbase, rebuild, all should be cached
./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

# Verify everything is cached before modification
pre_status=$(./forge cache status 2>&1)
pre_stale=$(echo "$pre_status" | grep -c "stale" || true)
if [[ "$pre_stale" == "0" ]]; then
    pass "3a-pre: all cached before modification"
else
    fail "3a-pre: expected all cached before modification (found $pre_stale stale)"
fi

# Modify libbase source
echo "/* bug3 test change */" >> /app/packages/libbase/src/base.c

# Run --changed
./forge build --changed > /dev/null 2>&1

# Check cache status - ALL packages should be cached (no stale)
post_status=$(./forge cache status 2>&1)
post_stale=$(echo "$post_status" | grep -c "stale" || true)

if [[ "$post_stale" == "0" ]]; then
    pass "3a: no stale packages after --changed build"
else
    fail "3a: expected 0 stale packages after --changed build (got $post_stale)"
    echo "  Status output:"
    echo "$post_status" | sed 's/^/    /'
fi

# 3b. Specifically check that libcrypto (direct dependent of libbase) is cached
crypto_status=$(./forge cache status --package libcrypto 2>&1)
if echo "$crypto_status" | grep -q "cached ("; then
    pass "3b: libcrypto cached after --changed rebuild"
else
    fail "3b: libcrypto should be cached after --changed rebuild (got: $crypto_status)"
fi

# 3c. Check that libstore (transitive dependent) is cached
store_status=$(./forge cache status --package libstore 2>&1)
if echo "$store_status" | grep -q "cached ("; then
    pass "3c: libstore cached after --changed rebuild"
else
    fail "3c: libstore should be cached after --changed rebuild (got: $store_status)"
fi

# 3d. Verify that a second --changed reports everything up to date
second_changed=$(./forge build --changed 2>&1)
if echo "$second_changed" | grep -q "Everything up to date"; then
    pass "3d: second --changed says everything up to date"
else
    fail "3d: second --changed should say everything up to date (got: $second_changed)"
fi

# Restore libbase
sed -i '/\/\* bug3 test change \*\//d' /app/packages/libbase/src/base.c

# 3e. Same test with deeper transitive chain
# Modify libbase again, but check svc-auth (depends on libcrypto+libstore -> libbase)
./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

echo "/* bug3 deep chain */" >> /app/packages/libbase/src/base.c
./forge build --changed > /dev/null 2>&1

svc_auth_status=$(./forge cache status --package svc-auth 2>&1)
if echo "$svc_auth_status" | grep -q "cached ("; then
    pass "3e: svc-auth cached after --changed rebuild (deep chain)"
else
    fail "3e: svc-auth should be cached after --changed rebuild (got: $svc_auth_status)"
fi

# Restore
sed -i '/\/\* bug3 deep chain \*\//d' /app/packages/libbase/src/base.c

# 3f. Same test with parallel --changed build
./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

echo "/* bug3 parallel */" >> /app/packages/libbase/src/base.c
./forge build --changed -j 4 > /dev/null 2>&1

par_status=$(./forge cache status 2>&1)
par_stale=$(echo "$par_status" | grep -c "stale" || true)
if [[ "$par_stale" == "0" ]]; then
    pass "3f: no stale after parallel --changed build"
else
    fail "3f: expected 0 stale after parallel --changed build (got $par_stale)"
fi

# Restore
sed -i '/\/\* bug3 parallel \*\//d' /app/packages/libbase/src/base.c

# ==================================================================
# Test 4: Round 6 journal trigger regression still holds
# ==================================================================
echo ""
echo "=== Regression: Round 6 Journal Trigger Semantics ==="

./forge clean --all > /dev/null 2>&1
./forge journal clear > /dev/null 2>&1
./forge build --package libbase > /dev/null 2>&1
./forge build --package libbase > /dev/null 2>&1

skip_trigger=$(jq -r 'select(.event == "build_skip" and .package == "libbase") | .trigger' "$JOURNAL_FILE" 2>/dev/null | tail -1)
skip_cache_hit=$(jq -r 'select(.event == "build_skip" and .package == "libbase") | .cache_hit' "$JOURNAL_FILE" 2>/dev/null | tail -1)

if [[ "$skip_trigger" == "manual" ]]; then
    pass "4a: build_skip trigger remains manual"
else
    fail "4a: build_skip trigger should be manual (got: ${skip_trigger:-missing})"
fi

if [[ "$skip_cache_hit" == "true" ]]; then
    pass "4b: build_skip records cache_hit=true"
else
    fail "4b: build_skip should record cache_hit=true (got: ${skip_cache_hit:-missing})"
fi

# ==================================================================
# Test 5: Internal test suite still passes (regression check)
# ==================================================================
echo ""
echo "=== Regression: Internal Test Suite ==="

internal_out=$(bash /app/tests/run_tests.sh 2>&1)
internal_rc=$?
if [[ $internal_rc -eq 0 ]]; then
    pass "5a: internal test suite passes"
else
    fail "5a: internal test suite failed (rc=$internal_rc)"
    # Show last few lines for debugging
    echo "$internal_out" | tail -5 | sed 's/^/    /'
fi

# ==================================================================
# Summary
# ==================================================================
echo ""
echo "=== Round 7 Results: $PASSED/$TOTAL passed, $FAILED failed ==="

if [[ $FAILED -eq 0 ]]; then
    echo "1.0" > /logs/verifier/reward.txt
else
    score="0.0"
    echo "$score" > /logs/verifier/reward.txt
fi
