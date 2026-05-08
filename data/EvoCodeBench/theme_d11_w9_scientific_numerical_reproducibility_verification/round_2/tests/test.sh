#!/bin/bash
# Round 2 test: Environment fingerprinting
# Includes ALL round 1 tests (evolutionary) plus new round 2 tests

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

STORE="/tmp/test_results_r2"
rm -rf "$STORE"

########################################################################
# ROUND 1 TESTS (evolutionary - all must still pass)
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
STORE2="/tmp/test_results_r2_det"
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
# TEST 7: Verify command works
########################################################################
VERIFY_ID=$(python3 -c "
import json
with open('$RESULT_FILE') as f:
    data = json.load(f)
print(data['id'])
" 2>/dev/null)

if [ -n "$VERIFY_ID" ]; then
    VERIFY_OUT=$(./numeriforge verify "$VERIFY_ID" --store-dir "$STORE" 2>&1)
    echo "$VERIFY_OUT" | grep -q "VERIFIED:"
    check "R1: Verify command reports VERIFIED for valid result" $?
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: R1: Verify command (could not get result ID)"
fi

# Test verify with corrupted data
if [ -n "$RESULT_FILE" ] && [ -n "$VERIFY_ID" ]; then
    CORRUPT_STORE="/tmp/test_corrupt_store_r2"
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
        echo "$CORRUPT_OUT" | grep -q "CORRUPTED:"
        check "R1: Verify command detects corrupted result" $?
    fi
fi

########################################################################
# TEST 8: Tolerance comparison works
########################################################################
TOL_STORE="/tmp/test_tol_store_r2"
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
TOL_STORE2="/tmp/test_tol_store2_r2"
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
ODE_STORE="/tmp/test_ode_store_r2"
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
    echo "$CSV_OUT" | head -1 | grep -q "label,value"
    check "R1: Export CSV format has correct header" $?
fi

########################################################################
# TEST 12: Tolerance comparison - extreme value handling
########################################################################
EXTREME_STORE="/tmp/test_extreme_store_r2"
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
REPORT_STORE="/tmp/test_report_store_r2"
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
ZERO_STORE="/tmp/test_zero_store_r2"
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
REL_STORE="/tmp/test_rel_store_r2"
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
INT_STORE2="/tmp/test_int2_r2"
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
