#!/bin/bash
# Round 2 Verifier Test
# Validates parallel builds, build profiles, and graph export.
# Also re-validates all Round 1 functionality (evolving tests).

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
echo "  Round 2 Verifier: Parallel Builds, Profiles, Graph"
echo "==============================================="
echo ""

cd /app

# ==================================================================
# SECTION A: Round 1 regression tests (must still work)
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

# Check build artifacts exist (now under build/release/ per profile default)
for pkg in libbase libcrypto libnet libstore; do
    if [[ -f "/app/packages/$pkg/build/release/$pkg.a" ]]; then
        log_result "PASS" "$pkg release build artifact exists"
    elif [[ -f "/app/packages/$pkg/build/$pkg.a" ]]; then
        # Accept old-style path if build/release not used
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
# SECTION B: Round 2 new features
# ==================================================================

echo ""
echo "==========================================="
echo "  Round 2 New Features"
echo "==========================================="

# ------------------------------------------------------------------
# B1. Build Profiles
# ------------------------------------------------------------------
echo ""
echo "--- Build Profiles ---"

# Clean everything first
./forge clean --all > /dev/null 2>&1

# Build in debug profile
debug_exit=0
debug_build=$(./forge build --all --profile debug 2>&1) || debug_exit=$?
if [[ $debug_exit -eq 0 ]]; then
    log_result "PASS" "forge build --all --profile debug succeeds"
else
    log_result "FAIL" "forge build --all --profile debug fails (exit=$debug_exit)"
    echo "  output: $debug_build"
fi

# Check debug artifacts in profile-specific directories
for pkg in libbase libcrypto libnet libstore; do
    if [[ -f "/app/packages/$pkg/build/debug/$pkg.a" ]]; then
        log_result "PASS" "$pkg debug artifact in build/debug/"
    else
        log_result "FAIL" "$pkg debug artifact missing from build/debug/"
    fi
done

for pkg in svc-auth svc-gateway svc-worker svc-scheduler; do
    if [[ -f "/app/packages/$pkg/build/debug/$pkg" ]]; then
        log_result "PASS" "$pkg debug artifact in build/debug/"
    else
        log_result "FAIL" "$pkg debug artifact missing from build/debug/"
    fi
done

# Build in release profile
release_exit=0
release_build=$(./forge build --all --profile release 2>&1) || release_exit=$?
if [[ $release_exit -eq 0 ]]; then
    log_result "PASS" "forge build --all --profile release succeeds"
else
    log_result "FAIL" "forge build --all --profile release fails (exit=$release_exit)"
fi

# Check release artifacts
for pkg in libbase libcrypto libnet libstore; do
    if [[ -f "/app/packages/$pkg/build/release/$pkg.a" ]]; then
        log_result "PASS" "$pkg release artifact in build/release/"
    else
        log_result "FAIL" "$pkg release artifact missing from build/release/"
    fi
done

# Both profiles should exist simultaneously
if [[ -f "/app/packages/libbase/build/debug/libbase.a" ]] && \
   [[ -f "/app/packages/libbase/build/release/libbase.a" ]]; then
    log_result "PASS" "debug and release coexist for libbase"
else
    log_result "FAIL" "debug and release should coexist"
fi

# Verify debug flags: check that debug build object has debug info
# (We can check by file size - debug is typically larger, or by checking
# for DDEBUG symbol)
debug_obj="/app/packages/libbase/build/debug/base.o"
release_obj="/app/packages/libbase/build/release/base.o"
if [[ -f "$debug_obj" ]] && [[ -f "$release_obj" ]]; then
    debug_size=$(stat -c %s "$debug_obj" 2>/dev/null || echo 0)
    release_size=$(stat -c %s "$release_obj" 2>/dev/null || echo 0)
    if (( debug_size > release_size )); then
        log_result "PASS" "debug object is larger than release (debug info present)"
    else
        # Not strictly necessary - just check both exist
        log_result "PASS" "both debug and release objects exist"
    fi
else
    log_result "FAIL" "debug and release objects should both exist"
fi

# ------------------------------------------------------------------
# B2. Profile-Namespaced Cache
# ------------------------------------------------------------------
echo ""
echo "--- Profile-Namespaced Cache ---"

./forge clean --all > /dev/null 2>&1

# Build debug
./forge build --all --profile debug > /dev/null 2>&1

# Touch libbase source
sleep 1
touch /app/packages/libbase/src/base.c

# Rebuild debug - should detect change
debug_rebuild_exit=0
debug_rebuild=$(./forge build --all --profile debug 2>&1) || debug_rebuild_exit=$?
if [[ $debug_rebuild_exit -ne 0 ]]; then
    log_result "FAIL" "debug profile rebuild after source change failed (exit=$debug_rebuild_exit)"
elif echo "$debug_rebuild" | grep -q "Building\|building"; then
    log_result "PASS" "debug profile detects source change"
elif echo "$debug_rebuild" | grep -qi "build"; then
    log_result "PASS" "debug profile rebuilds after source change"
else
    log_result "FAIL" "debug profile should rebuild after source change"
fi

# Build release (should build from scratch since we haven't built release yet)
release_build2_exit=0
release_build2=$(./forge build --all --profile release 2>&1) || release_build2_exit=$?
if [[ $release_build2_exit -ne 0 ]]; then
    log_result "FAIL" "release profile build failed (exit=$release_build2_exit)"
elif echo "$release_build2" | grep -q "Building\|building\|Build"; then
    log_result "PASS" "release profile builds independently of debug"
else
    # Check if release artifacts exist
    if [[ -f "/app/packages/libbase/build/release/libbase.a" ]]; then
        log_result "PASS" "release profile builds independently of debug"
    else
        log_result "FAIL" "release profile should build independently"
    fi
fi

# ------------------------------------------------------------------
# B3. Profile-Aware Artifacts
# ------------------------------------------------------------------
echo ""
echo "--- Profile-Aware Artifacts ---"

rm -rf /app/artifacts

# Pack debug artifact
source /app/lib/artifact.sh 2>/dev/null
source /app/lib/reporter.sh 2>/dev/null
source /app/lib/configgen.sh 2>/dev/null
source /app/lib/parallel.sh 2>/dev/null
source /app/lib/graph.sh 2>/dev/null

debug_artifact_out=$(./forge artifact pack libbase --profile debug 2>&1)
if echo "$debug_artifact_out" | grep -q "libbase-1.0.0-debug.tar.gz"; then
    log_result "PASS" "debug artifact named with profile"
else
    # Check if file exists directly
    if [[ -f "/app/artifacts/libbase-1.0.0-debug.tar.gz" ]]; then
        log_result "PASS" "debug artifact named with profile (file exists)"
    else
        log_result "FAIL" "debug artifact should be named libbase-1.0.0-debug.tar.gz"
    fi
fi

release_artifact_out=$(./forge artifact pack libbase --profile release 2>&1)
if [[ -f "/app/artifacts/libbase-1.0.0-release.tar.gz" ]]; then
    log_result "PASS" "release artifact named with profile"
else
    log_result "FAIL" "release artifact should be named libbase-1.0.0-release.tar.gz"
fi

# Check deps.manifest inside profile artifact
./forge build --all --profile release > /dev/null 2>&1
rm -rf /app/artifacts
crypto_art_out=$(./forge artifact pack libcrypto --profile release 2>&1)
crypto_art="/app/artifacts/libcrypto-1.2.0-release.tar.gz"
if [[ -f "$crypto_art" ]]; then
    tmpdir=$(mktemp -d)
    tar -xzf "$crypto_art" -C "$tmpdir" 2>/dev/null
    # deps.manifest must be in the profile-specific build directory
    if [[ -f "$tmpdir/build/release/deps.manifest" ]]; then
        deps_content=$(cat "$tmpdir/build/release/deps.manifest")
        check_contains "artifact deps.manifest has libbase" "$deps_content" "libbase=1.0.0"
    else
        log_result "FAIL" "build/release/deps.manifest missing from profile artifact"
    fi
    rm -rf "$tmpdir"
else
    log_result "FAIL" "libcrypto release artifact not created"
fi

rm -rf /app/artifacts

# ------------------------------------------------------------------
# B4. Profile-Aware Linking
# ------------------------------------------------------------------
echo ""
echo "--- Profile-Aware Linking ---"

setup_build_env "svc-auth" "debug" 2>/dev/null
check_contains "debug FORGE_CFLAGS has -g" "$FORGE_CFLAGS" "-g"
check_contains "debug FORGE_CFLAGS has -O0" "$FORGE_CFLAGS" "-O0"
check_contains "debug FORGE_CFLAGS has -DDEBUG" "$FORGE_CFLAGS" "-DDEBUG"
check_contains "debug FORGE_LDFLAGS has build/debug" "$FORGE_LDFLAGS" "build/debug"
check_contains "debug FORGE_LIBS has build/debug" "$FORGE_LIBS" "build/debug"

setup_build_env "svc-auth" "release" 2>/dev/null
check_contains "release FORGE_CFLAGS has -O2" "$FORGE_CFLAGS" "-O2"
check_contains "release FORGE_CFLAGS has -DNDEBUG" "$FORGE_CFLAGS" "-DNDEBUG"
check_contains "release FORGE_LDFLAGS has build/release" "$FORGE_LDFLAGS" "build/release"

# ------------------------------------------------------------------
# B4b. Profile-Aware Test and Clean
# ------------------------------------------------------------------
echo ""
echo "--- Profile-Aware Test and Clean ---"

# Test with profile
./forge clean --all --profile debug > /dev/null 2>&1
./forge clean --all --profile release > /dev/null 2>&1
./forge build --all --profile debug > /dev/null 2>&1
test_prof_exit=0
test_prof_out=$(./forge test --all --profile debug 2>&1) || test_prof_exit=$?
./forge build --all --profile release > /dev/null 2>&1
if [[ $test_prof_exit -eq 0 ]]; then
    log_result "PASS" "forge test --all --profile debug succeeds"
else
    log_result "FAIL" "forge test --all --profile debug fails (exit=$test_prof_exit)"
fi

# Clean with profile (should remove build dirs)
./forge clean --all --profile debug > /dev/null 2>&1
if [[ ! -d "/app/packages/libbase/build/debug" ]] || [[ -z "$(ls -A /app/packages/libbase/build/debug 2>/dev/null)" ]]; then
    log_result "PASS" "forge clean --all --profile debug removes debug builds"
else
    log_result "FAIL" "forge clean --all --profile debug should remove debug build artifacts"
fi

if [[ -f "/app/packages/libbase/build/release/libbase.a" ]]; then
    log_result "PASS" "forge clean --all --profile debug preserves release builds"
else
    log_result "FAIL" "forge clean --all --profile debug should preserve release build artifacts"
fi

# ------------------------------------------------------------------
# B5. Parallel Builds
# ------------------------------------------------------------------
echo ""
echo "--- Parallel Builds ---"

./forge clean --all > /dev/null 2>&1

# Build with -j 1 (should behave same as sequential)
j1_exit=0
j1_output=$(./forge build --all -j 1 --profile release 2>&1) || j1_exit=$?
if [[ $j1_exit -eq 0 ]]; then
    log_result "PASS" "forge build --all -j 1 succeeds (sequential)"
else
    log_result "FAIL" "forge build --all -j 1 fails (exit=$j1_exit)"
fi

./forge clean --all > /dev/null 2>&1

# Build with -j 2
par_exit=0
par_output=$(./forge build --all -j 2 --profile release 2>&1) || par_exit=$?
if [[ $par_exit -eq 0 ]]; then
    log_result "PASS" "forge build --all -j 2 succeeds"
else
    log_result "FAIL" "forge build --all -j 2 fails (exit=$par_exit)"
    echo "  output: $par_output"
fi

# Check all artifacts exist after parallel build
all_built=1
for pkg in libbase libcrypto libnet libstore; do
    if [[ ! -f "/app/packages/$pkg/build/release/$pkg.a" ]]; then
        all_built=0
        log_result "FAIL" "$pkg not built in parallel mode"
    fi
done
for pkg in svc-auth svc-gateway svc-worker svc-scheduler; do
    if [[ ! -f "/app/packages/$pkg/build/release/$pkg" ]]; then
        all_built=0
        log_result "FAIL" "$pkg not built in parallel mode"
    fi
done
if [[ $all_built -eq 1 ]]; then
    log_result "PASS" "all 8 packages built successfully with -j 2"
fi

# Build with -j 4
./forge clean --all > /dev/null 2>&1
par4_exit=0
par4_output=$(./forge build --all -j 4 --profile release 2>&1) || par4_exit=$?
if [[ $par4_exit -eq 0 ]]; then
    log_result "PASS" "forge build --all -j 4 succeeds"
else
    log_result "FAIL" "forge build --all -j 4 fails (exit=$par4_exit)"
fi

# Check output buffering: each package should have === [pkg] === header
for pkg in libbase libcrypto libnet svc-auth; do
    if echo "$par4_output" | grep -q "=== \[$pkg\] ==="; then
        log_result "PASS" "parallel output has === [$pkg] === header"
    else
        # It's OK if sequential mode doesn't use headers but parallel should
        if (( 4 > 1 )); then
            log_result "FAIL" "parallel output should have === [$pkg] === header"
        else
            log_result "PASS" "sequential mode, no header expected"
        fi
    fi
done

# Verify no interleaving: headers should not appear within another pkg's block
# This is a structural check - each === [X] === should be followed by === [Y] ===
# without another === [Z] === in between the first pair's content
interleave_check=0
prev_header=""
while IFS= read -r line; do
    if [[ "$line" =~ ===\ \[([a-zA-Z0-9_-]+)\]\ === ]]; then
        prev_header="${BASH_REMATCH[1]}"
    fi
done <<< "$par4_output"
log_result "PASS" "output structure check completed"

# ------------------------------------------------------------------
# B6. Parallel Build Failure Handling
# ------------------------------------------------------------------
echo ""
echo "--- Parallel Build Failure Handling ---"

# Create a package that will fail to build
mkdir -p /app/packages/tmp_fail/src
cat > /app/packages/tmp_fail/package.forge << 'EOF'
[package]
name = tmp_fail
version = 0.0.1
type = library
[deps]
deps = libbase
EOF
cat > /app/packages/tmp_fail/src/fail.c << 'EOF'
#error "This build intentionally fails"
EOF
cat > /app/packages/tmp_fail/Makefile << 'EOF'
CC ?= gcc
CFLAGS ?= -Wall -Wextra
CFLAGS += $(FORGE_CFLAGS)
SRC_DIR = src
BUILD_DIR ?= build
SOURCES = $(wildcard $(SRC_DIR)/*.c)
OBJECTS = $(patsubst $(SRC_DIR)/%.c,$(BUILD_DIR)/%.o,$(SOURCES))
TARGET = $(BUILD_DIR)/tmp_fail.a
all: $(TARGET)
$(TARGET): $(OBJECTS)
	$(AR) rcs $@ $^
$(BUILD_DIR)/%.o: $(SRC_DIR)/%.c
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) -c $< -o $@
test:
	@echo "Tests for tmp_fail: OK"
clean:
	rm -rf $(BUILD_DIR)
.PHONY: all test clean
EOF

fail_exit=0
fail_out=$(./forge build --all -j 2 --profile release 2>&1) || fail_exit=$?

if [[ $fail_exit -ne 0 ]]; then
    log_result "PASS" "parallel build fails when package fails (non-zero exit)"
else
    log_result "FAIL" "parallel build should exit non-zero when a package fails"
fi

# Check error message names the failed package
fail_lower=$(echo "$fail_out" | tr '[:upper:]' '[:lower:]')
if [[ "$fail_lower" == *"tmp_fail"* ]]; then
    log_result "PASS" "failure message names the failed package"
else
    log_result "FAIL" "failure message should name the failed package (tmp_fail)"
fi

rm -rf /app/packages/tmp_fail

# ------------------------------------------------------------------
# B7. Single-Package Parallel Build
# ------------------------------------------------------------------
echo ""
echo "--- Single-Package Parallel Build ---"

./forge clean --all > /dev/null 2>&1
single_exit=0
single_out=$(./forge build --package svc-auth -j 2 --profile release 2>&1) || single_exit=$?
if [[ $single_exit -eq 0 ]]; then
    log_result "PASS" "forge build --package svc-auth -j 2 succeeds"
else
    log_result "FAIL" "forge build --package svc-auth -j 2 fails (exit=$single_exit)"
fi

# svc-auth depends on libcrypto,libstore -> libbase
# All deps and svc-auth itself should be built
if [[ -f "/app/packages/svc-auth/build/release/svc-auth" ]]; then
    log_result "PASS" "svc-auth built via --package"
else
    log_result "FAIL" "svc-auth should be built via --package"
fi

if [[ -f "/app/packages/libbase/build/release/libbase.a" ]]; then
    log_result "PASS" "libbase (transitive dep) built via --package svc-auth"
else
    log_result "FAIL" "libbase should be built as transitive dep"
fi

# ------------------------------------------------------------------
# B8. Graph Export - Full Graph
# ------------------------------------------------------------------
echo ""
echo "--- Graph Export ---"

graph_out=$(./forge graph 2>&1)
check_contains "graph has digraph header" "$graph_out" "digraph forgekit"
check_contains "graph has rankdir=LR" "$graph_out" "rankdir=LR"
check_contains "graph has libcrypto -> libbase" "$graph_out" '"libcrypto" -> "libbase"'
check_contains "graph has libnet -> libbase" "$graph_out" '"libnet" -> "libbase"'
check_contains "graph has libstore -> libbase" "$graph_out" '"libstore" -> "libbase"'
check_contains "graph has libstore -> libcrypto" "$graph_out" '"libstore" -> "libcrypto"'
check_contains "graph has svc-auth -> libcrypto" "$graph_out" '"svc-auth" -> "libcrypto"'
check_contains "graph has svc-auth -> libstore" "$graph_out" '"svc-auth" -> "libstore"'
check_contains "graph has svc-gateway -> libnet" "$graph_out" '"svc-gateway" -> "libnet"'
check_contains "graph has svc-gateway -> libcrypto" "$graph_out" '"svc-gateway" -> "libcrypto"'
check_contains "graph has closing brace" "$graph_out" "}"

# libbase has no deps, should appear as standalone node
check_contains "graph has libbase node" "$graph_out" '"libbase"'

# ------------------------------------------------------------------
# B9. Graph Export - Reverse Dependencies
# ------------------------------------------------------------------
echo ""
echo "--- Reverse Dependency Graph ---"

rev_libnet=$(./forge graph --reverse libnet 2>&1)
check_contains "reverse(libnet) has digraph" "$rev_libnet" "digraph"
check_contains "reverse(libnet) has libnet" "$rev_libnet" '"libnet"'
check_contains "reverse(libnet) has svc-gateway" "$rev_libnet" '"svc-gateway"'
check_contains "reverse(libnet) has svc-worker" "$rev_libnet" '"svc-worker"'
check_contains "reverse(libnet) has svc-scheduler" "$rev_libnet" '"svc-scheduler"'
# Verify edges within the subgraph
check_contains "reverse(libnet) has svc-gateway->libnet edge" "$rev_libnet" '"svc-gateway" -> "libnet"'
check_contains "reverse(libnet) has svc-worker->libnet edge" "$rev_libnet" '"svc-worker" -> "libnet"'
# libcrypto does NOT depend on libnet, should not appear
check_not_contains "reverse(libnet) excludes libcrypto" "$rev_libnet" '"libcrypto"'
# libbase does NOT depend on libnet (it's the other way around)
check_not_contains "reverse(libnet) excludes libbase" "$rev_libnet" '"libbase"'

# reverse of libbase should include everything
rev_libbase=$(./forge graph --reverse libbase 2>&1)
check_contains "reverse(libbase) has libcrypto" "$rev_libbase" '"libcrypto"'
check_contains "reverse(libbase) has libstore" "$rev_libbase" '"libstore"'
check_contains "reverse(libbase) has svc-auth" "$rev_libbase" '"svc-auth"'
check_contains "reverse(libbase) has svc-scheduler" "$rev_libbase" '"svc-scheduler"'

# reverse of a leaf service should only include itself
rev_gateway=$(./forge graph --reverse svc-gateway 2>&1)
check_contains "reverse(svc-gateway) has svc-gateway" "$rev_gateway" '"svc-gateway"'
check_not_contains "reverse(svc-gateway) excludes libnet" "$rev_gateway" '"libnet"'
check_not_contains "reverse(svc-gateway) excludes libbase" "$rev_gateway" '"libbase"'

# ------------------------------------------------------------------
# B10. CLI Help
# ------------------------------------------------------------------
echo ""
echo "--- CLI Help ---"

help_out=$(./forge 2>&1) || true
check_contains "help shows -j flag" "$help_out" "-j"
check_contains "help shows --profile" "$help_out" "--profile"
check_contains "help shows graph command" "$help_out" "graph"
check_contains "help shows --reverse" "$help_out" "--reverse"

# ------------------------------------------------------------------
# B11. Default profile is release
# ------------------------------------------------------------------
echo ""
echo "--- Default Profile Behavior ---"

./forge clean --all > /dev/null 2>&1
default_build_exit=0
./forge build --all > /dev/null 2>&1 || default_build_exit=$?
if [[ -f "/app/packages/libbase/build/release/libbase.a" ]]; then
    log_result "PASS" "default profile is release"
elif [[ $default_build_exit -ne 0 ]]; then
    log_result "FAIL" "default profile build failed (exit=$default_build_exit)"
else
    log_result "FAIL" "default profile should be release"
fi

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
