#!/bin/bash
# Round 6 Oracle Test: Build Event Journal and Timing
# Tests journal creation, events, query filters, parallel safety,
# clean preservation, and report integration.

set -uo pipefail

TOTAL=0
PASSED=0
FAILED=0

check_contains() {
    local desc="$1" output="$2" expected="$3"
    ((TOTAL++))
    if echo "$output" | grep -qF -- "$expected"; then
        echo "PASS: $desc"
        ((PASSED++))
    else
        echo "FAIL: $desc -- expected '$expected' in output"
        echo "  output: $(echo "$output" | head -5)"
        ((FAILED++))
    fi
}

check_not_contains() {
    local desc="$1" output="$2" unexpected="$3"
    ((TOTAL++))
    if echo "$output" | grep -qF -- "$unexpected"; then
        echo "FAIL: $desc -- unexpected '$unexpected' found in output"
        ((FAILED++))
    else
        echo "PASS: $desc"
        ((PASSED++))
    fi
}

check_eq() {
    local desc="$1" expected="$2" actual="$3"
    ((TOTAL++))
    if [[ "$expected" == "$actual" ]]; then
        echo "PASS: $desc"
        ((PASSED++))
    else
        echo "FAIL: $desc -- expected '$expected', got '$actual'"
        ((FAILED++))
    fi
}

check_ge() {
    local desc="$1" actual="$2" min="$3"
    ((TOTAL++))
    if (( actual >= min )); then
        echo "PASS: $desc"
        ((PASSED++))
    else
        echo "FAIL: $desc -- expected >= $min, got $actual"
        ((FAILED++))
    fi
}

check_exit_zero() {
    local desc="$1" rc="$2"
    ((TOTAL++))
    if [[ "$rc" -eq 0 ]]; then
        echo "PASS: $desc"
        ((PASSED++))
    else
        echo "FAIL: $desc -- rc=$rc"
        ((FAILED++))
    fi
}

artifact_path() {
    local pkg="$1" profile="${2:-release}"
    if [[ "$pkg" == lib* ]]; then
        echo "packages/$pkg/build/$profile/$pkg.a"
    else
        echo "packages/$pkg/build/$profile/$pkg"
    fi
}

file_mtime() {
    stat -c %Y "$1" 2>/dev/null || echo 0
}

check_mtime_increased() {
    local desc="$1" file="$2" before="$3"
    local after
    after=$(file_mtime "$file")
    ((TOTAL++))
    if (( after > before )); then
        echo "PASS: $desc"
        ((PASSED++))
    else
        echo "FAIL: $desc -- expected $file mtime to increase (before=$before after=$after)"
        ((FAILED++))
    fi
}

check_mtime_unchanged() {
    local desc="$1" file="$2" before="$3"
    local after
    after=$(file_mtime "$file")
    ((TOTAL++))
    if [[ "$after" == "$before" ]]; then
        echo "PASS: $desc"
        ((PASSED++))
    else
        echo "FAIL: $desc -- expected $file mtime unchanged (before=$before after=$after)"
        ((FAILED++))
    fi
}

check_hash_file_format() {
    local desc="$1" file="$2"
    ((TOTAL++))
    if [[ ! -f "$file" ]]; then
        echo "FAIL: $desc -- missing $file"
        ((FAILED++))
        return
    fi

    local bad=0
    local first
    first=$(head -1 "$file")
    if [[ ! "$first" =~ ^[0-9a-f]{64}$ ]]; then
        bad=1
    fi

    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        if [[ ! "$line" =~ ^[a-z0-9_-]+:[0-9a-f]{64}$ ]]; then
            bad=1
            break
        fi
    done < <(tail -n +2 "$file")

    if [[ $bad -eq 0 ]]; then
        echo "PASS: $desc"
        ((PASSED++))
    else
        echo "FAIL: $desc -- invalid hash stamp format"
        ((FAILED++))
    fi
}

cd /app
mkdir -p /logs/verifier

# ======================================================================
echo ""
echo "=== A. Internal test suite ==="
# ======================================================================
bash tests/run_tests.sh > /tmp/r6_internal.out 2>&1
rc=$?
internal_output=$(cat /tmp/r6_internal.out)
((TOTAL++))
if [[ $rc -eq 0 ]]; then
    echo "PASS: internal test suite passes"
    ((PASSED++))
else
    echo "FAIL: internal test suite failed (rc=$rc)"
    echo "$internal_output" | tail -20
    ((FAILED++))
fi

# ======================================================================
echo ""
echo "=== B. Journal Basics ==="
# ======================================================================

# B1. Journal file creation
./forge clean --all > /dev/null 2>&1
./forge journal clear > /dev/null 2>&1
rm -rf .forge_journal
build_journal_rc=0
./forge build --all > /dev/null 2>&1 || build_journal_rc=$?
check_exit_zero "build --all for journal creation exits 0" "$build_journal_rc"

((TOTAL++))
if [[ -f .forge_journal/events.jsonl ]]; then
    echo "PASS: journal file created after build"
    ((PASSED++))
else
    echo "FAIL: .forge_journal/events.jsonl not created"
    ((FAILED++))
fi

# B2. Journal has events after build
journal_out=$(./forge journal 2>&1)
check_not_contains "journal has events" "$journal_out" "No build events"
check_contains "journal shows build_start" "$journal_out" "build_start"
check_contains "journal shows build_complete" "$journal_out" "build_complete"

# B3. Event count: at least 8 build_start + 8 build_complete = 16
event_count=$(wc -l < .forge_journal/events.jsonl)
check_ge "at least 16 journal events" "$event_count" 16

# B4. All lines are valid JSON
all_json_valid=1
while IFS= read -r line; do
    if ! echo "$line" | jq . > /dev/null 2>&1; then
        all_json_valid=0
        break
    fi
done < .forge_journal/events.jsonl
((TOTAL++))
if [[ "$all_json_valid" == "1" ]]; then
    echo "PASS: all journal lines are valid JSON"
    ((PASSED++))
else
    echo "FAIL: some journal lines are not valid JSON"
    ((FAILED++))
fi

# B5. Events have all required fields
first_event=$(head -1 .forge_journal/events.jsonl)
for field in timestamp event package profile duration_ms cache_hit trigger; do
    has_field=$(echo "$first_event" | jq "has(\"$field\")")
    ((TOTAL++))
    if [[ "$has_field" == "true" ]]; then
        echo "PASS: first event has field '$field'"
        ((PASSED++))
    else
        echo "FAIL: first event missing field '$field'"
        ((FAILED++))
    fi
done

# B6. build_complete has cache_hit=false
complete_event=$(jq -c 'select(.event == "build_complete")' .forge_journal/events.jsonl | head -1)
cache_hit_complete=$(echo "$complete_event" | jq -r '.cache_hit')
check_eq "build_complete cache_hit=false" "false" "$cache_hit_complete"

# B7. build_complete has numeric duration_ms >= 0
dur_complete=$(echo "$complete_event" | jq -r '.duration_ms')
((TOTAL++))
if [[ "$dur_complete" =~ ^[0-9]+$ ]]; then
    echo "PASS: build_complete has numeric duration_ms"
    ((PASSED++))
else
    echo "FAIL: build_complete duration_ms not numeric: $dur_complete"
    ((FAILED++))
fi

# ======================================================================
echo ""
echo "=== C. Build Skip Events ==="
# ======================================================================

# C1. Second build should produce build_skip events
./forge journal clear > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

skip_events=$(jq -c 'select(.event == "build_skip")' .forge_journal/events.jsonl | wc -l)
check_ge "cached build produces build_skip events" "$skip_events" 8

# C2. build_skip has cache_hit=true
skip_event=$(jq -c 'select(.event == "build_skip")' .forge_journal/events.jsonl | head -1)
skip_cache=$(echo "$skip_event" | jq -r '.cache_hit')
check_eq "build_skip cache_hit=true" "true" "$skip_cache"

# C3. build_skip has duration_ms=0
skip_dur=$(echo "$skip_event" | jq -r '.duration_ms')
check_eq "build_skip duration_ms=0" "0" "$skip_dur"

# C4. build_skip uses manual trigger; cache_hit=true is the cache-hit signal.
skip_trigger=$(echo "$skip_event" | jq -r '.trigger')
check_eq "build_skip trigger=manual" "manual" "$skip_trigger"

# C5. No build_start/build_complete in cached build
start_count=$(jq -c 'select(.event == "build_start")' .forge_journal/events.jsonl | wc -l)
complete_count=$(jq -c 'select(.event == "build_complete")' .forge_journal/events.jsonl | wc -l)
check_eq "no build_start in cached build" "0" "$start_count"
check_eq "no build_complete in cached build" "0" "$complete_count"

# ======================================================================
echo ""
echo "=== D. Journal Query Filters ==="
# ======================================================================

# Reset with a fresh build
./forge journal clear > /dev/null 2>&1
./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1
# Also do a cached build for skip events
./forge build --all > /dev/null 2>&1

# D1. --package filter
journal_pkg=$(./forge journal --package libbase 2>&1)
check_contains "journal --package shows libbase" "$journal_pkg" "libbase"
check_not_contains "journal --package excludes svc-auth" "$journal_pkg" "svc-auth"
check_not_contains "journal --package excludes libcrypto" "$journal_pkg" "libcrypto"

# D2. --builds-only filter
builds_only=$(./forge journal --builds-only 2>&1)
check_not_contains "builds-only excludes build_skip" "$builds_only" "build_skip"
check_not_contains "builds-only excludes build_start" "$builds_only" "build_start"
check_contains "builds-only includes build_complete" "$builds_only" "build_complete"

# D3. --profile filter
journal_rel=$(./forge journal --profile release 2>&1)
check_contains "journal --profile release shows release" "$journal_rel" "release"

./forge journal clear > /dev/null 2>&1
./forge clean --all > /dev/null 2>&1
./forge build --all --profile debug > /dev/null 2>&1
journal_debug=$(./forge journal --profile debug 2>&1)
check_contains "journal --profile debug shows debug" "$journal_debug" "debug"
check_not_contains "journal --profile debug excludes release" "$journal_debug" "release"

# D4. --last N limits output
journal_last=$(./forge journal --last 3 2>&1)
line_count=$(echo "$journal_last" | wc -l)
((TOTAL++))
if (( line_count <= 3 )); then
    echo "PASS: journal --last 3 returns at most 3 lines"
    ((PASSED++))
else
    echo "FAIL: journal --last 3 should return <= 3 lines (got $line_count)"
    ((FAILED++))
fi

# D5. No journal
./forge journal clear > /dev/null 2>&1
empty_journal=$(./forge journal 2>&1)
check_contains "empty journal message" "$empty_journal" "No build events"

# ======================================================================
echo ""
echo "=== E. Journal Clear ==="
# ======================================================================

./forge build --all > /dev/null 2>&1
./forge journal clear > /dev/null 2>&1
clear_out=$(./forge journal 2>&1)
check_contains "journal cleared successfully" "$clear_out" "No build events"

# ======================================================================
echo ""
echo "=== F. Clean Does Not Clear Journal ==="
# ======================================================================

./forge journal clear > /dev/null 2>&1
./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

# Verify journal has events
pre_clean=$(./forge journal 2>&1)
check_not_contains "journal has events before clean" "$pre_clean" "No build events"

# Clean should not touch journal
./forge clean --all > /dev/null 2>&1
post_clean=$(./forge journal 2>&1)
check_not_contains "clean --all preserves journal" "$post_clean" "No build events"

# ======================================================================
echo ""
echo "=== G. Trigger Detection ==="
# ======================================================================

# G1. Fresh build (no cache) -> trigger should be no_cache
./forge journal clear > /dev/null 2>&1
./forge clean --all > /dev/null 2>&1
clean_cache 2>/dev/null || rm -rf /app/.forge_cache
./forge build --package libbase > /dev/null 2>&1

trigger_event=$(jq -c 'select(.event == "build_start")' .forge_journal/events.jsonl | head -1)
trigger_val=$(echo "$trigger_event" | jq -r '.trigger')
check_eq "fresh build trigger is no_cache" "no_cache" "$trigger_val"

# G2. Source change -> trigger should be source_changed
./forge journal clear > /dev/null 2>&1
echo "/* trigger test */" >> packages/libbase/src/base.c
./forge build --package libbase > /dev/null 2>&1

trigger_event2=$(jq -c 'select(.event == "build_start")' .forge_journal/events.jsonl | head -1)
trigger_val2=$(echo "$trigger_event2" | jq -r '.trigger')
check_eq "source change trigger is source_changed" "source_changed" "$trigger_val2"
sed -i '/\/\* trigger test \*\//d' packages/libbase/src/base.c

# G3. Dep change -> trigger should be dep_changed
./forge build --all > /dev/null 2>&1
./forge journal clear > /dev/null 2>&1
echo "/* dep trigger test */" >> packages/libbase/src/base.c
./forge build --all > /dev/null 2>&1

# libcrypto depends on libbase; its trigger should be dep_changed
dep_trigger=$(jq -c 'select(.event == "build_start" and .package == "libcrypto")' .forge_journal/events.jsonl | head -1)
dep_trigger_val=$(echo "$dep_trigger" | jq -r '.trigger')
check_eq "dep change trigger is dep_changed" "dep_changed" "$dep_trigger_val"
sed -i '/\/\* dep trigger test \*\//d' packages/libbase/src/base.c

# ======================================================================
echo ""
echo "=== H. Parallel Build Journal Safety ==="
# ======================================================================

./forge journal clear > /dev/null 2>&1
./forge clean --all > /dev/null 2>&1
./forge build --all -j 4 > /dev/null 2>&1

# All events should be valid JSON
para_valid=1
while IFS= read -r line; do
    if ! echo "$line" | jq . > /dev/null 2>&1; then
        para_valid=0
        break
    fi
done < .forge_journal/events.jsonl
((TOTAL++))
if [[ "$para_valid" == "1" ]]; then
    echo "PASS: parallel build journal lines are valid JSON"
    ((PASSED++))
else
    echo "FAIL: parallel build corrupted journal (invalid JSON)"
    ((FAILED++))
fi

# At least 16 events (8 start + 8 complete) for 8 packages
para_count=$(wc -l < .forge_journal/events.jsonl)
check_ge "parallel build has >= 16 events" "$para_count" 16

# Each of the 8 packages should have build_start and build_complete
for pkg in libbase libcrypto libnet libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    pkg_starts=$(jq -c "select(.event == \"build_start\" and .package == \"$pkg\")" .forge_journal/events.jsonl | wc -l)
    pkg_completes=$(jq -c "select(.event == \"build_complete\" and .package == \"$pkg\")" .forge_journal/events.jsonl | wc -l)
    check_ge "parallel: $pkg has build_start" "$pkg_starts" 1
    check_ge "parallel: $pkg has build_complete" "$pkg_completes" 1
done

# ======================================================================
echo ""
echo "=== I. Report with Last Build Column ==="
# ======================================================================

./forge journal clear > /dev/null 2>&1
./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

report_out=$(./forge report 2>&1)
check_contains "report has LAST BUILD header" "$report_out" "LAST BUILD"
check_contains "report shows svc-scheduler full name" "$report_out" "svc-scheduler"
check_contains "report shows ms duration" "$report_out" "ms"

# ======================================================================
echo ""
echo "=== J. Journal Format (Display) ==="
# ======================================================================

# Journal display should have timestamp, event type, package, profile
journal_display=$(./forge journal --last 5 2>&1)
check_contains "journal display has timestamp format" "$journal_display" "T"
check_contains "journal display has Z suffix" "$journal_display" "Z"

# ======================================================================
echo ""
echo "=== K. Previous rounds regression ==="
# ======================================================================

# K1. Build and test still work
./forge clean --all > /dev/null 2>&1
build_all_rc=0
build_all=$(./forge build --all 2>&1) || build_all_rc=$?
check_exit_zero "build --all exits 0" "$build_all_rc"
check_contains "build --all succeeds" "$build_all" "All packages built successfully"
for pkg in libbase libcrypto libnet libstore; do
    [[ -f "$(artifact_path "$pkg")" ]]
    check_exit_zero "$pkg release artifact exists" "$?"
done
for pkg in svc-auth svc-gateway svc-worker svc-scheduler; do
    [[ -f "$(artifact_path "$pkg")" ]]
    check_exit_zero "$pkg release artifact exists" "$?"
done

test_all_rc=0
test_all=$(./forge test --all 2>&1) || test_all_rc=$?
check_exit_zero "test --all exits 0" "$test_all_rc"
check_contains "test --all succeeds" "$test_all" "All tests passed"

# K2. Cache still works (content-based)
cached_out=$(./forge build --all 2>&1)
check_contains "cached build shows Up to date" "$cached_out" "Up to date"
check_hash_file_format "libbase release hash stamp format" "/app/.forge_cache/libbase-release.hash"
check_hash_file_format "svc-auth release hash stamp format" "/app/.forge_cache/svc-auth-release.hash"

# K3. Touch doesn't trigger rebuild
touch_mtime_before=$(file_mtime "$(artifact_path libbase)")
touch_hash_before=$(cat /app/.forge_cache/libbase-release.hash 2>/dev/null || true)
touch packages/libbase/src/base.c
touch_out=$(./forge build --changed 2>&1)
check_contains "touch doesn't trigger rebuild" "$touch_out" "Everything up to date"
check_mtime_unchanged "touch does not update libbase artifact" "$(artifact_path libbase)" "$touch_mtime_before"
touch_hash_after=$(cat /app/.forge_cache/libbase-release.hash 2>/dev/null || true)
check_eq "touch does not rewrite libbase hash stamp" "$touch_hash_before" "$touch_hash_after"

# K4. Content change triggers rebuild
declare -A before_base_change
for pkg in libbase libcrypto libnet libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    before_base_change[$pkg]=$(file_mtime "$(artifact_path "$pkg")")
done
sleep 1
echo "/* k4 test */" >> packages/libbase/src/base.c
change_rc=0
change_out=$(./forge build --changed 2>&1) || change_rc=$?
check_exit_zero "content change --changed exits 0" "$change_rc"
for pkg in libbase libcrypto libnet libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    check_contains "content change rebuilds $pkg" "$change_out" "$pkg"
    check_mtime_increased "content change updates $pkg artifact" "$(artifact_path "$pkg")" "${before_base_change[$pkg]}"
done
sed -i '/\/\* k4 test \*\//d' packages/libbase/src/base.c

# K5. Cache status
./forge build --all > /dev/null 2>&1
status=$(./forge cache status 2>&1)
check_contains "cache status works" "$status" "cached"
cached_count=$(echo "$status" | grep -c "cached" || true)
check_eq "cache status shows 8 cached packages" "8" "$cached_count"

./forge build --all --profile debug > /dev/null 2>&1
status_debug=$(./forge cache status --profile debug 2>&1)
check_contains "cache status --profile debug labels profile" "$status_debug" "debug"
debug_release_rows=$(echo "$status_debug" | grep -c "^[a-z].*release" || true)
check_eq "cache status --profile debug excludes release rows" "0" "$debug_release_rows"

# K6. Impact analysis
impact=$(./forge impact libbase 2>&1)
check_contains "impact analysis works" "$impact" "svc-auth"
impact_crypto=$(./forge impact libcrypto 2>&1)
for pkg in libcrypto libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    check_contains "impact libcrypto includes $pkg" "$impact_crypto" "$pkg"
done
check_not_contains "impact libcrypto excludes libbase" "$impact_crypto" "libbase"
check_not_contains "impact libcrypto excludes libnet" "$impact_crypto" "libnet"

# K7. Dependency path
path=$(./forge deps --why svc-auth libbase 2>&1)
check_contains "dep path works" "$path" "->"
self_path=$(./forge deps --why libbase libbase 2>&1)
self_path_line=$(echo "$self_path" | grep "^[a-z]" | head -1)
check_eq "self dep path outputs package only" "libbase" "$self_path_line"
check_not_contains "self dep path has no arrow" "$self_path" "->"

# K8. List
list_out=$(./forge list 2>&1)
check_contains "list shows svc-scheduler" "$list_out" "svc-scheduler"

# K9. Graph
graph=$(./forge graph 2>&1)
check_contains "graph works" "$graph" "digraph"

# ======================================================================
echo ""
echo "=== RESULTS ==="
echo "Passed: $PASSED / $TOTAL"
echo "Failed: $FAILED / $TOTAL"

if [[ $FAILED -gt 0 ]]; then
    echo "SOME TESTS FAILED"
    # Compute score
    score="0.0"
else
    score="1.0"
fi

echo "$score" > /logs/verifier/reward.txt
echo "Score: $score"
