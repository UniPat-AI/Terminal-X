#!/bin/bash
# Round 1 Verifier Test
# Validates that all 7 forgekit reliability issues are fixed and the
# test suite is comprehensive.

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
echo "  Round 1 Verifier: ForgeKit Stabilization"
echo "==============================================="
echo ""

# ------------------------------------------------------------------
# 1. forge build --all succeeds
# ------------------------------------------------------------------
echo "--- Build all packages ---"
cd /app
build_output=$(./forge build --all 2>&1) || true
build_exit=$?
if [[ $build_exit -eq 0 ]]; then
    log_result "PASS" "forge build --all succeeds"
else
    log_result "FAIL" "forge build --all succeeds (exit=$build_exit)"
    echo "  build output: $build_output"
fi

# Check all 8 packages have build artifacts
for pkg in libbase libcrypto libnet libstore svc-auth svc-gateway svc-worker svc-scheduler; do
    if [[ -d "/app/packages/$pkg/build" ]]; then
        # Libraries should have .a, services should have executable
        case "$pkg" in
            lib*)
                if [[ -f "/app/packages/$pkg/build/$pkg.a" ]]; then
                    log_result "PASS" "$pkg build artifact exists"
                else
                    log_result "FAIL" "$pkg build artifact (.a) missing"
                fi
                ;;
            svc-*)
                if [[ -f "/app/packages/$pkg/build/$pkg" ]]; then
                    log_result "PASS" "$pkg build artifact exists"
                else
                    log_result "FAIL" "$pkg build artifact (binary) missing"
                fi
                ;;
        esac
    else
        log_result "FAIL" "$pkg build directory missing"
    fi
done

# ------------------------------------------------------------------
# 2. forge test --all succeeds
# ------------------------------------------------------------------
echo ""
echo "--- Package tests ---"
test_output=$(./forge test --all 2>&1) || true
test_exit=$?
if [[ $test_exit -eq 0 ]]; then
    log_result "PASS" "forge test --all succeeds"
else
    log_result "FAIL" "forge test --all succeeds (exit=$test_exit)"
fi

# ------------------------------------------------------------------
# 3. Cycle detection
# ------------------------------------------------------------------
echo ""
echo "--- Cycle detection ---"

# Create temporary cyclic packages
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

# Check error message mentions the cycle
cycle_lower=$(echo "$cycle_out" | tr '[:upper:]' '[:lower:]')
if [[ "$cycle_lower" == *"circular"* ]] || [[ "$cycle_lower" == *"cycle"* ]]; then
    log_result "PASS" "cycle error message mentions circular/cycle"
else
    log_result "FAIL" "cycle error message should mention circular dependency"
fi

# Self-referential cycle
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

# Clean up temp packages
rm -rf /app/packages/tmp_vA /app/packages/tmp_vB /app/packages/tmp_vS

# ------------------------------------------------------------------
# 4. Transitive cache invalidation
# ------------------------------------------------------------------
echo ""
echo "--- Cache transitive invalidation ---"

# Clean and rebuild everything
./forge clean --all > /dev/null 2>&1
./forge build --all > /dev/null 2>&1

# Touch libbase source (simulate modification)
sleep 1
touch /app/packages/libbase/src/base.c

# Record mtime of libbase artifact BEFORE rebuild
base_mtime_before=$(stat -c %Y /app/packages/libbase/build/libbase.a 2>/dev/null || echo 0)

# Delete downstream build artifacts -- if transitive cache invalidation
# works correctly, the build system will re-invoke make for downstream
# packages and these files will be recreated.
rm -f /app/packages/libcrypto/build/libcrypto.a
rm -f /app/packages/libstore/build/libstore.a

# Rebuild after touching libbase source
./forge build --all > /dev/null 2>&1

# Check that libbase was actually rebuilt (artifact mtime changed)
base_mtime_after=$(stat -c %Y /app/packages/libbase/build/libbase.a 2>/dev/null || echo 0)
if [[ "$base_mtime_after" -gt "$base_mtime_before" ]]; then
    log_result "PASS" "libbase rebuilt after source touch"
else
    log_result "FAIL" "libbase should rebuild after source touch"
fi

# Check that libcrypto (depends on libbase) was also rebuilt
if [[ -f /app/packages/libcrypto/build/libcrypto.a ]]; then
    log_result "PASS" "libcrypto rebuilt when dependency (libbase) rebuilt"
else
    log_result "FAIL" "libcrypto should rebuild when libbase is rebuilt (transitive invalidation)"
fi

# libstore depends on libbase and libcrypto, should also rebuild
if [[ -f /app/packages/libstore/build/libstore.a ]]; then
    log_result "PASS" "libstore rebuilt transitively"
else
    log_result "FAIL" "libstore should rebuild transitively"
fi

# ------------------------------------------------------------------
# 5. Transitive build environment (FORGE_CFLAGS includes transitive deps)
# ------------------------------------------------------------------
echo ""
echo "--- Transitive build environment ---"

# Source forge libraries to test setup_build_env directly
export FORGE_ROOT=/app
source /app/lib/common.sh
source /app/lib/manifest.sh
source /app/lib/depgraph.sh
source /app/lib/builder.sh
source /app/lib/cache.sh

# svc-auth depends on libcrypto,libstore; libcrypto and libstore depend on libbase
setup_build_env "svc-auth" 2>/dev/null
check_contains "FORGE_CFLAGS has libcrypto (direct)" "$FORGE_CFLAGS" "libcrypto/src"
check_contains "FORGE_CFLAGS has libstore (direct)" "$FORGE_CFLAGS" "libstore/src"
check_contains "FORGE_CFLAGS has libbase (transitive)" "$FORGE_CFLAGS" "libbase/src"

# svc-scheduler depends on libstore,libnet,libcrypto; all depend on libbase
setup_build_env "svc-scheduler" 2>/dev/null
check_contains "svc-scheduler CFLAGS has libbase (transitive)" "$FORGE_CFLAGS" "libbase/src"
check_contains "svc-scheduler CFLAGS has libnet (direct)" "$FORGE_CFLAGS" "libnet/src"

# ------------------------------------------------------------------
# 6. Artifact dependency metadata
# ------------------------------------------------------------------
echo ""
echo "--- Artifact dependency metadata ---"

rm -rf /app/artifacts
./forge build --all > /dev/null 2>&1

# Artifact for package with dependencies
source /app/lib/artifact.sh
source /app/lib/reporter.sh
source /app/lib/configgen.sh

artifact_path=$(pack_artifact "libcrypto" 2>/dev/null | tail -1)
if [[ -n "$artifact_path" && -f "$artifact_path" ]]; then
    # Extract and check deps.manifest inside the packaged build directory
    tmpdir=$(mktemp -d)
    tar -xzf "$artifact_path" -C "$tmpdir" 2>/dev/null
    if [[ -f "$tmpdir/build/deps.manifest" ]]; then
        deps_content=$(cat "$tmpdir/build/deps.manifest")
        check_contains "deps.manifest has libbase dep" "$deps_content" "libbase=1.0.0"
        log_result "PASS" "build/deps.manifest exists in artifact"
    else
        log_result "FAIL" "build/deps.manifest missing from artifact"
    fi
    rm -rf "$tmpdir"
else
    log_result "FAIL" "artifact not created for libcrypto"
fi

# Artifact for package with multiple deps
artifact_path2=$(pack_artifact "svc-auth" 2>/dev/null | tail -1)
if [[ -n "$artifact_path2" && -f "$artifact_path2" ]]; then
    tmpdir2=$(mktemp -d)
    tar -xzf "$artifact_path2" -C "$tmpdir2" 2>/dev/null
    if [[ -f "$tmpdir2/build/deps.manifest" ]]; then
        deps2=$(cat "$tmpdir2/build/deps.manifest")
        check_contains "svc-auth deps.manifest has libcrypto" "$deps2" "libcrypto="
        check_contains "svc-auth deps.manifest has libstore" "$deps2" "libstore="
    else
        log_result "FAIL" "build/deps.manifest missing from svc-auth artifact"
    fi
    rm -rf "$tmpdir2"
fi

# Artifact for package with NO dependencies
artifact_base=$(pack_artifact "libbase" 2>/dev/null | tail -1)
if [[ -n "$artifact_base" && -f "$artifact_base" ]]; then
    tmpdir3=$(mktemp -d)
    tar -xzf "$artifact_base" -C "$tmpdir3" 2>/dev/null
    if [[ -f "$tmpdir3/build/deps.manifest" ]]; then
        base_deps=$(cat "$tmpdir3/build/deps.manifest")
        if [[ -z "$base_deps" ]]; then
            log_result "PASS" "libbase deps.manifest is empty (no deps)"
        else
            log_result "FAIL" "libbase should have empty deps.manifest"
        fi
    else
        log_result "FAIL" "build/deps.manifest missing from libbase artifact"
    fi
    rm -rf "$tmpdir3"
fi

rm -rf /app/artifacts

# ------------------------------------------------------------------
# 7. Report formatting (no name truncation)
# ------------------------------------------------------------------
echo ""
echo "--- Report formatting ---"

report_out=$(./forge report 2>&1)
check_contains "report shows full svc-scheduler" "$report_out" "svc-scheduler"
# Make sure it's not truncated to "svc-schedule"
# If "svc-scheduler" is present, it's not truncated -- but also check alignment
check_contains "report shows svc-gateway fully" "$report_out" "svc-gateway"
check_contains "report shows libstore fully" "$report_out" "libstore"

# ------------------------------------------------------------------
# 8. Config generation with nested variables
# ------------------------------------------------------------------
echo ""
echo "--- Config generation nested vars ---"

rm -rf /app/generated
./forge config generate staging > /dev/null 2>&1
if [[ -f "/app/generated/deploy.yaml" ]]; then
    deploy=$(cat /app/generated/deploy.yaml)
    check_contains "staging: ENV substituted" "$deploy" "staging"
    check_contains "staging: DEPLOY_HOST substituted" "$deploy" "staging.internal"
    # Nested: ${REGION_${ENV}} -> ${REGION_staging} -> us-west-2
    check_contains "staging: nested REGION resolved" "$deploy" "us-west-2"
    # Nested: ${DB_HOST_${ENV}} -> ${DB_HOST_staging} -> db-staging.internal
    check_contains "staging: nested DB_HOST resolved" "$deploy" "db-staging.internal"
    check_contains "staging: nested DB_NAME resolved" "$deploy" "forgekit_staging"
    check_not_contains "staging: no unresolved nested refs" "$deploy" '${REGION_$'
    check_not_contains "staging: no literal ${ENV} left" "$deploy" '${ENV}'
else
    log_result "FAIL" "deploy.yaml not generated"
fi

# Production config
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

# ------------------------------------------------------------------
# 9. Manifest continuation lines
# ------------------------------------------------------------------
echo ""
echo "--- Manifest continuation lines ---"

parse_manifest "libstore"
desc="${MANIFEST_description:-}"
check_contains "libstore desc joined correctly" "$desc" "crash recovery"
check_not_contains "libstore desc no backslash" "$desc" "\\"

tags="${MANIFEST_tags:-}"
check_contains "libstore tags joined correctly" "$tags" "kv,transactions"
check_not_contains "libstore tags no backslash" "$tags" "\\"

# ------------------------------------------------------------------
# 10. Internal test suite passes
# ------------------------------------------------------------------
echo ""
echo "--- Internal test suite ---"

internal_exit=0
internal_out=$(bash /app/tests/run_tests.sh 2>&1) || internal_exit=$?
if [[ $internal_exit -eq 0 ]]; then
    log_result "PASS" "internal test suite passes"
else
    log_result "FAIL" "internal test suite fails"
    echo "  Last 20 lines:"
    echo "$internal_out" | tail -20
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
