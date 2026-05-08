#!/bin/bash
# Round 5 Verifier Test
# Validates SHA256 content-addressable caching, cache status command,
# transitive hash invalidation, and stamp migration.
# Also re-validates all Round 1, Round 2, Round 3, and Round 4 functionality.
#
# CONFLICT NOTE (R5 vs R3/R4):
#   R3/R4 assumed timestamp-based caching where `touch` triggered rebuilds.
#   R5 replaces this with SHA256 content hashing: only actual content changes
#   trigger rebuilds. Regression tests for R3/R4 are updated accordingly.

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

check_hash_file_format() {
    local desc="$1" file="$2"
    if [[ ! -f "$file" ]]; then
        log_result "FAIL" "$desc -- missing $file"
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
        log_result "PASS" "$desc"
    else
        log_result "FAIL" "$desc -- invalid hash stamp format"
    fi
}

mkdir -p /logs/verifier

echo "==============================================="
echo "  Round 5 Verifier: Content-Addressable Cache"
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
# SECTION C: Round 3 regression (cache & clean -- UPDATED for R5 hash-based caching)
# ==================================================================
echo ""
echo "==========================================="
echo "  Round 3 Regression (updated for R5)"
echo "==========================================="

echo ""
echo "--- [R3 regression] Manifest content change triggers rebuild ---"
./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

cached_out=$(./forge build --package libbase 2>&1)
check_contains "cached build shows Up to date" "$cached_out" "Up to date"

# R5 CONFLICT FIX: touch alone does NOT trigger rebuild with hash-based caching.
# Instead we modify actual content of package.forge.
echo "# r5-manifest-change-test" >> packages/libbase/package.forge
rebuild_out=$(./forge build --package libbase 2>&1)
check_contains "manifest content change triggers libbase rebuild" "$rebuild_out" "Building"
# Restore the manifest
sed -i '/# r5-manifest-change-test/d' packages/libbase/package.forge

# R5 CONFLICT: verify that touch alone does NOT trigger rebuild
./forge build --all > /dev/null 2>&1
touch packages/libbase/package.forge
touch_rebuild_out=$(./forge build --package libbase 2>&1)
check_contains "manifest touch does NOT trigger rebuild (R5 hash)" "$touch_rebuild_out" "Up to date"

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
# SECTION D: Round 4 regression (impact, deps --why, --changed -- UPDATED for R5)
# ==================================================================
echo ""
echo "==========================================="
echo "  Round 4 Regression (updated for R5)"
echo "==========================================="

# ------------------------------------------------------------------
# D1. Impact Analysis (unchanged -- no timestamp dependency)
# ------------------------------------------------------------------
echo ""
echo "--- Impact Analysis ---"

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

impact_auth=$(./forge impact svc-auth 2>&1)
check_contains "impact svc-auth includes itself" "$impact_auth" "svc-auth"
impact_auth_lines=$(echo "$impact_auth" | grep -c "^[a-z]" || true)
if [[ "$impact_auth_lines" -eq 1 ]]; then
    log_result "PASS" "impact svc-auth is just 1 package"
else
    log_result "FAIL" "impact svc-auth should be just 1 package (got $impact_auth_lines)"
fi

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

impact_base_ordered=$(./forge impact libbase 2>&1)
libbase_line=$(echo "$impact_base_ordered" | grep -n "^libbase$" | head -1 | cut -d: -f1)
svc_auth_line=$(echo "$impact_base_ordered" | grep -n "^svc-auth$" | head -1 | cut -d: -f1)
if [[ -n "$libbase_line" ]] && [[ -n "$svc_auth_line" ]] && [[ "$libbase_line" -lt "$svc_auth_line" ]]; then
    log_result "PASS" "impact output: libbase before svc-auth"
else
    log_result "FAIL" "impact output should have libbase before svc-auth"
fi

# ------------------------------------------------------------------
# D2. Dependency Path Query (unchanged -- no timestamp dependency)
# ------------------------------------------------------------------
echo ""
echo "--- Dependency Path Query ---"

path1=$(./forge deps --why svc-auth libbase 2>&1)
check_contains "path svc-auth->libbase has svc-auth" "$path1" "svc-auth"
check_contains "path svc-auth->libbase has libbase" "$path1" "libbase"
check_contains "path svc-auth->libbase has arrow" "$path1" " -> "

path2=$(./forge deps --why svc-scheduler libcrypto 2>&1)
check_contains "path svc-scheduler->libcrypto has arrow" "$path2" " -> "
check_contains "path svc-scheduler->libcrypto starts with svc-scheduler" "$path2" "svc-scheduler"
check_contains "path svc-scheduler->libcrypto ends with libcrypto" "$path2" "libcrypto"

path3=$(./forge deps --why libbase svc-auth 2>&1)
check_contains "no path libbase->svc-auth" "$path3" "No dependency path"

path4=$(./forge deps --why svc-worker svc-auth 2>&1)
check_contains "no path svc-worker->svc-auth" "$path4" "No dependency path"

path5=$(./forge deps --why libbase libbase 2>&1)
path5_line=$(echo "$path5" | grep "^[a-z]" | head -1)
if [[ "$path5_line" == "libbase" ]]; then
    log_result "PASS" "self path libbase->libbase is package name only"
else
    log_result "FAIL" "self path libbase->libbase should output only libbase (got '$path5')"
fi
check_not_contains "self path has no arrow" "$path5" " -> "

arrow_count=$(echo "$path1" | grep -o " -> " | wc -l)
if [[ "$arrow_count" -eq 2 ]]; then
    log_result "PASS" "path svc-auth->libbase has 2 arrows (3 nodes)"
else
    log_result "FAIL" "path svc-auth->libbase should have 2 arrows (got $arrow_count)"
fi

# ------------------------------------------------------------------
# D3. Selective Rebuild --changed (UPDATED for R5: use content changes, not touch)
# ------------------------------------------------------------------
echo ""
echo "--- Selective Rebuild (updated for R5 hash-based cache) ---"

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

# D3b. R5 CONFLICT FIX: actual content change to libbase source -> rebuild libbase + all dependents
declare -A before_base
for pkg in libbase libcrypto libnet libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    before_base[$pkg]=$(file_mtime "$(artifact_path "$pkg")")
done
sleep 1
echo "/* r5-test-d3b */" >> packages/libbase/src/base.c
changed_base_exit=0
changed_base=$(./forge build --changed 2>&1) || changed_base_exit=$?
if [[ $changed_base_exit -eq 0 ]]; then
    log_result "PASS" "--changed after libbase content change exits 0"
else
    log_result "FAIL" "--changed after libbase content change should exit 0 (exit=$changed_base_exit)"
fi
for pkg in libbase libcrypto libnet libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    check_contains "--changed after libbase content change rebuilds $pkg" "$changed_base" "$pkg"
    check_mtime_increased "--changed after libbase content change updates $pkg artifact" "$(artifact_path "$pkg")" "${before_base[$pkg]}"
done
# Restore
sed -i '/\/\* r5-test-d3b \*\//d' packages/libbase/src/base.c

# D3c. After rebuild, no more changes
# Rebuild all so cache stamps match restored content
./forge build --all > /dev/null 2>&1
changed_after_exit=0
changed_after=$(./forge build --changed 2>&1) || changed_after_exit=$?
if [[ $changed_after_exit -eq 0 ]]; then
    log_result "PASS" "--changed after rebuild exits 0"
else
    log_result "FAIL" "--changed after rebuild should exit 0 (exit=$changed_after_exit)"
fi
check_contains "--changed after rebuild shows up to date" "$changed_after" "Everything up to date"

# D3d. R5 CONFLICT FIX: actual content change to svc-auth source -> only svc-auth rebuilds (leaf)
./forge build --all > /dev/null 2>&1
declare -A before_auth
for pkg in libbase libcrypto libnet libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    before_auth[$pkg]=$(file_mtime "$(artifact_path "$pkg")")
done
sleep 1
echo "/* r5-test-d3d */" >> packages/svc-auth/src/main.c
changed_auth_exit=0
changed_auth=$(./forge build --changed 2>&1) || changed_auth_exit=$?
if [[ $changed_auth_exit -eq 0 ]]; then
    log_result "PASS" "--changed after svc-auth content change exits 0"
else
    log_result "FAIL" "--changed after svc-auth content change should exit 0 (exit=$changed_auth_exit)"
fi
check_contains "--changed after svc-auth content change rebuilds svc-auth" "$changed_auth" "svc-auth"
check_mtime_increased "--changed after svc-auth content change updates svc-auth artifact" "$(artifact_path svc-auth)" "${before_auth[svc-auth]}"
for pkg in libbase libcrypto libnet libstore svc-gateway svc-worker svc-scheduler; do
    check_mtime_unchanged "--changed after svc-auth content change skips $pkg artifact" "$(artifact_path "$pkg")" "${before_auth[$pkg]}"
done
# Restore
sed -i '/\/\* r5-test-d3d \*\//d' packages/svc-auth/src/main.c

# D3e. R5 CONFLICT FIX: content change to libnet -> rebuild libnet + svc-gateway, svc-worker, svc-scheduler
./forge build --all > /dev/null 2>&1
declare -A before_net
for pkg in libbase libcrypto libnet libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    before_net[$pkg]=$(file_mtime "$(artifact_path "$pkg")")
done
sleep 1
echo "/* r5-test-d3e */" >> packages/libnet/src/net.c
changed_net_exit=0
changed_net=$(./forge build --changed 2>&1) || changed_net_exit=$?
if [[ $changed_net_exit -eq 0 ]]; then
    log_result "PASS" "--changed after libnet content change exits 0"
else
    log_result "FAIL" "--changed after libnet content change should exit 0 (exit=$changed_net_exit)"
fi
for pkg in libnet svc-gateway svc-worker svc-scheduler; do
    check_contains "--changed after libnet content change rebuilds $pkg" "$changed_net" "$pkg"
    check_mtime_increased "--changed after libnet content change updates $pkg artifact" "$(artifact_path "$pkg")" "${before_net[$pkg]}"
done
for pkg in libbase libcrypto libstore svc-auth; do
    check_mtime_unchanged "--changed after libnet content change skips $pkg artifact" "$(artifact_path "$pkg")" "${before_net[$pkg]}"
done
# Restore
sed -i '/\/\* r5-test-d3e \*\//d' packages/libnet/src/net.c

# D3f. --changed works with --profile (content change, not touch)
./forge clean --all > /dev/null 2>&1
./forge build --all --profile debug > /dev/null 2>&1
./forge build --all --profile release > /dev/null 2>&1
declare -A before_debug
for pkg in libcrypto libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    before_debug[$pkg]=$(file_mtime "$(artifact_path "$pkg" debug)")
done
release_crypto_before=$(file_mtime "$(artifact_path libcrypto release)")
sleep 1
echo "/* r5-test-d3f */" >> packages/libcrypto/src/crypto.c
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
# Restore
sed -i '/\/\* r5-test-d3f \*\//d' packages/libcrypto/src/crypto.c

# D3g. --changed works with -j (content change, not touch)
./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1
echo "/* r5-test-d3g */" >> packages/libbase/src/base.c
changed_par_exit=0
changed_parallel=$(./forge build --changed -j 2 2>&1) || changed_par_exit=$?
if [[ $changed_par_exit -eq 0 ]]; then
    log_result "PASS" "--changed -j 2 succeeds"
else
    log_result "FAIL" "--changed -j 2 fails (exit=$changed_par_exit)"
fi
for pkg in libbase libcrypto libnet libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    check_contains "--changed -j 2 after libbase content change rebuilds $pkg" "$changed_parallel" "$pkg"
done
# Restore
sed -i '/\/\* r5-test-d3g \*\//d' packages/libbase/src/base.c

# D3h. --changed detects manifest content changes (not just touch)
./forge build --all > /dev/null 2>&1
declare -A before_manifest
for pkg in libbase libcrypto libnet libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    before_manifest[$pkg]=$(file_mtime "$(artifact_path "$pkg")")
done
sleep 1
echo "# r5-test-d3h" >> packages/libstore/package.forge
changed_manifest_exit=0
changed_manifest=$(./forge build --changed 2>&1) || changed_manifest_exit=$?
if [[ $changed_manifest_exit -eq 0 ]]; then
    log_result "PASS" "--changed after manifest content change exits 0"
else
    log_result "FAIL" "--changed after manifest content change should exit 0 (exit=$changed_manifest_exit)"
fi
for pkg in libstore svc-auth svc-worker svc-scheduler; do
    check_contains "--changed after libstore manifest content change rebuilds $pkg" "$changed_manifest" "$pkg"
    check_mtime_increased "--changed after libstore manifest content change updates $pkg artifact" "$(artifact_path "$pkg")" "${before_manifest[$pkg]}"
done
for pkg in libbase libcrypto libnet svc-gateway; do
    check_mtime_unchanged "--changed after libstore manifest content change skips $pkg artifact" "$(artifact_path "$pkg")" "${before_manifest[$pkg]}"
done
# Restore
sed -i '/# r5-test-d3h/d' packages/libstore/package.forge

# ------------------------------------------------------------------
# D4. CLI Help Update (add cache status check)
# ------------------------------------------------------------------
echo ""
echo "--- CLI Help Update ---"
help_out=$(./forge 2>&1) || true
check_contains "help shows --changed" "$help_out" "--changed"
check_contains "help shows impact command" "$help_out" "impact"
check_contains "help shows --why" "$help_out" "--why"
check_contains "help shows cache status" "$help_out" "cache status"

# ==================================================================
# SECTION E: Round 5 New Features -- Content-Addressable Cache
# ==================================================================
echo ""
echo "==========================================="
echo "  Round 5 New Features"
echo "==========================================="

# ------------------------------------------------------------------
# E1. Touch does NOT trigger rebuild (core R5 behavior)
# ------------------------------------------------------------------
echo ""
echo "--- E1: Touch does NOT trigger rebuild ---"

./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1
base_touch_mtime=$(file_mtime "$(artifact_path libbase)")
base_touch_hash=$(cat /app/.forge_cache/libbase-release.hash 2>/dev/null || true)

# Touch a source file -- should NOT invalidate cache
touch packages/libbase/src/base.c
touch_build=$(./forge build --package libbase 2>&1)
check_contains "touch src does not trigger rebuild" "$touch_build" "Up to date"
check_mtime_unchanged "touch src does not update libbase artifact" "$(artifact_path libbase)" "$base_touch_mtime"

# Touch Makefile -- should NOT invalidate cache
touch packages/libbase/Makefile
touch_mk=$(./forge build --package libbase 2>&1)
check_contains "touch Makefile does not trigger rebuild" "$touch_mk" "Up to date"
check_mtime_unchanged "touch Makefile does not update libbase artifact" "$(artifact_path libbase)" "$base_touch_mtime"

# Touch package.forge -- should NOT invalidate cache
touch packages/libbase/package.forge
touch_pf=$(./forge build --package libbase 2>&1)
check_contains "touch package.forge does not trigger rebuild" "$touch_pf" "Up to date"
check_mtime_unchanged "touch package.forge does not update libbase artifact" "$(artifact_path libbase)" "$base_touch_mtime"

# Touch with --changed should also report up to date
touch packages/libbase/src/base.c
touch packages/libcrypto/src/crypto.c
touch_changed=$(./forge build --changed 2>&1)
check_contains "touch with --changed reports up to date" "$touch_changed" "Everything up to date"
base_touch_hash_after=$(cat /app/.forge_cache/libbase-release.hash 2>/dev/null || true)
if [[ -n "$base_touch_hash" && "$base_touch_hash_after" == "$base_touch_hash" ]]; then
    log_result "PASS" "touch does not rewrite libbase hash stamp"
else
    log_result "FAIL" "touch should not rewrite libbase hash stamp"
fi

# ------------------------------------------------------------------
# E2. Actual content change DOES trigger rebuild
# ------------------------------------------------------------------
echo ""
echo "--- E2: Content change triggers rebuild ---"

./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

# Modify source content
base_content_before=$(file_mtime "$(artifact_path libbase)")
sleep 1
echo "/* e2-content-test */" >> packages/libbase/src/base.c
content_build_exit=0
content_build=$(./forge build --package libbase 2>&1) || content_build_exit=$?
if [[ $content_build_exit -eq 0 ]]; then
    log_result "PASS" "content change build exits 0"
else
    log_result "FAIL" "content change build should exit 0 (exit=$content_build_exit)"
fi
check_contains "content change triggers rebuild" "$content_build" "Building"
check_mtime_increased "content change updates libbase artifact" "$(artifact_path libbase)" "$base_content_before"
check_hash_file_format "libbase hash stamp has valid format after source rebuild" "/app/.forge_cache/libbase-release.hash"
# Restore
sed -i '/\/\* e2-content-test \*\//d' packages/libbase/src/base.c

# After rebuild, cache should be valid again
./forge build --all > /dev/null 2>&1
cached_again=$(./forge build --package libbase 2>&1)
check_contains "after rebuild, cache is valid again" "$cached_again" "Up to date"

# Modify Makefile content
base_makefile_before=$(file_mtime "$(artifact_path libbase)")
sleep 1
echo "# e2-makefile-test" >> packages/libbase/Makefile
mk_build=$(./forge build --package libbase 2>&1)
check_contains "Makefile content change triggers rebuild" "$mk_build" "Building"
check_mtime_increased "Makefile content change updates libbase artifact" "$(artifact_path libbase)" "$base_makefile_before"
# Restore
sed -i '/# e2-makefile-test/d' packages/libbase/Makefile

# Modify package.forge content
./forge build --all > /dev/null 2>&1
crypto_manifest_before=$(file_mtime "$(artifact_path libcrypto)")
sleep 1
echo "# e2-forge-test" >> packages/libcrypto/package.forge
forge_build=$(./forge build --package libcrypto 2>&1)
check_contains "package.forge content change triggers rebuild" "$forge_build" "Building"
check_mtime_increased "package.forge content change updates libcrypto artifact" "$(artifact_path libcrypto)" "$crypto_manifest_before"
check_hash_file_format "libcrypto hash stamp has valid format after manifest rebuild" "/app/.forge_cache/libcrypto-release.hash"
# Restore
sed -i '/# e2-forge-test/d' packages/libcrypto/package.forge

# ------------------------------------------------------------------
# E3. Cache status command
# ------------------------------------------------------------------
echo ""
echo "--- E3: Cache status command ---"

./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

# All packages should be cached
status_all=$(./forge cache status 2>&1)
check_contains "cache status shows PACKAGE header" "$status_all" "PACKAGE"
check_contains "cache status shows libbase" "$status_all" "libbase"
check_contains "cache status shows cached" "$status_all" "cached"
status_cached_count=$(echo "$status_all" | grep -c "cached" || true)
if [[ "$status_cached_count" -eq 8 ]]; then
    log_result "PASS" "cache status shows all 8 packages cached"
else
    log_result "FAIL" "cache status should show all 8 packages cached (got $status_cached_count)"
fi
check_hash_file_format "libbase release hash stamp format after full build" "/app/.forge_cache/libbase-release.hash"
check_hash_file_format "svc-auth release hash stamp format after full build" "/app/.forge_cache/svc-auth-release.hash"

# Single package status
status_single=$(./forge cache status --package libbase 2>&1)
check_contains "cache status --package libbase shows libbase" "$status_single" "libbase"
check_contains "cache status --package libbase shows cached" "$status_single" "cached"
status_single_lines=$(echo "$status_single" | grep -c "^[a-z]" || true)
if [[ "$status_single_lines" -eq 1 ]]; then
    log_result "PASS" "cache status --package libbase outputs one package row"
else
    log_result "FAIL" "cache status --package libbase should output one package row (got $status_single_lines)"
fi
check_not_contains "cache status --package libbase excludes libcrypto" "$status_single" "libcrypto"

# Stale due to src change
echo "/* e3-status-test */" >> packages/libbase/src/base.c
status_stale=$(./forge cache status --package libbase 2>&1)
check_contains "stale src shows src changed" "$status_stale" "src changed"

# Stale due to dep change (libcrypto depends on libbase)
status_dep=$(./forge cache status --package libcrypto 2>&1)
check_contains "stale dep shows dep changed" "$status_dep" "dep"
check_contains "stale dep mentions dep name" "$status_dep" "libbase"
# Restore
sed -i '/\/\* e3-status-test \*\//d' packages/libbase/src/base.c

# No cache status after clean
./forge clean --all > /dev/null 2>&1
status_no_cache=$(./forge cache status --package libbase 2>&1)
check_contains "no cache status after clean" "$status_no_cache" "no cache"

# Cache status with --profile
./forge build --all --profile debug > /dev/null 2>&1
status_debug=$(./forge cache status --profile debug 2>&1)
check_contains "cache status --profile debug shows cached" "$status_debug" "cached"
check_contains "cache status --profile debug labels debug profile" "$status_debug" "debug"
debug_release_rows=$(echo "$status_debug" | grep -c "^[a-z].*release" || true)
if [[ "$debug_release_rows" -eq 0 ]]; then
    log_result "PASS" "cache status --profile debug excludes release rows"
else
    log_result "FAIL" "cache status --profile debug should exclude release rows (got $debug_release_rows)"
fi

# ------------------------------------------------------------------
# E4. Transitive hash invalidation
# ------------------------------------------------------------------
echo ""
echo "--- E4: Transitive hash invalidation ---"

./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

# Verify all cached first
verify_cached=$(./forge build --all 2>&1)
check_contains "all packages cached after initial build" "$verify_cached" "Up to date"

# Modify libbase content -> all dependents should become stale
echo "/* e4-transitive */" >> packages/libbase/src/base.c

# libbase and every package depending on it, directly or transitively, should be stale
for pkg in libbase libcrypto libnet libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    pkg_status=$(./forge cache status --package "$pkg" 2>&1)
    check_contains "$pkg stale after libbase content change" "$pkg_status" "stale"
done

libcrypto_status=$(./forge cache status --package libcrypto 2>&1)
check_contains "libcrypto stale reason mentions libbase" "$libcrypto_status" "libbase"

# Rebuild all, then verify everything cached again
sed -i '/\/\* e4-transitive \*\//d' packages/libbase/src/base.c
./forge build --all > /dev/null 2>&1
all_cached=$(./forge cache status 2>&1)
# Count occurrences of "cached" vs "stale"
stale_count=$(echo "$all_cached" | grep -c "stale" || true)
if [[ "$stale_count" -eq 0 ]]; then
    log_result "PASS" "all packages cached after rebuild"
else
    log_result "FAIL" "expected all packages cached, found $stale_count stale"
fi
cached_count=$(echo "$all_cached" | grep -c "cached" || true)
if [[ "$cached_count" -eq 8 ]]; then
    log_result "PASS" "all 8 packages cached after rebuild"
else
    log_result "FAIL" "expected 8 cached packages after rebuild, found $cached_count"
fi

# ------------------------------------------------------------------
# E5. Old .stamp files treated as cache miss
# ------------------------------------------------------------------
echo ""
echo "--- E5: Old .stamp file migration ---"

./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

# Simulate old-style .stamp file by removing .hash and creating .stamp
rm -f /app/.forge_cache/libbase-release.hash
echo "99999999" > /app/.forge_cache/libbase-release.stamp

# Should treat as cache miss and rebuild
stamp_build_exit=0
stamp_build=$(./forge build --package libbase 2>&1) || stamp_build_exit=$?
if [[ $stamp_build_exit -eq 0 ]]; then
    log_result "PASS" "old stamp rebuild exits 0"
else
    log_result "FAIL" "old stamp rebuild should exit 0 (exit=$stamp_build_exit)"
fi
check_contains "old stamp file causes rebuild" "$stamp_build" "Building"

# After rebuild, .hash file should exist
if [[ -f "/app/.forge_cache/libbase-release.hash" ]]; then
    log_result "PASS" ".hash file created after rebuild"
else
    log_result "FAIL" ".hash file should exist after rebuild"
fi
check_hash_file_format "libbase hash stamp format after old stamp migration" "/app/.forge_cache/libbase-release.hash"

# Old .stamp file should be cleaned up
if [[ ! -f "/app/.forge_cache/libbase-release.stamp" ]]; then
    log_result "PASS" "old .stamp file removed after rebuild"
else
    log_result "FAIL" "old .stamp file should be removed after rebuild"
fi

# Cache status should show cached (not no cache)
stamp_status=$(./forge cache status --package libbase 2>&1)
check_contains "cache status shows cached after stamp migration" "$stamp_status" "cached"

# ------------------------------------------------------------------
# E6. SHA256 determinism: rebuild same source = same hash = cache hit
# ------------------------------------------------------------------
echo ""
echo "--- E6: SHA256 determinism ---"

./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

# Record the hash file content
hash_file_1=""
if [[ -f "/app/.forge_cache/libbase-release.hash" ]]; then
    hash_file_1=$(cat /app/.forge_cache/libbase-release.hash)
fi

# Clean and rebuild (same source)
./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

hash_file_2=""
if [[ -f "/app/.forge_cache/libbase-release.hash" ]]; then
    hash_file_2=$(cat /app/.forge_cache/libbase-release.hash)
fi

if [[ -n "$hash_file_1" ]] && [[ "$hash_file_1" == "$hash_file_2" ]]; then
    log_result "PASS" "SHA256 hash is deterministic across rebuilds"
else
    log_result "FAIL" "SHA256 hash should be deterministic (same source = same hash)"
fi

# Modify content, build, restore, build -> should get original hash back
echo "/* e6-determinism */" >> packages/libbase/src/base.c
./forge build --all > /dev/null 2>&1
hash_file_modified=$(cat /app/.forge_cache/libbase-release.hash 2>/dev/null | head -1)

sed -i '/\/\* e6-determinism \*\//d' packages/libbase/src/base.c
./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1
hash_file_restored=$(cat /app/.forge_cache/libbase-release.hash 2>/dev/null | head -1)

original_own_hash=$(echo "$hash_file_1" | head -1)
if [[ -n "$original_own_hash" ]] && [[ "$hash_file_restored" == "$original_own_hash" ]]; then
    log_result "PASS" "hash returns to original after content restored"
else
    log_result "FAIL" "hash should return to original after content restored"
fi

# Modified hash should be different from original
if [[ -n "$hash_file_modified" ]] && [[ "$hash_file_modified" != "$original_own_hash" ]]; then
    log_result "PASS" "modified content produces different hash"
else
    log_result "FAIL" "modified content should produce different hash"
fi

# Build again without cleaning -- should be cache hit (deterministic)
build_again=$(./forge build --package libbase 2>&1)
check_contains "deterministic hash = cache hit on rebuild" "$build_again" "Up to date"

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
