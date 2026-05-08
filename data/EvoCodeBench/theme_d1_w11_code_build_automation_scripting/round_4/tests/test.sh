#!/bin/bash
# Round 4 Verifier Test
# Validates selective rebuild, impact analysis, and dependency path queries.
# Also re-validates all Round 1, Round 2, and Round 3 functionality.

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
    if (( after > before )); then
        log_result "PASS" "$desc"
    else
        log_result "FAIL" "$desc -- expected $file mtime to increase (before=$before after=$after)"
    fi
}

check_mtime_unchanged() {
    local desc="$1" file="$2" before="$3"
    local after
    after=$(file_mtime "$file")
    if [[ "$after" == "$before" ]]; then
        log_result "PASS" "$desc"
    else
        log_result "FAIL" "$desc -- expected $file mtime unchanged (before=$before after=$after)"
    fi
}

mkdir -p /logs/verifier

echo "==============================================="
echo "  Round 4 Verifier: Selective Rebuild & Impact"
echo "==============================================="
echo ""

cd /app

# ==================================================================
# SECTION A: Round 1 regression tests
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
# SECTION B: Round 2 regression tests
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
# SECTION C: Round 3 regression (cache & clean fixes)
# ==================================================================
echo ""
echo "==========================================="
echo "  Round 3 Regression"
echo "==========================================="

echo ""
echo "--- [R3 regression] Manifest changes trigger rebuild ---"
./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

cached_out=$(./forge build --package libbase 2>&1)
check_contains "cached build shows Up to date" "$cached_out" "Up to date"

sleep 1
touch packages/libbase/package.forge
rebuild_out=$(./forge build --package libbase 2>&1)
check_contains "manifest touch triggers libbase rebuild" "$rebuild_out" "Building"

echo ""
echo "--- [R3 regression] Profile-scoped clean ---"
./forge clean --all > /dev/null 2>&1
./forge build --all --profile debug > /dev/null 2>&1
./forge build --all --profile release > /dev/null 2>&1

./forge clean --all --profile debug > /dev/null 2>&1

if [[ ! -f "packages/libbase/build/debug/libbase.a" ]]; then
    log_result "PASS" "debug artifact removed by clean --profile debug"
else
    log_result "FAIL" "debug artifact should be removed by clean --profile debug"
fi

if [[ -f "packages/libbase/build/release/libbase.a" ]]; then
    log_result "PASS" "release artifact survives clean --profile debug"
else
    log_result "FAIL" "release artifact should survive clean --profile debug"
fi

echo ""
echo "--- [R3 regression] Single-package clean invalidates cache ---"
./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

./forge clean --package libcrypto > /dev/null 2>&1
rebuild_check=$(./forge build --package libcrypto 2>&1)
check_contains "libcrypto rebuilds after clean --package" "$rebuild_check" "Building"

# ==================================================================
# SECTION D: Round 4 New Features
# ==================================================================
echo ""
echo "==========================================="
echo "  Round 4 New Features"
echo "==========================================="

# ------------------------------------------------------------------
# D1. Impact Analysis
# ------------------------------------------------------------------
echo ""
echo "--- Impact Analysis ---"

# Impact of libbase: should include all 8 packages
impact_base=$(./forge impact libbase 2>&1)
for pkg in libbase libcrypto libnet libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    check_contains "impact libbase includes $pkg" "$impact_base" "$pkg"
done
impact_base_lines=$(echo "$impact_base" | grep -c "^[a-z]" || true)
if [[ "$impact_base_lines" -eq 8 ]]; then
    log_result "PASS" "impact libbase outputs exactly 8 packages"
else
    log_result "FAIL" "impact libbase should output exactly 8 packages (got $impact_base_lines)"
fi

# Impact of libnet: should include libnet + svc-gateway, svc-worker, svc-scheduler
impact_net=$(./forge impact libnet 2>&1)
check_contains "impact libnet includes libnet" "$impact_net" "libnet"
check_contains "impact libnet includes svc-gateway" "$impact_net" "svc-gateway"
check_contains "impact libnet includes svc-worker" "$impact_net" "svc-worker"
check_contains "impact libnet includes svc-scheduler" "$impact_net" "svc-scheduler"
check_not_contains "impact libnet excludes libbase" "$impact_net" "libbase"
check_not_contains "impact libnet excludes libcrypto" "$impact_net" "libcrypto"
impact_net_first=$(echo "$impact_net" | grep "^[a-z]" | head -1)
if [[ "$impact_net_first" == "libnet" ]]; then
    log_result "PASS" "impact libnet starts with queried package"
else
    log_result "FAIL" "impact libnet should start with libnet (got '$impact_net_first')"
fi

# Impact of svc-auth: only itself (leaf node)
impact_auth=$(./forge impact svc-auth 2>&1)
check_contains "impact svc-auth includes itself" "$impact_auth" "svc-auth"
# Should not include other services
impact_auth_lines=$(echo "$impact_auth" | grep -c "^[a-z]" || true)
if [[ "$impact_auth_lines" -eq 1 ]]; then
    log_result "PASS" "impact svc-auth is just 1 package"
else
    log_result "FAIL" "impact svc-auth should be just 1 package (got $impact_auth_lines)"
fi

# Impact of libcrypto: libcrypto + libstore + all services that depend on either
impact_crypto=$(./forge impact libcrypto 2>&1)
for pkg in libcrypto libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    check_contains "impact libcrypto includes $pkg" "$impact_crypto" "$pkg"
done
check_not_contains "impact libcrypto excludes libbase" "$impact_crypto" "libbase"
check_not_contains "impact libcrypto excludes libnet" "$impact_crypto" "libnet"
impact_crypto_lines=$(echo "$impact_crypto" | grep -c "^[a-z]" || true)
if [[ "$impact_crypto_lines" -eq 6 ]]; then
    log_result "PASS" "impact libcrypto outputs exactly 6 packages"
else
    log_result "FAIL" "impact libcrypto should output exactly 6 packages (got $impact_crypto_lines)"
fi

# Verify topological order: in impact output, deps come before dependents
impact_base_ordered=$(./forge impact libbase 2>&1)
libbase_line=$(echo "$impact_base_ordered" | grep -n "^libbase$" | head -1 | cut -d: -f1)
svc_auth_line=$(echo "$impact_base_ordered" | grep -n "^svc-auth$" | head -1 | cut -d: -f1)
if [[ -n "$libbase_line" ]] && [[ -n "$svc_auth_line" ]] && [[ "$libbase_line" -lt "$svc_auth_line" ]]; then
    log_result "PASS" "impact output: libbase before svc-auth"
else
    log_result "FAIL" "impact output should have libbase before svc-auth"
fi

# ------------------------------------------------------------------
# D2. Dependency Path Query
# ------------------------------------------------------------------
echo ""
echo "--- Dependency Path Query ---"

# svc-auth -> libbase (should find path through libcrypto or libstore)
path1=$(./forge deps --why svc-auth libbase 2>&1)
check_contains "path svc-auth->libbase has svc-auth" "$path1" "svc-auth"
check_contains "path svc-auth->libbase has libbase" "$path1" "libbase"
check_contains "path svc-auth->libbase has arrow" "$path1" " -> "

# svc-scheduler -> libcrypto (direct dep)
path2=$(./forge deps --why svc-scheduler libcrypto 2>&1)
check_contains "path svc-scheduler->libcrypto has arrow" "$path2" " -> "
check_contains "path svc-scheduler->libcrypto starts with svc-scheduler" "$path2" "svc-scheduler"
check_contains "path svc-scheduler->libcrypto ends with libcrypto" "$path2" "libcrypto"

# No path: libbase -> svc-auth
path3=$(./forge deps --why libbase svc-auth 2>&1)
check_contains "no path libbase->svc-auth" "$path3" "No dependency path"

# No path: svc-worker -> svc-auth (siblings, no dep)
path4=$(./forge deps --why svc-worker svc-auth 2>&1)
check_contains "no path svc-worker->svc-auth" "$path4" "No dependency path"

# Self path
path5=$(./forge deps --why libbase libbase 2>&1)
path5_line=$(echo "$path5" | grep "^[a-z]" | head -1)
if [[ "$path5_line" == "libbase" ]]; then
    log_result "PASS" "self path libbase->libbase is package name only"
else
    log_result "FAIL" "self path libbase->libbase should output only libbase (got '$path5')"
fi
check_not_contains "self path has no arrow" "$path5" " -> "

# Path length check: svc-auth -> libbase should be exactly 3 segments
arrow_count=$(echo "$path1" | grep -o " -> " | wc -l)
if [[ "$arrow_count" -eq 2 ]]; then
    log_result "PASS" "path svc-auth->libbase has 2 arrows (3 nodes)"
else
    log_result "FAIL" "path svc-auth->libbase should have 2 arrows (got $arrow_count)"
fi

# ------------------------------------------------------------------
# D3. Selective Rebuild (--changed)
# ------------------------------------------------------------------
echo ""
echo "--- Selective Rebuild ---"

./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

# D3a. No changes -> everything up to date
changed_uptodate_exit=0
changed_uptodate=$(./forge build --changed 2>&1) || changed_uptodate_exit=$?
if [[ $changed_uptodate_exit -eq 0 ]]; then
    log_result "PASS" "--changed with no changes exits 0"
else
    log_result "FAIL" "--changed with no changes should exit 0 (exit=$changed_uptodate_exit)"
fi
check_contains "--changed with no changes" "$changed_uptodate" "Everything up to date"

# D3b. Touch libbase source -> rebuild libbase + all dependents
declare -A before_base
for pkg in libbase libcrypto libnet libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    before_base[$pkg]=$(file_mtime "$(artifact_path "$pkg")")
done
sleep 1
touch packages/libbase/src/base.c
changed_base_exit=0
changed_base=$(./forge build --changed 2>&1) || changed_base_exit=$?
if [[ $changed_base_exit -eq 0 ]]; then
    log_result "PASS" "--changed after libbase touch exits 0"
else
    log_result "FAIL" "--changed after libbase touch should exit 0 (exit=$changed_base_exit)"
fi
for pkg in libbase libcrypto libnet libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    check_contains "--changed after libbase touch rebuilds $pkg" "$changed_base" "$pkg"
    check_mtime_increased "--changed after libbase touch updates $pkg artifact" "$(artifact_path "$pkg")" "${before_base[$pkg]}"
done

# D3c. After rebuild, no more changes
changed_after_exit=0
changed_after=$(./forge build --changed 2>&1) || changed_after_exit=$?
if [[ $changed_after_exit -eq 0 ]]; then
    log_result "PASS" "--changed after rebuild exits 0"
else
    log_result "FAIL" "--changed after rebuild should exit 0 (exit=$changed_after_exit)"
fi
check_contains "--changed after rebuild shows up to date" "$changed_after" "Everything up to date"

# D3d. Touch only svc-auth source -> only svc-auth rebuilds (leaf node)
./forge build --all > /dev/null 2>&1
declare -A before_auth
for pkg in libbase libcrypto libnet libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    before_auth[$pkg]=$(file_mtime "$(artifact_path "$pkg")")
done
sleep 1
touch packages/svc-auth/src/main.c
changed_auth_exit=0
changed_auth=$(./forge build --changed 2>&1) || changed_auth_exit=$?
if [[ $changed_auth_exit -eq 0 ]]; then
    log_result "PASS" "--changed after svc-auth touch exits 0"
else
    log_result "FAIL" "--changed after svc-auth touch should exit 0 (exit=$changed_auth_exit)"
fi
check_contains "--changed after svc-auth touch rebuilds svc-auth" "$changed_auth" "svc-auth"
check_mtime_increased "--changed after svc-auth touch updates svc-auth artifact" "$(artifact_path svc-auth)" "${before_auth[svc-auth]}"
for pkg in libbase libcrypto libnet libstore svc-gateway svc-worker svc-scheduler; do
    check_mtime_unchanged "--changed after svc-auth touch skips $pkg artifact" "$(artifact_path "$pkg")" "${before_auth[$pkg]}"
done

# D3e. Touch libnet source -> rebuild libnet + svc-gateway, svc-worker, svc-scheduler
./forge build --all > /dev/null 2>&1
declare -A before_net
for pkg in libbase libcrypto libnet libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    before_net[$pkg]=$(file_mtime "$(artifact_path "$pkg")")
done
sleep 1
touch packages/libnet/src/net.c
changed_net_exit=0
changed_net=$(./forge build --changed 2>&1) || changed_net_exit=$?
if [[ $changed_net_exit -eq 0 ]]; then
    log_result "PASS" "--changed after libnet touch exits 0"
else
    log_result "FAIL" "--changed after libnet touch should exit 0 (exit=$changed_net_exit)"
fi
for pkg in libnet svc-gateway svc-worker svc-scheduler; do
    check_contains "--changed after libnet touch rebuilds $pkg" "$changed_net" "$pkg"
    check_mtime_increased "--changed after libnet touch updates $pkg artifact" "$(artifact_path "$pkg")" "${before_net[$pkg]}"
done
for pkg in libbase libcrypto libstore svc-auth; do
    check_mtime_unchanged "--changed after libnet touch skips $pkg artifact" "$(artifact_path "$pkg")" "${before_net[$pkg]}"
done

# D3f. --changed works with --profile
./forge clean --all > /dev/null 2>&1
./forge build --all --profile debug > /dev/null 2>&1
./forge build --all --profile release > /dev/null 2>&1
declare -A before_debug
for pkg in libcrypto libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    before_debug[$pkg]=$(file_mtime "$(artifact_path "$pkg" debug)")
done
release_crypto_before=$(file_mtime "$(artifact_path libcrypto release)")
sleep 1
touch packages/libcrypto/src/crypto.c
changed_debug_exit=0
changed_debug=$(./forge build --changed --profile debug 2>&1) || changed_debug_exit=$?
if [[ $changed_debug_exit -eq 0 ]]; then
    log_result "PASS" "--changed --profile debug exits 0"
else
    log_result "FAIL" "--changed --profile debug should exit 0 (exit=$changed_debug_exit)"
fi
for pkg in libcrypto libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    check_contains "--changed --profile debug rebuilds $pkg" "$changed_debug" "$pkg"
    check_mtime_increased "--changed --profile debug updates $pkg debug artifact" "$(artifact_path "$pkg" debug)" "${before_debug[$pkg]}"
done
check_mtime_unchanged "--changed --profile debug does not rebuild release libcrypto artifact" "$(artifact_path libcrypto release)" "$release_crypto_before"

# D3g. --changed works with -j
./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1
sleep 1
touch packages/libbase/src/base.c
changed_par_exit=0
changed_parallel=$(./forge build --changed -j 2 2>&1) || changed_par_exit=$?
if [[ $changed_par_exit -eq 0 ]]; then
    log_result "PASS" "--changed -j 2 succeeds"
else
    log_result "FAIL" "--changed -j 2 fails (exit=$changed_par_exit)"
fi
for pkg in libbase libcrypto libnet libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    check_contains "--changed -j 2 after libbase touch rebuilds $pkg" "$changed_parallel" "$pkg"
done

# D3h. --changed detects manifest changes too (R3 regression check)
./forge build --all > /dev/null 2>&1
declare -A before_manifest
for pkg in libbase libcrypto libnet libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    before_manifest[$pkg]=$(file_mtime "$(artifact_path "$pkg")")
done
sleep 1
touch packages/libstore/package.forge
changed_manifest_exit=0
changed_manifest=$(./forge build --changed 2>&1) || changed_manifest_exit=$?
if [[ $changed_manifest_exit -eq 0 ]]; then
    log_result "PASS" "--changed after manifest touch exits 0"
else
    log_result "FAIL" "--changed after manifest touch should exit 0 (exit=$changed_manifest_exit)"
fi
for pkg in libstore svc-auth svc-worker svc-scheduler; do
    check_contains "--changed after libstore manifest touch rebuilds $pkg" "$changed_manifest" "$pkg"
    check_mtime_increased "--changed after libstore manifest touch updates $pkg artifact" "$(artifact_path "$pkg")" "${before_manifest[$pkg]}"
done
for pkg in libbase libcrypto libnet svc-gateway; do
    check_mtime_unchanged "--changed after libstore manifest touch skips $pkg artifact" "$(artifact_path "$pkg")" "${before_manifest[$pkg]}"
done

# ------------------------------------------------------------------
# D4. CLI Help Update
# ------------------------------------------------------------------
echo ""
echo "--- CLI Help Update ---"
help_out=$(./forge 2>&1) || true
check_contains "help shows --changed" "$help_out" "--changed"
check_contains "help shows impact command" "$help_out" "impact"
check_contains "help shows --why" "$help_out" "--why"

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
