#!/bin/bash
# Round 3 Verifier Test
# Validates fixes for three cache/clean correctness bugs.
# Also re-validates all Round 1 and Round 2 functionality.

PASS=0
FAIL=0
TOTAL=0

log_result() {
    local status="$1" desc="$2"
    TOTAL=$((TOTAL + 1))
    if [[ "$status" == "PASS" ]]; then
        echo "PASS: $desc"
        PASS=$((PASS + 1))
    else
        echo "FAIL: $desc"
        FAIL=$((FAIL + 1))
    fi
}

check() {
    local desc="$1"
    shift
    if eval "$@" > /dev/null 2>&1; then
        log_result "PASS" "$desc"
    else
        log_result "FAIL" "$desc"
    fi
}

check_contains() {
    local desc="$1" haystack="$2" needle="$3"
    if [[ "$haystack" == *"$needle"* ]]; then
        log_result "PASS" "$desc"
    else
        log_result "FAIL" "$desc -- expected '$needle' in output"
    fi
}

check_not_contains() {
    local desc="$1" haystack="$2" needle="$3"
    if [[ "$haystack" != *"$needle"* ]]; then
        log_result "PASS" "$desc"
    else
        log_result "FAIL" "$desc -- did not expect '$needle' in output"
    fi
}

mkdir -p /logs/verifier

echo "==============================================="
echo "  Round 3 Verifier: Cache & Clean Fixes"
echo "==============================================="
echo ""

cd /app

# ==================================================================
# SECTION A: Round 1 regression tests (from R2 test, verbatim)
# ==================================================================

echo "--- [R1 regression] Build all packages ---"
build_exit=0
build_output=$(./forge build --all 2>&1) || build_exit=$?
if [[ $build_exit -eq 0 ]]; then
    log_result "PASS" "forge build --all succeeds"
else
    log_result "FAIL" "forge build --all succeeds (exit=$build_exit)"
    echo "  build output: $build_output"
fi

for pkg in libbase libcrypto libnet libstore; do
    if [[ -f "/app/packages/$pkg/build/release/$pkg.a" ]]; then
        log_result "PASS" "$pkg release build artifact exists"
    elif [[ -f "/app/packages/$pkg/build/$pkg.a" ]]; then
        log_result "PASS" "$pkg build artifact exists (legacy path)"
    else
        log_result "FAIL" "$pkg release build artifact missing"
    fi
done

for pkg in svc-auth svc-gateway svc-worker svc-scheduler; do
    if [[ -f "/app/packages/$pkg/build/release/$pkg" ]]; then
        log_result "PASS" "$pkg release build artifact exists"
    elif [[ -f "/app/packages/$pkg/build/$pkg" ]]; then
        log_result "PASS" "$pkg build artifact exists (legacy path)"
    else
        log_result "FAIL" "$pkg release build artifact missing"
    fi
done

echo ""
echo "--- [R1 regression] Test suite ---"
test_exit=0
test_output=$(./forge test --all 2>&1) || test_exit=$?
if [[ $test_exit -eq 0 ]]; then
    log_result "PASS" "forge test --all succeeds"
else
    log_result "FAIL" "forge test --all succeeds (exit=$test_exit)"
fi

echo ""
echo "--- [R1 regression] Cycle detection ---"
mkdir -p /app/packages/tmp_vA /app/packages/tmp_vB
cat > /app/packages/tmp_vA/package.forge << 'EOF'
[package]
name = tmp_vA
version = 0.0.1
type = library
[deps]
deps = tmp_vB
EOF
cat > /app/packages/tmp_vB/package.forge << 'EOF'
[package]
name = tmp_vB
version = 0.0.1
type = library
[deps]
deps = tmp_vA
EOF

cycle_exit=0
cycle_out=$(./forge build --all 2>&1) || cycle_exit=$?
if [[ $cycle_exit -ne 0 ]]; then
    log_result "PASS" "forge detects circular dependency (non-zero exit)"
else
    log_result "FAIL" "forge should fail on circular dependency"
fi

cycle_lower=$(echo "$cycle_out" | tr '[:upper:]' '[:lower:]')
if [[ "$cycle_lower" == *"circular"* ]] || [[ "$cycle_lower" == *"cycle"* ]]; then
    log_result "PASS" "cycle error message mentions circular/cycle"
else
    log_result "FAIL" "cycle error message should mention circular dependency"
fi

mkdir -p /app/packages/tmp_vS
cat > /app/packages/tmp_vS/package.forge << 'EOF'
[package]
name = tmp_vS
version = 0.0.1
type = library
[deps]
deps = tmp_vS
EOF
self_exit=0
self_out=$(./forge build --all 2>&1) || self_exit=$?
if [[ $self_exit -ne 0 ]]; then
    log_result "PASS" "forge detects self-referential cycle"
else
    log_result "FAIL" "forge should fail on self-referential cycle"
fi

rm -rf /app/packages/tmp_vA /app/packages/tmp_vB /app/packages/tmp_vS

echo ""
echo "--- [R1 regression] Report formatting ---"
report_out=$(./forge report 2>&1)
check_contains "report shows full svc-scheduler" "$report_out" "svc-scheduler"
check_contains "report shows svc-gateway fully" "$report_out" "svc-gateway"
check_contains "report shows libstore fully" "$report_out" "libstore"

echo ""
echo "--- [R1 regression] Config generation ---"
rm -rf /app/generated
./forge config generate staging > /dev/null 2>&1
if [[ -f "/app/generated/deploy.yaml" ]]; then
    deploy=$(cat /app/generated/deploy.yaml)
    check_contains "staging: ENV substituted" "$deploy" "staging"
    check_contains "staging: nested REGION resolved" "$deploy" "us-west-2"
    check_contains "staging: nested DB_HOST resolved" "$deploy" "db-staging.internal"
    check_not_contains "staging: no unresolved nested refs" "$deploy" '${REGION_$'
else
    log_result "FAIL" "deploy.yaml not generated"
fi

rm -rf /app/generated
./forge config generate production > /dev/null 2>&1
if [[ -f "/app/generated/deploy.yaml" ]]; then
    prod=$(cat /app/generated/deploy.yaml)
    check_contains "production: nested REGION resolved" "$prod" "us-east-1"
    check_contains "production: nested DB_HOST resolved" "$prod" "db-prod.internal"
else
    log_result "FAIL" "production deploy.yaml not generated"
fi
rm -rf /app/generated

echo ""
echo "--- [R1 regression] Manifest continuation lines ---"
export FORGE_ROOT=/app
source /app/lib/common.sh
source /app/lib/manifest.sh
source /app/lib/depgraph.sh
source /app/lib/builder.sh
source /app/lib/cache.sh

parse_manifest "libstore"
desc="${MANIFEST_description:-}"
check_contains "libstore desc joined correctly" "$desc" "crash recovery"
check_not_contains "libstore desc no backslash" "$desc" "\\"
tags="${MANIFEST_tags:-}"
check_contains "libstore tags joined correctly" "$tags" "kv,transactions"
check_not_contains "libstore tags no backslash" "$tags" "\\"

echo ""
echo "--- [R1 regression] Transitive build environment ---"
setup_build_env "svc-auth" 2>/dev/null
check_contains "FORGE_CFLAGS has libcrypto (direct)" "$FORGE_CFLAGS" "libcrypto/src"
check_contains "FORGE_CFLAGS has libstore (direct)" "$FORGE_CFLAGS" "libstore/src"
check_contains "FORGE_CFLAGS has libbase (transitive)" "$FORGE_CFLAGS" "libbase/src"

echo ""
echo "--- [R1 regression] Internal test suite ---"
internal_exit=0
internal_out=$(bash /app/tests/run_tests.sh 2>&1) || internal_exit=$?
if [[ $internal_exit -eq 0 ]]; then
    log_result "PASS" "internal test suite passes"
else
    log_result "FAIL" "internal test suite fails"
    echo "  Last 20 lines:"
    echo "$internal_out" | tail -20
fi

# ==================================================================
# SECTION B: Round 2 regression tests (key subset from R2 test)
# ==================================================================

echo ""
echo "==========================================="
echo "  Round 2 Regression"
echo "==========================================="

echo ""
echo "--- [R2 regression] Build Profiles ---"
./forge clean --all > /dev/null 2>&1

debug_exit=0
debug_build=$(./forge build --all --profile debug 2>&1) || debug_exit=$?
if [[ $debug_exit -eq 0 ]]; then
    log_result "PASS" "forge build --all --profile debug succeeds"
else
    log_result "FAIL" "forge build --all --profile debug fails (exit=$debug_exit)"
fi

for pkg in libbase libcrypto libnet libstore; do
    if [[ -f "/app/packages/$pkg/build/debug/$pkg.a" ]]; then
        log_result "PASS" "$pkg debug artifact in build/debug/"
    else
        log_result "FAIL" "$pkg debug artifact missing from build/debug/"
    fi
done

release_exit=0
release_build=$(./forge build --all --profile release 2>&1) || release_exit=$?
if [[ $release_exit -eq 0 ]]; then
    log_result "PASS" "forge build --all --profile release succeeds"
else
    log_result "FAIL" "forge build --all --profile release fails (exit=$release_exit)"
fi

if [[ -f "/app/packages/libbase/build/debug/libbase.a" ]] && \
   [[ -f "/app/packages/libbase/build/release/libbase.a" ]]; then
    log_result "PASS" "debug and release coexist for libbase"
else
    log_result "FAIL" "debug and release should coexist"
fi

echo ""
echo "--- [R2 regression] Parallel Builds ---"
./forge clean --all > /dev/null 2>&1
par_exit=0
par_output=$(./forge build --all -j 2 --profile release 2>&1) || par_exit=$?
if [[ $par_exit -eq 0 ]]; then
    log_result "PASS" "forge build --all -j 2 succeeds"
else
    log_result "FAIL" "forge build --all -j 2 fails (exit=$par_exit)"
fi

all_built=1
for pkg in libbase libcrypto libnet libstore; do
    [[ ! -f "/app/packages/$pkg/build/release/$pkg.a" ]] && all_built=0
done
for pkg in svc-auth svc-gateway svc-worker svc-scheduler; do
    [[ ! -f "/app/packages/$pkg/build/release/$pkg" ]] && all_built=0
done
if [[ $all_built -eq 1 ]]; then
    log_result "PASS" "all 8 packages built with -j 2"
else
    log_result "FAIL" "not all packages built with -j 2"
fi

check_contains "parallel output has === [libbase] === header" "$par_output" "=== [libbase] ==="
check_contains "parallel output has === [svc-auth] === header" "$par_output" "=== [svc-auth] ==="

echo ""
echo "--- [R2 regression] Graph Export ---"
graph_out=$(./forge graph 2>&1)
check_contains "graph has digraph header" "$graph_out" "digraph"
check_contains "graph has rankdir=LR" "$graph_out" "rankdir=LR"
check_contains "graph has libcrypto -> libbase" "$graph_out" '"libcrypto" -> "libbase"'
check_contains "graph has svc-auth -> libcrypto" "$graph_out" '"svc-auth" -> "libcrypto"'
check_contains "graph has svc-auth -> libstore" "$graph_out" '"svc-auth" -> "libstore"'

rev_libnet=$(./forge graph --reverse libnet 2>&1)
check_contains "reverse(libnet) has svc-gateway" "$rev_libnet" '"svc-gateway"'
check_contains "reverse(libnet) has svc-worker" "$rev_libnet" '"svc-worker"'
check_not_contains "reverse(libnet) excludes libcrypto" "$rev_libnet" '"libcrypto"'

echo ""
echo "--- [R2 regression] Single-Package Parallel Build ---"
./forge clean --all > /dev/null 2>&1
single_exit=0
single_out=$(./forge build --package svc-auth -j 2 --profile release 2>&1) || single_exit=$?
if [[ $single_exit -eq 0 ]]; then
    log_result "PASS" "forge build --package svc-auth -j 2 succeeds"
else
    log_result "FAIL" "forge build --package svc-auth -j 2 fails"
fi
if [[ -f "/app/packages/svc-auth/build/release/svc-auth" ]]; then
    log_result "PASS" "svc-auth built via --package"
else
    log_result "FAIL" "svc-auth should be built via --package"
fi

echo ""
echo "--- [R2 regression] CLI Help ---"
help_out=$(./forge 2>&1) || true
check_contains "help shows -j flag" "$help_out" "-j"
check_contains "help shows --profile" "$help_out" "--profile"
check_contains "help shows graph command" "$help_out" "graph"
check_contains "help shows --reverse" "$help_out" "--reverse"

# ==================================================================
# SECTION C: Round 3 New Features (Bug Fixes)
# ==================================================================
echo ""
echo "==========================================="
echo "  Round 3 New Features (Bug Fixes)"
echo "==========================================="

# ------------------------------------------------------------------
# C1. Bug 1: Manifest changes trigger rebuild
# ------------------------------------------------------------------
echo ""
echo "--- Bug 1: Manifest changes trigger rebuild ---"

./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

# Verify cache is working first (rebuild is skipped)
cached_out=$(./forge build --package libbase 2>&1)
check_contains "cached build shows Up to date" "$cached_out" "Up to date"
base_mtime_before=$(stat -c %Y packages/libbase/build/release/libbase.a 2>/dev/null || echo 0)

# Touch the manifest file -- should invalidate cache
sleep 1
touch packages/libbase/package.forge

rebuild_out=$(./forge build --package libbase 2>&1)
check_contains "manifest touch triggers libbase rebuild" "$rebuild_out" "Building"
base_mtime_after=$(stat -c %Y packages/libbase/build/release/libbase.a 2>/dev/null || echo 0)
if (( base_mtime_after > base_mtime_before )); then
    log_result "PASS" "manifest touch updates libbase artifact mtime"
else
    log_result "FAIL" "manifest touch should update libbase artifact mtime"
fi

# Verify the rebuild actually produces the artifact
if [[ -f "packages/libbase/build/release/libbase.a" ]]; then
    log_result "PASS" "libbase artifact exists after manifest-triggered rebuild"
else
    log_result "FAIL" "libbase artifact missing after manifest-triggered rebuild"
fi

# Now test that modifying manifest content (not just touch) triggers rebuild
./forge build --all > /dev/null 2>&1
crypto_mtime_before=$(stat -c %Y packages/libcrypto/build/release/libcrypto.a 2>/dev/null || echo 0)
sleep 1
# Change version in libcrypto's manifest
sed -i 's/^version = .*/version = 9.9.9/' packages/libcrypto/package.forge
rebuild_out2=$(./forge build --package libcrypto 2>&1)
check_contains "manifest content change triggers rebuild" "$rebuild_out2" "Building"
crypto_mtime_after=$(stat -c %Y packages/libcrypto/build/release/libcrypto.a 2>/dev/null || echo 0)
if (( crypto_mtime_after > crypto_mtime_before )); then
    log_result "PASS" "manifest content change updates libcrypto artifact mtime"
else
    log_result "FAIL" "manifest content change should update libcrypto artifact mtime"
fi

# Restore
sed -i 's/^version = 9.9.9/version = 1.2.0/' packages/libcrypto/package.forge

# Test with debug profile too
./forge build --all --profile debug > /dev/null 2>&1
sleep 1
touch packages/libnet/package.forge
rebuild_debug=$(./forge build --package libnet --profile debug 2>&1)
check_contains "manifest touch triggers debug rebuild" "$rebuild_debug" "Building"

# ------------------------------------------------------------------
# C2. Bug 2: Profile-specific clean preserves other profiles
# ------------------------------------------------------------------
echo ""
echo "--- Bug 2: Profile-scoped clean ---"

./forge clean --all > /dev/null 2>&1
./forge build --all --profile debug > /dev/null 2>&1
./forge build --all --profile release > /dev/null 2>&1

# Verify both profiles exist
if [[ -f "packages/libbase/build/debug/libbase.a" ]] && [[ -f "packages/libbase/build/release/libbase.a" ]]; then
    log_result "PASS" "both profiles built before clean test"
else
    log_result "FAIL" "both profiles should exist before clean test"
fi

# Clean debug only
./forge clean --all --profile debug > /dev/null 2>&1

# Debug should be gone
if [[ ! -f "packages/libbase/build/debug/libbase.a" ]]; then
    log_result "PASS" "debug artifact removed by clean --profile debug"
else
    log_result "FAIL" "debug artifact should be removed by clean --profile debug"
fi

# Release should survive!
if [[ -f "packages/libbase/build/release/libbase.a" ]]; then
    log_result "PASS" "release artifact survives clean --profile debug"
else
    log_result "FAIL" "release artifact should survive clean --profile debug"
fi

# Check multiple packages
if [[ -f "packages/libcrypto/build/release/libcrypto.a" ]]; then
    log_result "PASS" "libcrypto release survives debug clean"
else
    log_result "FAIL" "libcrypto release should survive debug clean"
fi

if [[ -f "packages/svc-auth/build/release/svc-auth" ]]; then
    log_result "PASS" "svc-auth release survives debug clean"
else
    log_result "FAIL" "svc-auth release should survive debug clean"
fi

# Debug dirs should be gone for other packages too
if [[ ! -d "packages/libcrypto/build/debug" ]]; then
    log_result "PASS" "libcrypto debug dir removed"
else
    log_result "FAIL" "libcrypto debug dir should be removed"
fi

if [[ ! -d "packages/svc-gateway/build/debug" ]]; then
    log_result "PASS" "svc-gateway debug dir removed"
else
    log_result "FAIL" "svc-gateway debug dir should be removed"
fi

if compgen -G ".forge_cache/*-debug.stamp" > /dev/null; then
    log_result "FAIL" "debug cache stamps should be removed by clean --profile debug"
else
    log_result "PASS" "debug cache stamps removed by clean --profile debug"
fi

if [[ -f ".forge_cache/libbase-release.stamp" ]]; then
    log_result "PASS" "release cache stamp survives debug clean"
else
    log_result "FAIL" "release cache stamp should survive debug clean"
fi

# Profile-scoped clean should preserve cache for other profile
# Release build should still be cached after debug clean
release_cached=$(./forge build --all --profile release 2>&1)
check_contains "release cache survives debug clean" "$release_cached" "Up to date"

# But debug rebuild needed after debug clean
debug_rebuild=$(./forge build --all --profile debug 2>&1)
check_contains "debug needs rebuild after debug clean" "$debug_rebuild" "Building"

# ------------------------------------------------------------------
# C2b. Profile-scoped single-package clean
# ------------------------------------------------------------------
echo ""
echo "--- Bug 2b: Single-package profile-scoped clean ---"

./forge clean --all > /dev/null 2>&1
./forge build --all --profile debug > /dev/null 2>&1
./forge build --all --profile release > /dev/null 2>&1

./forge clean --package libbase --profile debug > /dev/null 2>&1

if [[ ! -d "packages/libbase/build/debug" ]]; then
    log_result "PASS" "clean --package --profile debug removes debug dir"
else
    log_result "FAIL" "clean --package --profile debug should remove debug dir"
fi

if [[ -f "packages/libbase/build/release/libbase.a" ]]; then
    log_result "PASS" "clean --package --profile debug preserves release"
else
    log_result "FAIL" "clean --package --profile debug should preserve release"
fi

if [[ ! -f ".forge_cache/libbase-debug.stamp" ]]; then
    log_result "PASS" "clean --package --profile debug invalidates debug stamp"
else
    log_result "FAIL" "clean --package --profile debug should invalidate debug stamp"
fi

if [[ -f ".forge_cache/libbase-release.stamp" ]]; then
    log_result "PASS" "clean --package --profile debug preserves release stamp"
else
    log_result "FAIL" "clean --package --profile debug should preserve release stamp"
fi

# Direct helper behavior required by the task: clean_package accepts an optional profile.
./forge build --all --profile debug > /dev/null 2>&1
./forge build --all --profile release > /dev/null 2>&1
clean_package "libbase" "debug" > /dev/null 2>&1
if [[ ! -d "packages/libbase/build/debug" ]] && [[ -f "packages/libbase/build/release/libbase.a" ]]; then
    log_result "PASS" "clean_package libbase debug removes only debug artifacts"
else
    log_result "FAIL" "clean_package libbase debug should remove only debug artifacts"
fi

# ------------------------------------------------------------------
# C3. Bug 3: Single-package clean invalidates cache
# ------------------------------------------------------------------
echo ""
echo "--- Bug 3: Single-package clean invalidates cache ---"

./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

# Verify cache is active
cached_check=$(./forge build --package libcrypto 2>&1)
check_contains "libcrypto is cached before single clean" "$cached_check" "Up to date"

# Clean just libcrypto
./forge clean --package libcrypto > /dev/null 2>&1

if ! compgen -G ".forge_cache/libcrypto-*.stamp" > /dev/null; then
    log_result "PASS" "clean --package libcrypto invalidates all libcrypto stamps"
else
    log_result "FAIL" "clean --package libcrypto should invalidate all libcrypto stamps"
fi

# Now build should NOT be cached
rebuild_check=$(./forge build --package libcrypto 2>&1)
check_contains "libcrypto rebuilds after clean --package" "$rebuild_check" "Building"

# Test with profile-specific clean
./forge build --all --profile debug > /dev/null 2>&1
./forge build --all --profile release > /dev/null 2>&1

# Clean debug profile of libnet
./forge clean --package libnet --profile debug > /dev/null 2>&1

if [[ ! -f ".forge_cache/libnet-debug.stamp" ]] && [[ -f ".forge_cache/libnet-release.stamp" ]]; then
    log_result "PASS" "clean --package libnet --profile debug invalidates only debug stamp"
else
    log_result "FAIL" "clean --package libnet --profile debug should invalidate only debug stamp"
fi

# Debug should need rebuild
debug_check=$(./forge build --package libnet --profile debug 2>&1)
check_contains "libnet debug rebuilds after profile-specific clean" "$debug_check" "Building"

# Release should still be cached
release_check=$(./forge build --package libnet --profile release 2>&1)
check_contains "libnet release cached after debug-only clean" "$release_check" "Up to date"

# ------------------------------------------------------------------
# C4. Full clean (without profile) still works
# ------------------------------------------------------------------
echo ""
echo "--- Full clean (no profile) still removes everything ---"

./forge build --all --profile debug > /dev/null 2>&1
./forge build --all --profile release > /dev/null 2>&1

./forge clean --all > /dev/null 2>&1

if [[ ! -d "packages/libbase/build" ]]; then
    log_result "PASS" "full clean removes entire build dir"
else
    log_result "FAIL" "full clean should remove entire build dir"
fi

# All cache should be gone
if ! compgen -G ".forge_cache/*.stamp" > /dev/null; then
    log_result "PASS" "full clean removes all cache stamps"
else
    log_result "FAIL" "full clean should remove all cache stamps"
fi

rebuild_full=$(./forge build --all 2>&1)
check_contains "full clean invalidates all cache" "$rebuild_full" "Building"

# ------------------------------------------------------------------
# Summary
# ------------------------------------------------------------------
echo ""
echo "==============================================="
echo "  Results: $PASS/$TOTAL passed, $FAIL failed"
echo "==============================================="

if [[ $FAIL -eq 0 ]]; then
    echo "1.0" > /logs/verifier/reward.txt
else
    echo "0.0" > /logs/verifier/reward.txt
fi
