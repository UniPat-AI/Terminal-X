#!/bin/bash
# Round 8 test: Report command
# Includes ALL round 1+2+3+4+5+6+7 tests (evolutionary) plus new round 8 tests

PASS=0
FAIL=0
TOTAL=0

check() {
    TOTAL=$((TOTAL + 1))
    local desc="$1"
    local result="$2"
    if [ "$result" -eq 0 ]; then
        PASS=$((PASS + 1))
        echo "PASS: $desc"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $desc"
    fi
}

cd /app

# Ensure binary exists and is built
if [ ! -f ./numeriforge ]; then
    go build -o numeriforge . 2>/dev/null
fi

STORE="/tmp/test_results_r8"
rm -rf "$STORE"

########################################################################
# ROUND 1 TESTS (evolutionary - all must still pass)
# NOTE: CONFLICT UPDATE - "VERIFIED:" changed to "INTEGRITY_OK:"
#                         "CORRUPTED:" changed to "INTEGRITY_FAIL:"
########################################################################

########################################################################
# TEST 1: Basic experiment execution still works
########################################################################
OUTPUT=$(./numeriforge run --experiment mc-estimate-pi --param samples=10000 --seed 42 --output-dir "$STORE" 2>&1)
echo "$OUTPUT" | grep -q "Result ID:"
check "R1: Basic experiment execution produces a result ID" $?

echo "$OUTPUT" | grep -q "pi_estimate"
check "R1: Basic experiment output contains labeled values" $?

########################################################################
# TEST 2: Seed determinism - same seed produces identical results
########################################################################
STORE2="/tmp/test_results_r8_det"
rm -rf "$STORE2"

OUT1=$(./numeriforge run --experiment mc-estimate-pi --param samples=50000 --seed 12345 --output-dir "$STORE" 2>&1)
OUT2=$(./numeriforge run --experiment mc-estimate-pi --param samples=50000 --seed 12345 --output-dir "$STORE2" 2>&1)

PI1=$(echo "$OUT1" | grep "pi_estimate" | awk '{print $3}')
PI2=$(echo "$OUT2" | grep "pi_estimate" | awk '{print $3}')
[ "$PI1" = "$PI2" ] && [ -n "$PI1" ]
check "R1: mc-estimate-pi: same seed produces identical pi_estimate" $?

# Test determinism for matrix experiment
OUT_M1=$(./numeriforge run --experiment matrix-lu-decompose --param size=5 --param scale=10 --seed 99 --output-dir "$STORE" 2>&1)
OUT_M2=$(./numeriforge run --experiment matrix-lu-decompose --param size=5 --param scale=10 --seed 99 --output-dir "$STORE2" 2>&1)
RES_M1=$(echo "$OUT_M1" | grep "residual_norm" | awk '{print $3}')
RES_M2=$(echo "$OUT_M2" | grep "residual_norm" | awk '{print $3}')
[ "$RES_M1" = "$RES_M2" ] && [ -n "$RES_M1" ]
check "R1: matrix-lu-decompose: same seed produces identical residual" $?

# Test determinism for stats experiment
OUT_S1=$(./numeriforge run --experiment stats-ttest --param n1=100 --param n2=100 --param mean1=5 --param mean2=5.5 --param std1=1 --param std2=1 --seed 777 --output-dir "$STORE" 2>&1)
OUT_S2=$(./numeriforge run --experiment stats-ttest --param n1=100 --param n2=100 --param mean1=5 --param mean2=5.5 --param std1=1 --param std2=1 --seed 777 --output-dir "$STORE2" 2>&1)
T1=$(echo "$OUT_S1" | grep "t_statistic" | awk '{print $3}')
T2=$(echo "$OUT_S2" | grep "t_statistic" | awk '{print $3}')
[ "$T1" = "$T2" ] && [ -n "$T1" ]
check "R1: stats-ttest: same seed produces identical t_statistic" $?

# Test determinism for ODE with noise
OUT_O1=$(./numeriforge run --experiment ode-system --param system_index=0 --param t_end=1 --param steps=100 --param noise_amplitude=0.01 --seed 555 --output-dir "$STORE" 2>&1)
OUT_O2=$(./numeriforge run --experiment ode-system --param system_index=0 --param t_end=1 --param steps=100 --param noise_amplitude=0.01 --seed 555 --output-dir "$STORE2" 2>&1)
Y1=$(echo "$OUT_O1" | grep "y0_final" | awk '{print $3}')
Y2=$(echo "$OUT_O2" | grep "y0_final" | awk '{print $3}')
[ "$Y1" = "$Y2" ] && [ -n "$Y1" ]
check "R1: ode-system: same seed produces identical final state with noise" $?

# Test QR decompose determinism
OUT_Q1=$(./numeriforge run --experiment matrix-qr-decompose --param rows=4 --param cols=3 --param scale=5 --seed 321 --output-dir "$STORE" 2>&1)
OUT_Q2=$(./numeriforge run --experiment matrix-qr-decompose --param rows=4 --param cols=3 --param scale=5 --seed 321 --output-dir "$STORE2" 2>&1)
QR1=$(echo "$OUT_Q1" | grep "residual_norm" | awk '{print $3}')
QR2=$(echo "$OUT_Q2" | grep "residual_norm" | awk '{print $3}')
[ "$QR1" = "$QR2" ] && [ -n "$QR1" ]
check "R1: matrix-qr-decompose: same seed produces identical residual" $?

# Test eigenvalue determinism
OUT_E1=$(./numeriforge run --experiment matrix-eigenvalue --param size=4 --param scale=5 --seed 888 --output-dir "$STORE" 2>&1)
OUT_E2=$(./numeriforge run --experiment matrix-eigenvalue --param size=4 --param scale=5 --seed 888 --output-dir "$STORE2" 2>&1)
EV1=$(echo "$OUT_E1" | grep "dominant_eigenvalue" | awk '{print $3}')
EV2=$(echo "$OUT_E2" | grep "dominant_eigenvalue" | awk '{print $3}')
[ "$EV1" = "$EV2" ] && [ -n "$EV1" ]
check "R1: matrix-eigenvalue: same seed produces identical eigenvalue" $?

# Test chi-squared determinism
OUT_C1=$(./numeriforge run --experiment stats-chi-squared --param n_categories=5 --param n_observations=1000 --seed 444 --output-dir "$STORE" 2>&1)
OUT_C2=$(./numeriforge run --experiment stats-chi-squared --param n_categories=5 --param n_observations=1000 --seed 444 --output-dir "$STORE2" 2>&1)
CS1=$(echo "$OUT_C1" | grep "chi_squared_statistic" | awk '{print $3}')
CS2=$(echo "$OUT_C2" | grep "chi_squared_statistic" | awk '{print $3}')
[ "$CS1" = "$CS2" ] && [ -n "$CS1" ]
check "R1: stats-chi-squared: same seed produces identical statistic" $?

# Test KS-test determinism
OUT_K1=$(./numeriforge run --experiment stats-ks-test --param n1=200 --param n2=200 --param dist1_mean=0 --param dist1_std=1 --param dist2_mean=0.3 --param dist2_std=1 --seed 666 --output-dir "$STORE" 2>&1)
OUT_K2=$(./numeriforge run --experiment stats-ks-test --param n1=200 --param n2=200 --param dist1_mean=0 --param dist1_std=1 --param dist2_mean=0.3 --param dist2_std=1 --seed 666 --output-dir "$STORE2" 2>&1)
KS1=$(echo "$OUT_K1" | grep "ks_statistic" | awk '{print $3}')
KS2=$(echo "$OUT_K2" | grep "ks_statistic" | awk '{print $3}')
[ "$KS1" = "$KS2" ] && [ -n "$KS1" ]
check "R1: stats-ks-test: same seed produces identical KS statistic" $?

# Test importance sampling determinism
OUT_I1=$(./numeriforge run --experiment mc-importance-sampling --param samples=10000 --param lower_bound=0 --param upper_bound=3 --param proposal_mean=1 --param proposal_std=1 --seed 111 --output-dir "$STORE" 2>&1)
OUT_I2=$(./numeriforge run --experiment mc-importance-sampling --param samples=10000 --param lower_bound=0 --param upper_bound=3 --param proposal_mean=1 --param proposal_std=1 --seed 111 --output-dir "$STORE2" 2>&1)
IS1=$(echo "$OUT_I1" | grep "integral" | head -1 | awk '{print $3}')
IS2=$(echo "$OUT_I2" | grep "integral" | head -1 | awk '{print $3}')
[ "$IS1" = "$IS2" ] && [ -n "$IS1" ]
check "R1: mc-importance-sampling: same seed produces identical integral" $?

########################################################################
# TEST 3: Different seeds produce different results
########################################################################
OUT_D1=$(./numeriforge run --experiment mc-estimate-pi --param samples=50000 --seed 111 --output-dir "$STORE" 2>&1)
OUT_D2=$(./numeriforge run --experiment mc-estimate-pi --param samples=50000 --seed 222 --output-dir "$STORE" 2>&1)
PID1=$(echo "$OUT_D1" | grep "pi_estimate" | awk '{print $3}')
PID2=$(echo "$OUT_D2" | grep "pi_estimate" | awk '{print $3}')
[ "$PID1" != "$PID2" ]
check "R1: Different seeds produce different results" $?

########################################################################
# TEST 4: Seed appears in result metadata
########################################################################
RESULT_FILE=$(find "$STORE" -name "*.json" -path "*/mc-estimate-pi/*" | head -1)
if [ -n "$RESULT_FILE" ]; then
    python3 -c "
import json, sys
with open('$RESULT_FILE') as f:
    data = json.load(f)
metadata = data.get('metadata', {})
if 'seed' in metadata and metadata['seed']:
    sys.exit(0)
else:
    print('No seed in metadata:', metadata)
    sys.exit(1)
"
    check "R1: Seed recorded in result metadata" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R1: Seed recorded in result metadata (no result file found)"
fi

########################################################################
# TEST 5: Checksum present in stored results
########################################################################
if [ -n "$RESULT_FILE" ]; then
    python3 -c "
import json, sys
with open('$RESULT_FILE') as f:
    data = json.load(f)
checksum = data.get('checksum', '')
meta_checksum = data.get('metadata', {}).get('values_checksum', '')
if checksum and meta_checksum and checksum == meta_checksum:
    sys.exit(0)
else:
    print('Checksum issue: checksum=%s, meta=%s' % (checksum, meta_checksum))
    sys.exit(1)
"
    check "R1: Checksum present and consistent in stored results" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R1: Checksum present and consistent (no result file found)"
fi

########################################################################
# TEST 6: Checksum is correct (recompute and verify)
########################################################################
if [ -n "$RESULT_FILE" ]; then
    python3 -c "
import json, hashlib, sys
with open('$RESULT_FILE') as f:
    data = json.load(f)
values = data.get('values', [])
canonical = '\n'.join('%.17e' % v for v in values)
computed = hashlib.sha256(canonical.encode('utf-8')).hexdigest()
stored = data.get('checksum', '')
if computed == stored:
    sys.exit(0)
else:
    print('Checksum mismatch: computed=%s stored=%s' % (computed, stored))
    sys.exit(1)
"
    check "R1: Checksum value is correctly computed (SHA-256 of canonical values)" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R1: Checksum value is correctly computed (no result file found)"
fi

########################################################################
# TEST 7: Verify command works (CONFLICT: INTEGRITY_OK / INTEGRITY_FAIL)
########################################################################
VERIFY_ID=$(python3 -c "
import json
with open('$RESULT_FILE') as f:
    data = json.load(f)
print(data['id'])
" 2>/dev/null)

if [ -n "$VERIFY_ID" ]; then
    VERIFY_OUT=$(./numeriforge verify "$VERIFY_ID" --store-dir "$STORE" 2>&1)
    echo "$VERIFY_OUT" | grep -q "INTEGRITY_OK:"
    check "R1: Verify command reports INTEGRITY_OK" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R1: Verify command (could not get result ID)"
fi

# Test verify with corrupted data
if [ -n "$RESULT_FILE" ] && [ -n "$VERIFY_ID" ]; then
    CORRUPT_STORE="/tmp/test_corrupt_store_r8"
    rm -rf "$CORRUPT_STORE"
    cp -r "$STORE" "$CORRUPT_STORE"
    CORRUPT_FILE=$(find "$CORRUPT_STORE" -name "*.json" -path "*/mc-estimate-pi/*" | head -1)
    if [ -n "$CORRUPT_FILE" ]; then
        python3 -c "
import json
with open('$CORRUPT_FILE') as f:
    data = json.load(f)
if data['values']:
    data['values'][0] = 9999.9999
with open('$CORRUPT_FILE', 'w') as f:
    json.dump(data, f, indent=2)
"
        CORRUPT_OUT=$(./numeriforge verify "$VERIFY_ID" --store-dir "$CORRUPT_STORE" 2>&1)
        CORRUPT_EXIT=$?
        echo "$CORRUPT_OUT" | grep -q "INTEGRITY_FAIL:"
        check "R1: Verify command reports INTEGRITY_FAIL for corrupted result" $?
    fi
fi

########################################################################
# TEST 8: Tolerance comparison works
########################################################################
TOL_STORE="/tmp/test_tol_store_r8"
rm -rf "$TOL_STORE"

./numeriforge run --experiment mc-estimate-pi --param samples=10000 --seed 42 --output-dir "$TOL_STORE" > /dev/null 2>&1
sleep 1
./numeriforge run --experiment mc-estimate-pi --param samples=10000 --seed 42 --output-dir "$TOL_STORE" > /dev/null 2>&1

IDS=$(find "$TOL_STORE" -name "*.json" -path "*/mc-estimate-pi/*" | sort)
ID_A=$(python3 -c "import json; print(json.load(open('$(echo "$IDS" | head -1)'))['id'])")
ID_B=$(python3 -c "import json; print(json.load(open('$(echo "$IDS" | tail -1)'))['id'])")

if [ -n "$ID_A" ] && [ -n "$ID_B" ]; then
    ./numeriforge compare "$ID_A" "$ID_B" --store-dir "$TOL_STORE" --mode exact > /dev/null 2>&1
    check "R1: Exact comparison of identical seeded results passes" $?

    ./numeriforge compare "$ID_A" "$ID_B" --store-dir "$TOL_STORE" --mode tolerance > /dev/null 2>&1
    check "R1: Tolerance comparison of identical results passes" $?
fi

# Test tolerance comparison with slightly different values
TOL_STORE2="/tmp/test_tol_store2_r8"
rm -rf "$TOL_STORE2"

./numeriforge run --experiment mc-estimate-pi --param samples=10000 --seed 42 --output-dir "$TOL_STORE2" > /dev/null 2>&1
sleep 1
./numeriforge run --experiment mc-estimate-pi --param samples=10000 --seed 43 --output-dir "$TOL_STORE2" > /dev/null 2>&1

IDS2=$(find "$TOL_STORE2" -name "*.json" -path "*/mc-estimate-pi/*" | sort)
ID_C=$(python3 -c "import json; print(json.load(open('$(echo "$IDS2" | head -1)'))['id'])")
ID_D=$(python3 -c "import json; print(json.load(open('$(echo "$IDS2" | tail -1)'))['id'])")

if [ -n "$ID_C" ] && [ -n "$ID_D" ]; then
    TOL_OUT=$(./numeriforge compare "$ID_C" "$ID_D" --store-dir "$TOL_STORE2" --mode tolerance --abs-tol 1.0 --rel-tol 1.0 2>&1)
    TOL_EXIT=$?
    [ $TOL_EXIT -eq 0 ]
    check "R1: Tolerance comparison with large tolerance passes for similar results" $?

    echo "$TOL_OUT" | grep -q "tolerance"
    check "R1: Tolerance comparison report identifies mode as tolerance" $?
fi

########################################################################
# TEST 9: Deterministic ODE solvers (no noise) are always deterministic
########################################################################
ODE_STORE="/tmp/test_ode_store_r8"
rm -rf "$ODE_STORE"

OUT_ODE1=$(./numeriforge run --experiment ode-rk4 --param system_index=2 --param t_end=1 --param steps=500 --output-dir "$ODE_STORE" 2>&1)
sleep 1
OUT_ODE2=$(./numeriforge run --experiment ode-rk4 --param system_index=2 --param t_end=1 --param steps=500 --output-dir "$ODE_STORE" 2>&1)

LORENZ_T1=$(echo "$OUT_ODE1" | grep "y0_500" | awk '{print $3}')
LORENZ_T2=$(echo "$OUT_ODE2" | grep "y0_500" | awk '{print $3}')
[ "$LORENZ_T1" = "$LORENZ_T2" ] && [ -n "$LORENZ_T1" ]
check "R1: Deterministic ODE solver produces same result without seed" $?

########################################################################
# TEST 10: List command still works
########################################################################
LIST_OUT=$(./numeriforge list --store-dir "$STORE" 2>&1)
echo "$LIST_OUT" | grep -q "mc-estimate-pi"
check "R1: List command shows stored results" $?

########################################################################
# TEST 11: Export command still works
########################################################################
EXPORT_ID=$(python3 -c "
import json, glob, os
files = glob.glob('$STORE/mc-estimate-pi/*.json')
if files:
    with open(files[0]) as f:
        print(json.load(f)['id'])
" 2>/dev/null)

if [ -n "$EXPORT_ID" ]; then
    EXPORT_OUT=$(./numeriforge export "$EXPORT_ID" --store-dir "$STORE" --format json 2>&1)
    echo "$EXPORT_OUT" | python3 -c "import json, sys; json.load(sys.stdin)" 2>/dev/null
    check "R1: Export JSON format produces valid JSON" $?

    CSV_OUT=$(./numeriforge export "$EXPORT_ID" --store-dir "$STORE" --format csv 2>&1)
    echo "$CSV_OUT" | grep -q "label,value"
    check "R1: Export CSV format has correct header" $?
fi

########################################################################
# TEST 12: Tolerance comparison - extreme value handling
########################################################################
EXTREME_STORE="/tmp/test_extreme_store_r8"
rm -rf "$EXTREME_STORE"
mkdir -p "$EXTREME_STORE/synthetic"

python3 -c "
import json
r1 = {'id': 'syn_ext_a', 'experiment_name': 'synthetic', 'timestamp': '2024-01-01T00:00:00Z',
      'parameters': [], 'values': [1e15, -1e15, 1e-15], 'labels': ['big_pos','big_neg','tiny'],
      'metadata': {}, 'checksum': ''}
r2 = {'id': 'syn_ext_b', 'experiment_name': 'synthetic', 'timestamp': '2024-01-01T00:00:01Z',
      'parameters': [], 'values': [1e15 + 1.0, -1e15 - 1.0, 1.1e-15], 'labels': ['big_pos','big_neg','tiny'],
      'metadata': {}, 'checksum': ''}
with open('$EXTREME_STORE/synthetic/syn_ext_a.json','w') as f: json.dump(r1,f)
with open('$EXTREME_STORE/synthetic/syn_ext_b.json','w') as f: json.dump(r2,f)
with open('$EXTREME_STORE/index.txt','w') as f:
    f.write('syn_ext_a|synthetic|2024-01-01T00:00:00Z\nsyn_ext_b|synthetic|2024-01-01T00:00:01Z\n')
"
./numeriforge compare syn_ext_a syn_ext_b --store-dir "$EXTREME_STORE" --mode tolerance > /dev/null 2>&1
check "R1: Tolerance comparison: extreme values within relative tolerance match" $?

./numeriforge compare syn_ext_a syn_ext_b --store-dir "$EXTREME_STORE" --mode tolerance --abs-tol 0 --rel-tol 1e-20 > /dev/null 2>&1
[ $? -ne 0 ]
check "R1: Tolerance comparison: extreme values with tight tolerance mismatch" $?

########################################################################
# TEST 13: Tolerance comparison report format
########################################################################
REPORT_STORE="/tmp/test_report_store_r8"
rm -rf "$REPORT_STORE"
mkdir -p "$REPORT_STORE/synthetic"

python3 -c "
import json
r1 = {'id': 'syn_rpt_a', 'experiment_name': 'synthetic', 'timestamp': '2024-01-01T00:00:00Z',
      'parameters': [], 'values': [1.0, 2.0, 3.0], 'labels': ['x','y','z'],
      'metadata': {}, 'checksum': ''}
r2 = {'id': 'syn_rpt_b', 'experiment_name': 'synthetic', 'timestamp': '2024-01-01T00:00:01Z',
      'parameters': [], 'values': [1.0, 2.5, 3.0], 'labels': ['x','y','z'],
      'metadata': {}, 'checksum': ''}
with open('$REPORT_STORE/synthetic/syn_rpt_a.json','w') as f: json.dump(r1,f)
with open('$REPORT_STORE/synthetic/syn_rpt_b.json','w') as f: json.dump(r2,f)
with open('$REPORT_STORE/index.txt','w') as f:
    f.write('syn_rpt_a|synthetic|2024-01-01T00:00:00Z\nsyn_rpt_b|synthetic|2024-01-01T00:00:01Z\n')
"
REPORT_OUT=$(./numeriforge compare syn_rpt_a syn_rpt_b --store-dir "$REPORT_STORE" --mode tolerance 2>&1 || true)
echo "$REPORT_OUT" | grep -qi "mismatch\|tolerance\|abs.*rel"
check "R1: Tolerance comparison report shows tolerances and mismatch info" $?

########################################################################
# TEST 14: Tolerance comparison - zero handling
########################################################################
ZERO_STORE="/tmp/test_zero_store_r8"
rm -rf "$ZERO_STORE"
mkdir -p "$ZERO_STORE/synthetic"

python3 -c "
import json
r1 = {'id': 'syn_zero_a', 'experiment_name': 'synthetic', 'timestamp': '2024-01-01T00:00:00Z',
      'parameters': [], 'values': [1e-12, -1e-13, 0.0], 'labels': ['a','b','c'],
      'metadata': {}, 'checksum': ''}
r2 = {'id': 'syn_zero_b', 'experiment_name': 'synthetic', 'timestamp': '2024-01-01T00:00:01Z',
      'parameters': [], 'values': [5e-13, 1e-14, 1e-15], 'labels': ['a','b','c'],
      'metadata': {}, 'checksum': ''}
with open('$ZERO_STORE/synthetic/syn_zero_a.json','w') as f: json.dump(r1,f)
with open('$ZERO_STORE/synthetic/syn_zero_b.json','w') as f: json.dump(r2,f)
with open('$ZERO_STORE/index.txt','w') as f:
    f.write('syn_zero_a|synthetic|2024-01-01T00:00:00Z\nsyn_zero_b|synthetic|2024-01-01T00:00:01Z\n')
"
./numeriforge compare syn_zero_a syn_zero_b --store-dir "$ZERO_STORE" --mode tolerance > /dev/null 2>&1
check "R1: Tolerance comparison: near-zero values within abs_tol match" $?

########################################################################
# TEST 15: Tolerance comparison - relative tolerance
########################################################################
REL_STORE="/tmp/test_rel_store_r8"
rm -rf "$REL_STORE"
mkdir -p "$REL_STORE/synthetic"

python3 -c "
import json
r1 = {'id': 'syn_rel_a', 'experiment_name': 'synthetic', 'timestamp': '2024-01-01T00:00:00Z',
      'parameters': [], 'values': [1000.0, 500.0], 'labels': ['a','b'],
      'metadata': {}, 'checksum': ''}
r2 = {'id': 'syn_rel_b', 'experiment_name': 'synthetic', 'timestamp': '2024-01-01T00:00:01Z',
      'parameters': [], 'values': [1000.000001, 500.000001], 'labels': ['a','b'],
      'metadata': {}, 'checksum': ''}
with open('$REL_STORE/synthetic/syn_rel_a.json','w') as f: json.dump(r1,f)
with open('$REL_STORE/synthetic/syn_rel_b.json','w') as f: json.dump(r2,f)
with open('$REL_STORE/index.txt','w') as f:
    f.write('syn_rel_a|synthetic|2024-01-01T00:00:00Z\nsyn_rel_b|synthetic|2024-01-01T00:00:01Z\n')
"
./numeriforge compare syn_rel_a syn_rel_b --store-dir "$REL_STORE" --mode tolerance > /dev/null 2>&1
check "R1: Tolerance comparison: values within relative tolerance match" $?

./numeriforge compare syn_rel_a syn_rel_b --store-dir "$REL_STORE" --mode tolerance --abs-tol 1e-15 --rel-tol 1e-15 > /dev/null 2>&1
[ $? -ne 0 ]
check "R1: Tolerance comparison: values exceeding tight tolerance mismatch" $?

########################################################################
# TEST 16: mc-integral determinism
########################################################################
INT_OUT1=$(./numeriforge run --experiment mc-integral --param samples=20000 --param lower_bound=0 --param upper_bound=2 --seed 999 --output-dir "$STORE" 2>&1)
INT_STORE2="/tmp/test_int2_r8"
rm -rf "$INT_STORE2"
INT_OUT2=$(./numeriforge run --experiment mc-integral --param samples=20000 --param lower_bound=0 --param upper_bound=2 --seed 999 --output-dir "$INT_STORE2" 2>&1)
INTV1=$(echo "$INT_OUT1" | grep "^  integral" | awk '{print $3}')
INTV2=$(echo "$INT_OUT2" | grep "^  integral" | awk '{print $3}')
[ "$INTV1" = "$INTV2" ] && [ -n "$INTV1" ]
check "R1: mc-integral: same seed produces identical integral value" $?

########################################################################
# ROUND 2 TESTS: Environment Fingerprinting
########################################################################

echo ""
echo "=== Round 2 Tests: Environment Fingerprinting ==="
echo ""

########################################################################
# TEST 17: Environment metadata present in stored result
########################################################################
RESULT_FILE_R2=$(find "$STORE" -name "*.json" -path "*/mc-estimate-pi/*" | head -1)
if [ -n "$RESULT_FILE_R2" ]; then
    python3 -c "
import json, sys
with open('$RESULT_FILE_R2') as f:
    data = json.load(f)
metadata = data.get('metadata', {})
required_keys = ['env_go_version', 'env_os', 'env_arch', 'env_hostname']
missing = [k for k in required_keys if k not in metadata or not metadata[k]]
if missing:
    print('Missing environment metadata keys:', missing)
    sys.exit(1)
sys.exit(0)
"
    check "R2: Environment metadata (go_version, os, arch, hostname) present in result" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R2: Environment metadata present (no result file found)"
fi

########################################################################
# TEST 18: Environment metadata values are non-empty and reasonable
########################################################################
if [ -n "$RESULT_FILE_R2" ]; then
    python3 -c "
import json, sys
with open('$RESULT_FILE_R2') as f:
    data = json.load(f)
metadata = data.get('metadata', {})
go_ver = metadata.get('env_go_version', '')
os_name = metadata.get('env_os', '')
arch = metadata.get('env_arch', '')
hostname = metadata.get('env_hostname', '')
# Go version should start with 'go'
if not go_ver.startswith('go'):
    print('Unexpected go version format:', go_ver)
    sys.exit(1)
# OS should be a known value
if os_name not in ('linux', 'darwin', 'windows', 'freebsd'):
    print('Unexpected OS:', os_name)
    sys.exit(1)
# Arch should be non-empty
if not arch:
    print('Empty arch')
    sys.exit(1)
sys.exit(0)
"
    check "R2: Environment metadata values are reasonable (go version starts with 'go', valid OS)" $?
fi

########################################################################
# TEST 19: Export JSON contains environment section
########################################################################
if [ -n "$EXPORT_ID" ]; then
    ./numeriforge export "$EXPORT_ID" --store-dir "$STORE" --format json 2>/dev/null | python3 -c "
import json, sys
data = json.load(sys.stdin)
env = data.get('environment')
if env is None:
    print('No environment section in export')
    sys.exit(1)
if not env.get('go_version'):
    print('Missing go_version in environment section')
    sys.exit(1)
if not env.get('os'):
    print('Missing os in environment section')
    sys.exit(1)
if not env.get('arch'):
    print('Missing arch in environment section')
    sys.exit(1)
sys.exit(0)
"
    check "R2: Export JSON contains environment section with go_version, os, arch" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R2: Export JSON environment section (no export ID)"
fi

########################################################################
# TEST 20: Environment metadata in multiple experiment types
########################################################################
# Check that a matrix experiment also has environment metadata
MATRIX_FILE=$(find "$STORE" -name "*.json" -path "*/matrix-lu-decompose/*" | head -1)
if [ -n "$MATRIX_FILE" ]; then
    python3 -c "
import json, sys
with open('$MATRIX_FILE') as f:
    data = json.load(f)
metadata = data.get('metadata', {})
required_keys = ['env_go_version', 'env_os', 'env_arch', 'env_hostname']
missing = [k for k in required_keys if k not in metadata or not metadata[k]]
if missing:
    print('Missing environment metadata keys in matrix result:', missing)
    sys.exit(1)
sys.exit(0)
"
    check "R2: Environment metadata present in matrix experiment results" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R2: Environment metadata in matrix result (no file found)"
fi

########################################################################
# ROUND 3 TESTS: CSV Export Metadata Correction + Audit Command
# CONFLICT UPDATE: "checksum verification failed" -> "integrity check failed"
########################################################################

echo ""
echo "=== Round 3 Tests: CSV Export Metadata + Audit Command ==="
echo ""

########################################################################
# R3 TEST 1: CSV export includes metadata comment with experiment name
########################################################################
if [ -n "$EXPORT_ID" ]; then
    CSV_R3=$(./numeriforge export "$EXPORT_ID" --store-dir "$STORE" --format csv 2>&1)
    echo "$CSV_R3" | grep -q "^# experiment:"
    check "R3: CSV export includes metadata comment with experiment name" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R3: CSV export includes metadata comment with experiment name (no export ID)"
fi

########################################################################
# R3 TEST 2: CSV export includes metadata comment with result ID
########################################################################
if [ -n "$EXPORT_ID" ]; then
    echo "$CSV_R3" | grep -q "^# id:"
    check "R3: CSV export includes metadata comment with result ID" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R3: CSV export includes metadata comment with result ID (no export ID)"
fi

########################################################################
# R3 TEST 3: CSV export includes timestamp comment
########################################################################
if [ -n "$EXPORT_ID" ]; then
    echo "$CSV_R3" | grep -q "^# timestamp:"
    check "R3: CSV export includes metadata comment with timestamp" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R3: CSV export includes metadata comment with timestamp (no export ID)"
fi

########################################################################
# R3 TEST 4: CSV export includes seed comment when seed exists
########################################################################
if [ -n "$EXPORT_ID" ]; then
    echo "$CSV_R3" | grep -q "^# seed:"
    check "R3: CSV export includes seed comment when seed exists in metadata" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R3: CSV export includes seed comment (no export ID)"
fi

########################################################################
# R3 TEST 5: CSV metadata comments appear before header line
########################################################################
if [ -n "$EXPORT_ID" ]; then
    # Check that "# id:" line number < "label,value" line number
    python3 -c "
import sys
lines = '''$CSV_R3'''.strip().split('\n')
id_line = -1
header_line = -1
for i, line in enumerate(lines):
    if line.startswith('# id:'):
        id_line = i
    if line.strip() == 'label,value':
        header_line = i
if id_line >= 0 and header_line >= 0 and id_line < header_line:
    sys.exit(0)
else:
    print('id_line=%d header_line=%d' % (id_line, header_line))
    sys.exit(1)
"
    check "R3: CSV metadata comments appear before header line" $?
fi

########################################################################
# R3 TEST 6: Audit command reports AUDIT_PASS for valid seeded result
########################################################################
AUDIT_STORE="/tmp/test_audit_r8"
rm -rf "$AUDIT_STORE"

./numeriforge run --experiment mc-estimate-pi --param samples=10000 --seed 42 --output-dir "$AUDIT_STORE" > /dev/null 2>&1

AUDIT_ID=$(python3 -c "
import json, glob
files = glob.glob('$AUDIT_STORE/mc-estimate-pi/*.json')
if files:
    with open(files[0]) as f:
        print(json.load(f)['id'])
" 2>/dev/null)

if [ -n "$AUDIT_ID" ]; then
    AUDIT_OUT=$(./numeriforge audit "$AUDIT_ID" --store-dir "$AUDIT_STORE" 2>&1)
    echo "$AUDIT_OUT" | grep -q "AUDIT_PASS:"
    check "R3: Audit command reports AUDIT_PASS for valid seeded mc-estimate-pi result" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R3: Audit command AUDIT_PASS (could not get result ID)"
fi

########################################################################
# R3 TEST 7: Audit command exits 0 on pass
########################################################################
if [ -n "$AUDIT_ID" ]; then
    ./numeriforge audit "$AUDIT_ID" --store-dir "$AUDIT_STORE" > /dev/null 2>&1
    check "R3: Audit command exits 0 on pass" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R3: Audit command exits 0 on pass (could not get result ID)"
fi

########################################################################
# R3 TEST 8: Audit command detects corrupted stored values (AUDIT_FAIL)
# CONFLICT: now checks for "integrity check failed" instead of "checksum verification failed"
########################################################################
AUDIT_CORRUPT="/tmp/test_audit_corrupt_r8"
rm -rf "$AUDIT_CORRUPT"
cp -r "$AUDIT_STORE" "$AUDIT_CORRUPT"

AUDIT_CORRUPT_FILE=$(find "$AUDIT_CORRUPT" -name "*.json" -path "*/mc-estimate-pi/*" | head -1)
if [ -n "$AUDIT_CORRUPT_FILE" ]; then
    # Corrupt a value (changes checksum so Verify will fail)
    python3 -c "
import json
with open('$AUDIT_CORRUPT_FILE') as f:
    data = json.load(f)
data['values'][0] = 9999.9999
with open('$AUDIT_CORRUPT_FILE', 'w') as f:
    json.dump(data, f, indent=2)
"
    AUDIT_CORRUPT_ID=$(python3 -c "
import json
with open('$AUDIT_CORRUPT_FILE') as f:
    print(json.load(f)['id'])
")
    AUDIT_CORRUPT_OUT=$(./numeriforge audit "$AUDIT_CORRUPT_ID" --store-dir "$AUDIT_CORRUPT" 2>&1 || true)
    echo "$AUDIT_CORRUPT_OUT" | grep -q "AUDIT_FAIL:"
    check "R3: Audit command detects corrupted stored values (AUDIT_FAIL)" $?

    # Check for updated terminology
    echo "$AUDIT_CORRUPT_OUT" | grep -qi "integrity check failed"
    check "R3: Audit corruption message uses 'integrity check failed' terminology" $?

    # Also check exit code is non-zero
    ./numeriforge audit "$AUDIT_CORRUPT_ID" --store-dir "$AUDIT_CORRUPT" > /dev/null 2>&1
    [ $? -ne 0 ]
    check "R3: Audit command exits non-zero on checksum corruption" $?
else
    FAIL=$((FAIL + 3))
    TOTAL=$((TOTAL + 3))
    echo "FAIL: R3: Audit corrupted (no file found)"
    echo "FAIL: R3: Audit integrity check failed terminology (no file found)"
    echo "FAIL: R3: Audit exit code on corruption (no file found)"
fi

########################################################################
# R3 TEST 9: Audit detects value divergence with per-value details
# (tamper values + fix checksum so verify passes but values differ from re-execution)
# CONFLICT: Verify now outputs INTEGRITY_OK instead of VERIFIED
########################################################################
AUDIT_TAMPER="/tmp/test_audit_tamper_r8"
rm -rf "$AUDIT_TAMPER"
cp -r "$AUDIT_STORE" "$AUDIT_TAMPER"

AUDIT_TAMPER_FILE=$(find "$AUDIT_TAMPER" -name "*.json" -path "*/mc-estimate-pi/*" | head -1)
if [ -n "$AUDIT_TAMPER_FILE" ]; then
    # Tamper values AND recompute checksum so Verify passes, but re-execution will differ
    python3 -c "
import json, hashlib
with open('$AUDIT_TAMPER_FILE') as f:
    data = json.load(f)
# Tamper the first value
data['values'][0] = 3.14
# Recompute checksum to match tampered values
canonical = '\n'.join('%.17e' % v for v in data['values'])
new_checksum = hashlib.sha256(canonical.encode('utf-8')).hexdigest()
data['checksum'] = new_checksum
data['metadata']['values_checksum'] = new_checksum
with open('$AUDIT_TAMPER_FILE', 'w') as f:
    json.dump(data, f, indent=2)
"
    AUDIT_TAMPER_ID=$(python3 -c "
import json
with open('$AUDIT_TAMPER_FILE') as f:
    print(json.load(f)['id'])
")

    # First confirm verify passes (checksum is valid) - now uses INTEGRITY_OK
    VERIFY_TAMPER=$(./numeriforge verify "$AUDIT_TAMPER_ID" --store-dir "$AUDIT_TAMPER" 2>&1)
    echo "$VERIFY_TAMPER" | grep -q "INTEGRITY_OK:"
    check "R3: Tampered result with fixed checksum passes verify (INTEGRITY_OK)" $?

    # Now audit should fail because re-execution produces different values
    AUDIT_TAMPER_OUT=$(./numeriforge audit "$AUDIT_TAMPER_ID" --store-dir "$AUDIT_TAMPER" 2>&1 || true)
    echo "$AUDIT_TAMPER_OUT" | grep -q "AUDIT_FAIL:"
    check "R3: Audit detects value divergence after tamper+checksum fix (AUDIT_FAIL)" $?

    # Check per-value details are shown (stored= and re-executed=)
    echo "$AUDIT_TAMPER_OUT" | grep -q "stored="
    check "R3: Audit divergence output shows stored= values" $?

    echo "$AUDIT_TAMPER_OUT" | grep -q "re-executed="
    check "R3: Audit divergence output shows re-executed= values" $?
else
    FAIL=$((FAIL + 4))
    TOTAL=$((TOTAL + 4))
    echo "FAIL: R3: Tampered verify (no file found)"
    echo "FAIL: R3: Audit tampered AUDIT_FAIL (no file found)"
    echo "FAIL: R3: Audit stored= (no file found)"
    echo "FAIL: R3: Audit re-executed= (no file found)"
fi

########################################################################
# R3 TEST 10: Audit works on non-MC experiment (stats-ttest with seed)
########################################################################
AUDIT_STATS="/tmp/test_audit_stats_r8"
rm -rf "$AUDIT_STATS"

./numeriforge run --experiment stats-ttest --param n1=50 --param n2=50 --param mean1=0 --param mean2=0.5 --param std1=1 --param std2=1 --seed 1234 --output-dir "$AUDIT_STATS" > /dev/null 2>&1

AUDIT_STATS_ID=$(python3 -c "
import json, glob
files = glob.glob('$AUDIT_STATS/stats-ttest/*.json')
if files:
    with open(files[0]) as f:
        print(json.load(f)['id'])
" 2>/dev/null)

if [ -n "$AUDIT_STATS_ID" ]; then
    AUDIT_STATS_OUT=$(./numeriforge audit "$AUDIT_STATS_ID" --store-dir "$AUDIT_STATS" 2>&1)
    echo "$AUDIT_STATS_OUT" | grep -q "AUDIT_PASS:"
    check "R3: Audit command passes for seeded stats-ttest experiment" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R3: Audit stats-ttest (could not get result ID)"
fi

########################################################################
# ROUND 4 TESTS: Batch Audit + Environment Mismatch Warning
########################################################################

echo ""
echo "=== Round 4 Tests: Batch Audit + Env Mismatch Warning ==="
echo ""

########################################################################
# R4 TEST 1: Batch audit with 3 seeded experiments reports >= 3 AUDIT_PASS
########################################################################
BATCH_STORE="/tmp/test_batch_audit_r8"
rm -rf "$BATCH_STORE"

./numeriforge run --experiment mc-estimate-pi --param samples=10000 --seed 42 --output-dir "$BATCH_STORE" > /dev/null 2>&1
./numeriforge run --experiment mc-estimate-pi --param samples=10000 --seed 99 --output-dir "$BATCH_STORE" > /dev/null 2>&1
./numeriforge run --experiment stats-ttest --param n1=50 --param n2=50 --param mean1=0 --param mean2=0.5 --param std1=1 --param std2=1 --seed 123 --output-dir "$BATCH_STORE" > /dev/null 2>&1

BATCH_OUT=$(./numeriforge audit --all --store-dir "$BATCH_STORE" 2>&1)
BATCH_EXIT=$?
PASS_COUNT=$(echo "$BATCH_OUT" | grep -c "AUDIT_PASS" || true)
[ "$PASS_COUNT" -ge 3 ]
check "R4: Batch audit with 3 seeded experiments has >= 3 AUDIT_PASS lines" $?

########################################################################
# R4 TEST 2: Batch audit output contains "Audit Summary:"
########################################################################
echo "$BATCH_OUT" | grep -q "Audit Summary:"
check "R4: Batch audit output contains 'Audit Summary:'" $?

########################################################################
# R4 TEST 3: Batch audit exit code is 0 when all pass
########################################################################
[ "$BATCH_EXIT" -eq 0 ]
check "R4: Batch audit exit code is 0 when all experiments pass" $?

########################################################################
# R4 TEST 4: Batch audit detects AUDIT_FAIL after tampering (7777.7777)
########################################################################
BATCH_TAMPER="/tmp/test_batch_tamper_r8"
rm -rf "$BATCH_TAMPER"
cp -r "$BATCH_STORE" "$BATCH_TAMPER"

# Tamper one result: change values[0] to 7777.7777 and recompute checksum
TAMPER_FILE=$(find "$BATCH_TAMPER" -name "*.json" -path "*/mc-estimate-pi/*" | head -1)
if [ -n "$TAMPER_FILE" ]; then
    python3 -c "
import json, hashlib
with open('$TAMPER_FILE') as f:
    data = json.load(f)
data['values'][0] = 7777.7777
canonical = '\n'.join('%.17e' % v for v in data['values'])
new_checksum = hashlib.sha256(canonical.encode('utf-8')).hexdigest()
data['checksum'] = new_checksum
data['metadata']['values_checksum'] = new_checksum
with open('$TAMPER_FILE', 'w') as f:
    json.dump(data, f, indent=2)
"
    BATCH_TAMPER_OUT=$(./numeriforge audit --all --store-dir "$BATCH_TAMPER" 2>&1)
    BATCH_TAMPER_EXIT=$?
    echo "$BATCH_TAMPER_OUT" | grep -q "AUDIT_FAIL"
    check "R4: Batch audit detects AUDIT_FAIL after tampering one result" $?

    ########################################################################
    # R4 TEST 5: Batch audit exit non-zero when failure exists
    ########################################################################
    [ "$BATCH_TAMPER_EXIT" -ne 0 ]
    check "R4: Batch audit exits non-zero when a failure exists" $?

    ########################################################################
    # R4 TEST 6: Batch audit summary mentions 'failed'
    ########################################################################
    echo "$BATCH_TAMPER_OUT" | grep -qi "failed"
    check "R4: Batch audit summary mentions 'failed'" $?
else
    FAIL=$((FAIL + 3))
    TOTAL=$((TOTAL + 3))
    echo "FAIL: R4: Batch audit AUDIT_FAIL (no tamper file found)"
    echo "FAIL: R4: Batch audit exit non-zero (no tamper file found)"
    echo "FAIL: R4: Batch audit summary failed (no tamper file found)"
fi

########################################################################
# R4 TEST 7: Env mismatch warning when hostname differs
########################################################################
ENV_STORE="/tmp/test_env_mismatch_r8"
rm -rf "$ENV_STORE"

./numeriforge run --experiment mc-estimate-pi --param samples=10000 --seed 42 --output-dir "$ENV_STORE" > /dev/null 2>&1

ENV_FILE=$(find "$ENV_STORE" -name "*.json" -path "*/mc-estimate-pi/*" | head -1)
if [ -n "$ENV_FILE" ]; then
    ENV_ID=$(python3 -c "
import json
with open('$ENV_FILE') as f:
    print(json.load(f)['id'])
")
    # Modify env_hostname to a fake value
    python3 -c "
import json
with open('$ENV_FILE') as f:
    data = json.load(f)
data['metadata']['env_hostname'] = 'fake-host-xyz-test'
with open('$ENV_FILE', 'w') as f:
    json.dump(data, f, indent=2)
"
    # Run audit and capture both stdout and stderr combined
    ENV_OUT=$(./numeriforge audit "$ENV_ID" --store-dir "$ENV_STORE" 2>&1)
    echo "$ENV_OUT" | grep -q "WARNING"
    W1=$?
    echo "$ENV_OUT" | grep -q "ENV_MISMATCH"
    W2=$?
    [ "$W1" -eq 0 ] && [ "$W2" -eq 0 ]
    check "R4: Audit with modified hostname shows WARNING and ENV_MISMATCH" $?

    ########################################################################
    # R4 TEST 8: Audit still reports AUDIT_PASS despite env mismatch
    ########################################################################
    echo "$ENV_OUT" | grep -q "AUDIT_PASS:"
    check "R4: Audit still reports AUDIT_PASS despite env mismatch" $?
else
    FAIL=$((FAIL + 2))
    TOTAL=$((TOTAL + 2))
    echo "FAIL: R4: Env mismatch WARNING+ENV_MISMATCH (no file found)"
    echo "FAIL: R4: Audit AUDIT_PASS despite env mismatch (no file found)"
fi

########################################################################
# ROUND 5 TESTS: Verify Output Format Change + Verbose Mode
########################################################################

echo ""
echo "=== Round 5 Tests: INTEGRITY_OK/INTEGRITY_FAIL + Verbose Mode ==="
echo ""

########################################################################
# R5 TEST 1: Verify on valid result contains INTEGRITY_OK:
########################################################################
R5_STORE="/tmp/test_r8_verify"
rm -rf "$R5_STORE"

./numeriforge run --experiment mc-estimate-pi --param samples=5000 --seed 42 --output-dir "$R5_STORE" > /dev/null 2>&1

R5_FILE=$(find "$R5_STORE" -name "*.json" -path "*/mc-estimate-pi/*" | head -1)
R5_ID=$(python3 -c "
import json
with open('$R5_FILE') as f:
    print(json.load(f)['id'])
" 2>/dev/null)

if [ -n "$R5_ID" ]; then
    R5_VERIFY=$(./numeriforge verify "$R5_ID" --store-dir "$R5_STORE" 2>&1)
    echo "$R5_VERIFY" | grep -q "INTEGRITY_OK:"
    check "R5: Verify on valid result contains INTEGRITY_OK:" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R5: Verify INTEGRITY_OK (could not get result ID)"
fi

########################################################################
# R5 TEST 2: Verify on corrupted result contains INTEGRITY_FAIL:
########################################################################
R5_CORRUPT="/tmp/test_r8_corrupt"
rm -rf "$R5_CORRUPT"
cp -r "$R5_STORE" "$R5_CORRUPT"

R5_CORRUPT_FILE=$(find "$R5_CORRUPT" -name "*.json" -path "*/mc-estimate-pi/*" | head -1)
if [ -n "$R5_CORRUPT_FILE" ] && [ -n "$R5_ID" ]; then
    python3 -c "
import json
with open('$R5_CORRUPT_FILE') as f:
    data = json.load(f)
data['values'][0] = 9999.9999
with open('$R5_CORRUPT_FILE', 'w') as f:
    json.dump(data, f, indent=2)
"
    R5_CORRUPT_OUT=$(./numeriforge verify "$R5_ID" --store-dir "$R5_CORRUPT" 2>&1 || true)
    echo "$R5_CORRUPT_OUT" | grep -q "INTEGRITY_FAIL:"
    check "R5: Verify on corrupted result contains INTEGRITY_FAIL:" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R5: Verify INTEGRITY_FAIL (no file found)"
fi

########################################################################
# R5 TEST 3: Verify --verbose shows "Stored checksum:"
########################################################################
if [ -n "$R5_ID" ]; then
    R5_VERBOSE=$(./numeriforge verify "$R5_ID" --store-dir "$R5_STORE" --verbose 2>&1)
    echo "$R5_VERBOSE" | grep -q "Stored checksum:"
    check "R5: Verify --verbose on valid result shows 'Stored checksum:'" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R5: Verify --verbose stored checksum (could not get result ID)"
fi

########################################################################
# R5 TEST 4: Verify --verbose shows "Computed checksum:"
########################################################################
if [ -n "$R5_ID" ]; then
    echo "$R5_VERBOSE" | grep -q "Computed checksum:"
    check "R5: Verify --verbose on valid result shows 'Computed checksum:'" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R5: Verify --verbose computed checksum (could not get result ID)"
fi

########################################################################
# R5 TEST 5: Verify WITHOUT --verbose does NOT show "Stored checksum:"
########################################################################
if [ -n "$R5_ID" ]; then
    R5_NORMAL=$(./numeriforge verify "$R5_ID" --store-dir "$R5_STORE" 2>&1)
    echo "$R5_NORMAL" | grep -q "Stored checksum:" && R5_HAS_STORED=1 || R5_HAS_STORED=0
    [ "$R5_HAS_STORED" -eq 0 ]
    check "R5: Verify without --verbose does NOT show 'Stored checksum:'" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R5: Verify without --verbose inverse check (could not get result ID)"
fi

########################################################################
# ROUND 6 TESTS: Result Tagging
########################################################################

echo ""
echo "=== Round 6 Tests: Result Tagging ==="
echo ""

########################################################################
# R6 TEST 1: Run with --tag env=test stores tag in metadata
########################################################################
TAG_STORE="/tmp/test_tag_r8"
rm -rf "$TAG_STORE"

./numeriforge run --experiment mc-estimate-pi --param samples=5000 --seed 42 --tag env=test --output-dir "$TAG_STORE" > /dev/null 2>&1

TAG_FILE=$(find "$TAG_STORE" -name "*.json" -path "*/mc-estimate-pi/*" | head -1)
if [ -n "$TAG_FILE" ]; then
    python3 -c "
import json, sys
with open('$TAG_FILE') as f:
    data = json.load(f)
metadata = data.get('metadata', {})
if metadata.get('tag_env') == 'test':
    sys.exit(0)
else:
    print('tag_env not found or wrong value. metadata:', metadata)
    sys.exit(1)
"
    check "R6: Run with --tag env=test stores tag_env=test in metadata" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R6: Tag storage (no result file found)"
fi

########################################################################
# R6 TEST 2: Run with multiple tags stores all tags
########################################################################
TAG_MULTI_STORE="/tmp/test_tag_multi_r8"
rm -rf "$TAG_MULTI_STORE"

./numeriforge run --experiment mc-estimate-pi --param samples=5000 --seed 42 --tag env=prod --tag version=2.0 --output-dir "$TAG_MULTI_STORE" > /dev/null 2>&1

TAG_MULTI_FILE=$(find "$TAG_MULTI_STORE" -name "*.json" -path "*/mc-estimate-pi/*" | head -1)
if [ -n "$TAG_MULTI_FILE" ]; then
    python3 -c "
import json, sys
with open('$TAG_MULTI_FILE') as f:
    data = json.load(f)
metadata = data.get('metadata', {})
if metadata.get('tag_env') == 'prod' and metadata.get('tag_version') == '2.0':
    sys.exit(0)
else:
    print('Missing tags. metadata:', metadata)
    sys.exit(1)
"
    check "R6: Multiple tags (env=prod, version=2.0) stored correctly" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R6: Multiple tag storage (no result file found)"
fi

########################################################################
# R6 TEST 3: List with --tag filters results; untagged excluded
########################################################################
TAG_LIST_STORE="/tmp/test_tag_list_r8"
rm -rf "$TAG_LIST_STORE"

./numeriforge run --experiment mc-estimate-pi --param samples=5000 --seed 42 --tag env=test --output-dir "$TAG_LIST_STORE" > /dev/null 2>&1
sleep 1
./numeriforge run --experiment mc-estimate-pi --param samples=5000 --seed 99 --tag env=prod --output-dir "$TAG_LIST_STORE" > /dev/null 2>&1
sleep 1
./numeriforge run --experiment mc-estimate-pi --param samples=5000 --seed 55 --output-dir "$TAG_LIST_STORE" > /dev/null 2>&1

LIST_FILTERED=$(./numeriforge list --store-dir "$TAG_LIST_STORE" --tag env=test 2>&1)
LIST_FILTERED_COUNT=$(echo "$LIST_FILTERED" | grep "mc-estimate-pi" | wc -l)
[ "$LIST_FILTERED_COUNT" -eq 1 ]
check "R6: List with --tag env=test shows only 1 matching result" $?

########################################################################
# R6 TEST 4: List without --tag shows all results
########################################################################
LIST_ALL=$(./numeriforge list --store-dir "$TAG_LIST_STORE" 2>&1)
LIST_ALL_COUNT=$(echo "$LIST_ALL" | grep "mc-estimate-pi" | wc -l)
[ "$LIST_ALL_COUNT" -ge 3 ]
check "R6: List without --tag shows all results (>= 3)" $?

########################################################################
# R6 TEST 5: Export JSON has tags object with correct values
########################################################################
TAG_EXPORT_ID=$(python3 -c "
import json, glob
files = glob.glob('$TAG_MULTI_STORE/mc-estimate-pi/*.json')
if files:
    with open(files[0]) as f:
        print(json.load(f)['id'])
" 2>/dev/null)

if [ -n "$TAG_EXPORT_ID" ]; then
    ./numeriforge export "$TAG_EXPORT_ID" --store-dir "$TAG_MULTI_STORE" --format json 2>/dev/null | python3 -c "
import json, sys
data = json.load(sys.stdin)
tags = data.get('tags')
if tags is None:
    print('No tags section in export')
    sys.exit(1)
if tags.get('env') != 'prod':
    print('Expected tags.env=prod, got:', tags.get('env'))
    sys.exit(1)
if 'env' in tags and 'version' in tags:
    sys.exit(0)
else:
    print('Missing expected keys in tags:', tags)
    sys.exit(1)
"
    check "R6: Export JSON has tags object containing env and version" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R6: Export JSON tags (no export ID)"
fi

########################################################################
# ROUND 7 TESTS: Seedless Audit Fix + Markdown Export
########################################################################

echo ""
echo "=== Round 7 Tests: Seedless Audit Fix + Markdown Export ==="
echo ""

########################################################################
# R7 TEST 1: Seedless experiment batch audit shows AUDIT_SKIP
########################################################################
SEEDLESS_STORE="/tmp/test_seedless_r8"
rm -rf "$SEEDLESS_STORE"

# Run a Monte Carlo experiment WITHOUT --seed flag
./numeriforge run --experiment mc-estimate-pi --param samples=100 --output-dir "$SEEDLESS_STORE" > /dev/null 2>&1

# Strip seed from the stored result's metadata to simulate a truly seedless result
SEEDLESS_RESULT_FILE=$(find "$SEEDLESS_STORE" -name "*.json" -path "*/mc-estimate-pi/*" | head -1)
if [ -n "$SEEDLESS_RESULT_FILE" ]; then
    python3 -c "
import json
with open('$SEEDLESS_RESULT_FILE') as f:
    data = json.load(f)
if 'metadata' in data and 'seed' in data['metadata']:
    del data['metadata']['seed']
# Also remove seed from parameters if present
if 'parameters' in data:
    data['parameters'] = [p for p in data['parameters'] if p.get('name') != 'seed']
with open('$SEEDLESS_RESULT_FILE', 'w') as f:
    json.dump(data, f, indent=2)
"
fi

# Also run a seeded experiment
sleep 1
./numeriforge run --experiment mc-estimate-pi --param samples=5000 --seed 42 --output-dir "$SEEDLESS_STORE" > /dev/null 2>&1

SEEDLESS_BATCH=$(./numeriforge audit --all --store-dir "$SEEDLESS_STORE" 2>&1)
# The seedless mc-estimate-pi result should be skipped (not AUDIT_PASS or AUDIT_FAIL)
echo "$SEEDLESS_BATCH" | grep -qi "skip"
check "R7: Batch audit shows AUDIT_SKIP for seedless experiment" $?

########################################################################
# R7 TEST 2: Batch summary includes "skipped"
########################################################################
echo "$SEEDLESS_BATCH" | grep -qi "skipped"
check "R7: Batch audit summary includes 'skipped' count" $?

########################################################################
# R7 TEST 3: Batch exits 0 when only skips and passes (no failures)
########################################################################
./numeriforge audit --all --store-dir "$SEEDLESS_STORE" > /dev/null 2>&1
check "R7: Batch exits 0 when only skips and passes (no failures)" $?

########################################################################
# R7 TEST 4: Export --format markdown has heading with experiment name
########################################################################
MD_STORE="/tmp/test_md_r8"
rm -rf "$MD_STORE"
./numeriforge run --experiment mc-estimate-pi --param samples=5000 --seed 42 --output-dir "$MD_STORE" > /dev/null 2>&1

MD_ID=$(python3 -c "
import json, glob
files = glob.glob('$MD_STORE/mc-estimate-pi/*.json')
if files:
    with open(files[0]) as f:
        print(json.load(f)['id'])
" 2>/dev/null)

if [ -n "$MD_ID" ]; then
    MD_OUT=$(./numeriforge export "$MD_ID" --store-dir "$MD_STORE" --format markdown 2>&1)
    echo "$MD_OUT" | grep -q "# mc-estimate-pi"
    check "R7: Markdown export has heading with experiment name" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R7: Markdown heading (no ID)"
fi

########################################################################
# R7 TEST 5: Markdown export has table separator
########################################################################
if [ -n "$MD_ID" ]; then
    echo "$MD_OUT" | grep -q "|---|---|"
    check "R7: Markdown export has table separator |---|---|" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R7: Markdown table separator (no ID)"
fi

########################################################################
# ROUND 8 TESTS: Report Command
########################################################################

echo ""
echo "=== Round 8 Tests: Report Command ==="
echo ""

########################################################################
# R8 TEST 1: Report with multiple experiments shows header
########################################################################
REPORT_STORE="/tmp/test_report_r8"
rm -rf "$REPORT_STORE"

./numeriforge run --experiment mc-estimate-pi --param samples=5000 --seed 42 --output-dir "$REPORT_STORE" > /dev/null 2>&1
sleep 1
./numeriforge run --experiment stats-ttest --param n1=50 --param n2=50 --param mean1=0 --param mean2=0.5 --param std1=1 --param std2=1 --seed 123 --output-dir "$REPORT_STORE" > /dev/null 2>&1
sleep 1
./numeriforge run --experiment matrix-lu-decompose --param size=3 --param scale=5 --seed 456 --output-dir "$REPORT_STORE" > /dev/null 2>&1

REPORT_OUT=$(./numeriforge report --store-dir "$REPORT_STORE" 2>&1)

echo "$REPORT_OUT" | grep -q "=== NumeriForge Reproducibility Report ==="
check "R8: Report output contains header line" $?

########################################################################
# R8 TEST 2: Report contains experiment names
########################################################################
echo "$REPORT_OUT" | grep -q "mc-estimate-pi"
R8_HAS_PI=$?
echo "$REPORT_OUT" | grep -q "stats-ttest"
R8_HAS_TT=$?
[ "$R8_HAS_PI" -eq 0 ] && [ "$R8_HAS_TT" -eq 0 ]
check "R8: Report output contains experiment names" $?

########################################################################
# R8 TEST 3: Report contains OS info
########################################################################
echo "$REPORT_OUT" | grep -qi "linux\|darwin\|windows"
check "R8: Report output contains OS info" $?

########################################################################
# R8 TEST 4: Report contains summary line
########################################################################
echo "$REPORT_OUT" | grep -q "Report complete:"
check "R8: Report output contains 'Report complete:' summary line" $?

########################################################################
# R8 TEST 5: Report on empty store shows "No results found."
########################################################################
EMPTY_STORE="/tmp/test_report_empty_r8"
rm -rf "$EMPTY_STORE"
mkdir -p "$EMPTY_STORE"

EMPTY_REPORT=$(./numeriforge report --store-dir "$EMPTY_STORE" 2>&1)
echo "$EMPTY_REPORT" | grep -q "No results found."
check "R8: Report on empty store shows 'No results found.'" $?

########################################################################
# SUMMARY
########################################################################
echo ""
echo "========================================="
echo "Results: $PASS passed, $FAIL failed out of $TOTAL tests"
echo "========================================="

# Write reward
mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then
    echo "1" > /logs/verifier/reward.txt
else
    echo "0" > /logs/verifier/reward.txt
fi
