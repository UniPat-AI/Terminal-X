#!/bin/bash

PASS=0
FAIL=0
TOTAL=0

check() {
    local desc="$1" expected="$2" actual="$3"
    TOTAL=$((TOTAL + 1))
    if [ "$expected" = "$actual" ]; then
        echo "PASS: $desc"; PASS=$((PASS + 1))
    else
        echo "FAIL: $desc"; echo "  Expected: $expected"; echo "  Actual:   $actual"; FAIL=$((FAIL + 1))
    fi
}

check_float() {
    local desc="$1" expected="$2" actual="$3" tolerance="${4:-0.01}"
    TOTAL=$((TOTAL + 1))
    local diff=$(echo "$expected $actual" | awk '{d=$1-$2; if(d<0)d=-d; print d}')
    local ok=$(echo "$diff $tolerance" | awk '{print ($1 <= $2) ? "yes" : "no"}')
    if [ "$ok" = "yes" ]; then
        echo "PASS: $desc"; PASS=$((PASS + 1))
    else
        echo "FAIL: $desc"; echo "  Expected: $expected (tol: $tolerance)"; echo "  Actual:   $actual (diff: $diff)"; FAIL=$((FAIL + 1))
    fi
}

cd /app
if [ ! -f secsentinel ]; then go build -o secsentinel . 2>/dev/null; fi

echo "=== Test 1: Forecast Conflict - Critical Threshold ==="
# risk=[20,110,200,290,380], slope=90, mean=200, ratio=0.45
# Old: 0.2<=0.45<0.5 -> "warning". New: 0.45>=0.4 -> "critical"
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":20.0,"total_threats":5}' \
  '{"global_mean_risk":110.0,"total_threats":5}' \
  '{"global_mean_risk":200.0,"total_threats":5}' \
  '{"global_mean_risk":290.0,"total_threats":5}' \
  '{"global_mean_risk":380.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel forecast --steps 1)
check "t1 alert" '"critical"' "$(echo "$RESULT" | jq '.alert_level')"
check_float "t1 slope" "90.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.slope')" "0.001"
check "t1 trend" '"increasing"' "$(echo "$RESULT" | jq '.metrics.global_mean_risk.trend')"

echo ""
echo "=== Test 2: Forecast Conflict - Warning Threshold ==="
# risk=[64,82,100,118,136], slope=18, mean=100, ratio=0.18
# Old: 0.18<0.2 -> "normal". New: 0.18>=0.15 -> "warning"
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":64.0,"total_threats":5}' \
  '{"global_mean_risk":82.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":118.0,"total_threats":5}' \
  '{"global_mean_risk":136.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel forecast --steps 1)
check "t2 alert" '"warning"' "$(echo "$RESULT" | jq '.alert_level')"
check_float "t2 slope" "18.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.slope')" "0.001"

echo ""
echo "=== Test 2b: Forecast Conflict - Exact Threshold Boundaries ==="
# ratio = 0.15 exactly -> warning
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":70.0,"total_threats":5}' \
  '{"global_mean_risk":85.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":115.0,"total_threats":5}' \
  '{"global_mean_risk":130.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel forecast --steps 1)
check_float "t2b warning_slope" "15.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.slope')" "0.001"
check "t2b warning_alert" '"warning"' "$(echo "$RESULT" | jq '.alert_level')"
# ratio = 0.4 exactly -> critical
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":20.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":180.0,"total_threats":5}' \
  '{"global_mean_risk":260.0,"total_threats":5}' \
  '{"global_mean_risk":340.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel forecast --steps 1)
check_float "t2b critical_slope" "80.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.slope')" "0.001"
check "t2b critical_alert" '"critical"' "$(echo "$RESULT" | jq '.alert_level')"

echo ""
echo "=== Test 3: Rate - Constant Increase (Stable) ==="
# risk=[100,200,300,400,500], deltas=[100,100,100,100], mean=100, vol=0
# threats=[5,10,15,20,25], deltas=[5,5,5,5], mean=5, vol=0
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":200.0,"total_threats":10}' \
  '{"global_mean_risk":300.0,"total_threats":15}' \
  '{"global_mean_risk":400.0,"total_threats":20}' \
  '{"global_mean_risk":500.0,"total_threats":25}')
RESULT=$(echo "$INPUT" | ./secsentinel rate)
check "t3 input_count" "5" "$(echo "$RESULT" | jq '.input_count')"
check "t3 step_count" "4" "$(echo "$RESULT" | jq '.step_count')"
check_float "t3 risk_mean" "100.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.mean_rate')" "0.001"
check_float "t3 risk_max" "100.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.max_rate')" "0.001"
check_float "t3 risk_min" "100.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.min_rate')" "0.001"
check_float "t3 risk_vol" "0.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.volatility')" "0.001"
check "t3 risk_stability" '"stable"' "$(echo "$RESULT" | jq '.metrics.global_mean_risk.stability')"
check "t3 risk_deltas" '[100,100,100,100]' "$(echo "$RESULT" | jq -c '.metrics.global_mean_risk.deltas')"
check_float "t3 threat_mean" "5.0" "$(echo "$RESULT" | jq '.metrics.total_threats.mean_rate')" "0.001"
check "t3 threat_max" "5" "$(echo "$RESULT" | jq '.metrics.total_threats.max_rate')"
check "t3 threat_min" "5" "$(echo "$RESULT" | jq '.metrics.total_threats.min_rate')"
check_float "t3 threat_vol" "0.0" "$(echo "$RESULT" | jq '.metrics.total_threats.volatility')" "0.001"
check "t3 threat_stability" '"stable"' "$(echo "$RESULT" | jq '.metrics.total_threats.stability')"
check "t3 threat_deltas" '[5,5,5,5]' "$(echo "$RESULT" | jq -c '.metrics.total_threats.deltas')"
check "t3 overall" '"stable"' "$(echo "$RESULT" | jq '.overall_stability')"

echo ""
echo "=== Test 4: Rate - Variable (Volatile) ==="
# risk=[100,150,300,320,500], deltas=[50,150,20,180], mean=100
# vol: diffs from mean=[-50,50,-80,80], var=(2500+2500+6400+6400)/4=4450, stddev=66.7083
# stability: vol=66.7083, threshold=0.1*100=10, volatile
# threats=[5,8,9,20,22], deltas=[3,1,11,2], mean=4.25
# vol: diffs=[-1.25,-3.25,6.75,-2.25], var=(1.5625+10.5625+45.5625+5.0625)/4=15.6875, stddev=3.9608
# stability: vol=3.9608, threshold=0.1*4.25=0.425, volatile
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":150.0,"total_threats":8}' \
  '{"global_mean_risk":300.0,"total_threats":9}' \
  '{"global_mean_risk":320.0,"total_threats":20}' \
  '{"global_mean_risk":500.0,"total_threats":22}')
RESULT=$(echo "$INPUT" | ./secsentinel rate)
check_float "t4 risk_mean" "100.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.mean_rate')" "0.001"
check_float "t4 risk_max" "180.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.max_rate')" "0.001"
check_float "t4 risk_min" "20.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.min_rate')" "0.001"
check_float "t4 risk_vol" "66.7083" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.volatility')" "0.01"
check "t4 risk_stability" '"volatile"' "$(echo "$RESULT" | jq '.metrics.global_mean_risk.stability')"
check "t4 risk_deltas" '[50,150,20,180]' "$(echo "$RESULT" | jq -c '.metrics.global_mean_risk.deltas')"
check_float "t4 threat_mean" "4.25" "$(echo "$RESULT" | jq '.metrics.total_threats.mean_rate')" "0.001"
check "t4 threat_max" "11" "$(echo "$RESULT" | jq '.metrics.total_threats.max_rate')"
check "t4 threat_min" "1" "$(echo "$RESULT" | jq '.metrics.total_threats.min_rate')"
check_float "t4 threat_vol" "3.9608" "$(echo "$RESULT" | jq '.metrics.total_threats.volatility')" "0.01"
check "t4 threat_stability" '"volatile"' "$(echo "$RESULT" | jq '.metrics.total_threats.stability')"
check "t4 overall" '"volatile"' "$(echo "$RESULT" | jq '.overall_stability')"

echo ""
echo "=== Test 5: Rate - Decreasing (Stable) ==="
# risk=[500,400,300,200,100], deltas=[-100,-100,-100,-100], mean=-100, vol=0
# threats=[20,15,10,5,0], deltas=[-5,-5,-5,-5], mean=-5, vol=0
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":500.0,"total_threats":20}' \
  '{"global_mean_risk":400.0,"total_threats":15}' \
  '{"global_mean_risk":300.0,"total_threats":10}' \
  '{"global_mean_risk":200.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":0}')
RESULT=$(echo "$INPUT" | ./secsentinel rate)
check_float "t5 risk_mean" "-100.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.mean_rate')" "0.001"
check_float "t5 risk_max" "-100.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.max_rate')" "0.001"
check_float "t5 risk_min" "-100.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.min_rate')" "0.001"
check_float "t5 risk_vol" "0.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.volatility')" "0.001"
check "t5 risk_stability" '"stable"' "$(echo "$RESULT" | jq '.metrics.global_mean_risk.stability')"
check_float "t5 threat_mean" "-5.0" "$(echo "$RESULT" | jq '.metrics.total_threats.mean_rate')" "0.001"
check "t5 threat_max" "-5" "$(echo "$RESULT" | jq '.metrics.total_threats.max_rate')"
check "t5 threat_min" "-5" "$(echo "$RESULT" | jq '.metrics.total_threats.min_rate')"
check "t5 overall" '"stable"' "$(echo "$RESULT" | jq '.overall_stability')"

echo ""
echo "=== Test 6: Rate - Two Snapshots (Minimum) ==="
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":10}' \
  '{"global_mean_risk":250.0,"total_threats":15}')
RESULT=$(echo "$INPUT" | ./secsentinel rate)
check "t6 input_count" "2" "$(echo "$RESULT" | jq '.input_count')"
check "t6 step_count" "1" "$(echo "$RESULT" | jq '.step_count')"
check_float "t6 risk_mean" "150.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.mean_rate')" "0.001"
check_float "t6 risk_vol" "0.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.volatility')" "0.001"
check "t6 risk_stability" '"stable"' "$(echo "$RESULT" | jq '.metrics.global_mean_risk.stability')"
check "t6 threat_deltas" '[5]' "$(echo "$RESULT" | jq -c '.metrics.total_threats.deltas')"

echo ""
echo "=== Test 6b: Rate - Tie Breaks Prefer Positive Delta ==="
# risk deltas [-10, 10] -> max_rate and min_rate should both choose +10 on abs tie
# threats deltas [-2, 2] -> max_rate and min_rate should both choose +2 on abs tie
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":10}' \
  '{"global_mean_risk":90.0,"total_threats":8}' \
  '{"global_mean_risk":100.0,"total_threats":10}')
RESULT=$(echo "$INPUT" | ./secsentinel rate)
check_float "t6b risk_mean" "0.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.mean_rate')" "0.001"
check_float "t6b risk_max" "10.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.max_rate')" "0.001"
check_float "t6b risk_min" "10.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.min_rate')" "0.001"
check "t6b threat_max" "2" "$(echo "$RESULT" | jq '.metrics.total_threats.max_rate')"
check "t6b threat_min" "2" "$(echo "$RESULT" | jq '.metrics.total_threats.min_rate')"

echo ""
echo "=== Test 6c: Rate - One Volatile Metric Makes Overall Volatile ==="
# risk deltas constant -> stable
# threat deltas variable -> volatile
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":10}' \
  '{"global_mean_risk":150.0,"total_threats":13}' \
  '{"global_mean_risk":200.0,"total_threats":14}' \
  '{"global_mean_risk":250.0,"total_threats":25}' \
  '{"global_mean_risk":300.0,"total_threats":27}')
RESULT=$(echo "$INPUT" | ./secsentinel rate)
check "t6c risk_stability" '"stable"' "$(echo "$RESULT" | jq '.metrics.global_mean_risk.stability')"
check "t6c threat_stability" '"volatile"' "$(echo "$RESULT" | jq '.metrics.total_threats.stability')"
check "t6c overall" '"volatile"' "$(echo "$RESULT" | jq '.overall_stability')"

echo ""
echo "=== Test 7: Rate - Error Handling ==="
# Fewer than min-snapshots (default 2)
echo '{"global_mean_risk":100,"total_threats":5}' | ./secsentinel rate >/dev/null 2>&1
check "t7 too_few" "1" "$?"
# Malformed JSON
printf '%s\n%s\n' '{"global_mean_risk":100,"total_threats":5}' 'bad' | ./secsentinel rate >/dev/null 2>&1
check "t7 bad_json" "2" "$?"
# min-snapshots < 2
printf '%s\n%s\n' '{"global_mean_risk":100,"total_threats":5}' '{"global_mean_risk":200,"total_threats":10}' | ./secsentinel rate --min-snapshots 1 >/dev/null 2>&1
check "t7 bad_min" "1" "$?"
# Custom min-snapshots larger than provided input
printf '%s\n%s\n' '{"global_mean_risk":100,"total_threats":5}' '{"global_mean_risk":200,"total_threats":10}' | ./secsentinel rate --min-snapshots 3 >/dev/null 2>&1
check "t7 too_few_custom" "1" "$?"

echo ""
echo "=== Test 8: Regression - compliance still works ==="
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":200.0,"total_threats":10}' \
  '{"global_mean_risk":300.0,"total_threats":15}')
RESULT=$(echo "$INPUT" | ./secsentinel compliance)
check "t8 compliant" "3" "$(echo "$RESULT" | jq '.compliant_count')"
check "t8 status" '"full"' "$(echo "$RESULT" | jq '.status')"

echo ""
echo "=== Test 9: Regression - histogram still works ==="
INPUT=$(printf '%s\n' \
  '{"enriched_risk_score":100.0}' \
  '{"enriched_risk_score":200.0}' \
  '{"enriched_risk_score":300.0}')
RESULT=$(echo "$INPUT" | ./secsentinel histogram)
check "t9 event_count" "3" "$(echo "$RESULT" | jq '.event_count')"
check_float "t9 mean" "200.0" "$(echo "$RESULT" | jq '.statistics.mean')" "0.001"

echo ""
echo "=== Test 10: Regression - anomaly still works ==="
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":500.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel anomaly)
check "t10 index" "3" "$(echo "$RESULT" | jq '.index')"

echo ""
echo "=== RESULTS ==="
echo "Passed: $PASS / $TOTAL"
echo "Failed: $FAIL / $TOTAL"
mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then echo "1.0" > /logs/verifier/reward.txt; else echo "0.0" > /logs/verifier/reward.txt; fi
