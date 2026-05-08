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

echo "=== Test 1: Full Compliance ==="
# All within defaults (max_risk=300, max_threats=20)
# risk=[100,150,200,250,300], threats=[5,10,15,20,20]
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":150.0,"total_threats":10}' \
  '{"global_mean_risk":200.0,"total_threats":15}' \
  '{"global_mean_risk":250.0,"total_threats":20}' \
  '{"global_mean_risk":300.0,"total_threats":20}')
RESULT=$(echo "$INPUT" | ./secsentinel compliance)
check "t1 total" "5" "$(echo "$RESULT" | jq '.total_snapshots')"
check "t1 compliant" "5" "$(echo "$RESULT" | jq '.compliant_count')"
check "t1 violations" "0" "$(echo "$RESULT" | jq '.violation_count')"
check_float "t1 pct" "100.0" "$(echo "$RESULT" | jq '.compliance_percentage')" "0.001"
check "t1 status" '"full"' "$(echo "$RESULT" | jq '.status')"
check "t1 no_violations" "0" "$(echo "$RESULT" | jq '.violations | length')"
check_float "t1 worst_risk" "300.0" "$(echo "$RESULT" | jq '.summary.worst_risk')" "0.001"
check "t1 worst_threats" "20" "$(echo "$RESULT" | jq '.summary.worst_threats')"
check_float "t1 mean_risk" "200.0" "$(echo "$RESULT" | jq '.summary.mean_risk')" "0.001"
check_float "t1 mean_threats" "14.0" "$(echo "$RESULT" | jq '.summary.mean_threats')" "0.001"
check_float "t1 policy_risk" "300.0" "$(echo "$RESULT" | jq '.policy.max_risk')" "0.001"
check "t1 policy_threats" "20" "$(echo "$RESULT" | jq '.policy.max_threats')"

echo ""
echo "=== Test 2: Partial Compliance (3/5 pass) ==="
# risk=[100,200,350,250,200], threats=[5,10,15,25,10]
# idx 2: risk=350>300 -> risk_exceeded
# idx 3: threats=25>20 -> threats_exceeded
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":200.0,"total_threats":10}' \
  '{"global_mean_risk":350.0,"total_threats":15}' \
  '{"global_mean_risk":250.0,"total_threats":25}' \
  '{"global_mean_risk":200.0,"total_threats":10}')
RESULT=$(echo "$INPUT" | ./secsentinel compliance)
check "t2 compliant" "3" "$(echo "$RESULT" | jq '.compliant_count')"
check "t2 violations" "2" "$(echo "$RESULT" | jq '.violation_count')"
check_float "t2 pct" "60.0" "$(echo "$RESULT" | jq '.compliance_percentage')" "0.001"
check "t2 status" '"partial"' "$(echo "$RESULT" | jq '.status')"
check "t2 v0_index" "2" "$(echo "$RESULT" | jq '.violations[0].index')"
check_float "t2 v0_risk" "350.0" "$(echo "$RESULT" | jq '.violations[0].global_mean_risk')" "0.001"
check "t2 v0_reasons" '["risk_exceeded"]' "$(echo "$RESULT" | jq -c '.violations[0].reasons')"
check "t2 v1_index" "3" "$(echo "$RESULT" | jq '.violations[1].index')"
check "t2 v1_threats" "25" "$(echo "$RESULT" | jq '.violations[1].total_threats')"
check "t2 v1_reasons" '["threats_exceeded"]' "$(echo "$RESULT" | jq -c '.violations[1].reasons')"
check_float "t2 worst_risk" "350.0" "$(echo "$RESULT" | jq '.summary.worst_risk')" "0.001"
check "t2 worst_threats" "25" "$(echo "$RESULT" | jq '.summary.worst_threats')"
check_float "t2 mean_risk" "220.0" "$(echo "$RESULT" | jq '.summary.mean_risk')" "0.001"
check_float "t2 mean_threats" "13.0" "$(echo "$RESULT" | jq '.summary.mean_threats')" "0.001"

echo ""
echo "=== Test 3: No Compliance ==="
# All violate: risk=[500,400,350], threats=[30,25,21]
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":500.0,"total_threats":30}' \
  '{"global_mean_risk":400.0,"total_threats":25}' \
  '{"global_mean_risk":350.0,"total_threats":21}')
RESULT=$(echo "$INPUT" | ./secsentinel compliance)
check "t3 compliant" "0" "$(echo "$RESULT" | jq '.compliant_count')"
check "t3 violations" "3" "$(echo "$RESULT" | jq '.violation_count')"
check_float "t3 pct" "0.0" "$(echo "$RESULT" | jq '.compliance_percentage')" "0.001"
check "t3 status" '"none"' "$(echo "$RESULT" | jq '.status')"
check "t3 v0_reasons" '["risk_exceeded","threats_exceeded"]' "$(echo "$RESULT" | jq -c '.violations[0].reasons')"
check "t3 v2_reasons" '["risk_exceeded","threats_exceeded"]' "$(echo "$RESULT" | jq -c '.violations[2].reasons')"
check_float "t3 mean_risk" "416.6667" "$(echo "$RESULT" | jq '.summary.mean_risk')" "0.001"
check_float "t3 mean_threats" "25.3333" "$(echo "$RESULT" | jq '.summary.mean_threats')" "0.001"

echo ""
echo "=== Test 4: Custom Thresholds ==="
# --max-risk 150 --max-threats 8
# risk=[100,200,300], threats=[5,10,15]
# idx 0: risk=100<=150 ✓, threats=5<=8 ✓ -> pass
# idx 1: risk=200>150, threats=10>8 -> both exceeded
# idx 2: risk=300>150, threats=15>8 -> both exceeded
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":200.0,"total_threats":10}' \
  '{"global_mean_risk":300.0,"total_threats":15}')
RESULT=$(echo "$INPUT" | ./secsentinel compliance --max-risk 150 --max-threats 8)
check "t4 compliant" "1" "$(echo "$RESULT" | jq '.compliant_count')"
check "t4 violations" "2" "$(echo "$RESULT" | jq '.violation_count')"
check_float "t4 pct" "33.3333" "$(echo "$RESULT" | jq '.compliance_percentage')" "0.001"
check "t4 status" '"partial"' "$(echo "$RESULT" | jq '.status')"
check_float "t4 policy_risk" "150.0" "$(echo "$RESULT" | jq '.policy.max_risk')" "0.001"
check "t4 policy_threats" "8" "$(echo "$RESULT" | jq '.policy.max_threats')"
check "t4 v0_reasons" '["risk_exceeded","threats_exceeded"]' "$(echo "$RESULT" | jq -c '.violations[0].reasons')"
check "t4 v0_index" "1" "$(echo "$RESULT" | jq '.violations[0].index')"

echo ""
echo "=== Test 5: Boundary Values ==="
# Values exactly at thresholds should pass
# max_risk=300, max_threats=20
# risk=300 (equals max) -> pass, threats=20 (equals max) -> pass
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":300.0,"total_threats":20}' \
  '{"global_mean_risk":300.1,"total_threats":20}' \
  '{"global_mean_risk":300.0,"total_threats":21}')
RESULT=$(echo "$INPUT" | ./secsentinel compliance)
check "t5 compliant" "1" "$(echo "$RESULT" | jq '.compliant_count')"
check "t5 violations" "2" "$(echo "$RESULT" | jq '.violation_count')"
check "t5 v0_index" "1" "$(echo "$RESULT" | jq '.violations[0].index')"
check "t5 v0_reasons" '["risk_exceeded"]' "$(echo "$RESULT" | jq -c '.violations[0].reasons')"
check "t5 v1_index" "2" "$(echo "$RESULT" | jq '.violations[1].index')"
check "t5 v1_reasons" '["threats_exceeded"]' "$(echo "$RESULT" | jq -c '.violations[1].reasons')"

echo ""
echo "=== Test 6: Error Handling ==="
# Empty input with default --min-snapshots 1
printf '' | ./secsentinel compliance >/dev/null 2>&1
check "t6 empty_default" "1" "$?"
# Fewer than min-snapshots
echo '{"global_mean_risk":100,"total_threats":5}' | ./secsentinel compliance --min-snapshots 3 >/dev/null 2>&1
check "t6 too_few" "1" "$?"
# Malformed JSON
printf '%s\n%s\n' '{"global_mean_risk":100,"total_threats":5}' 'bad' | ./secsentinel compliance >/dev/null 2>&1
check "t6 bad_json" "2" "$?"
# max-risk <= 0
echo '{"global_mean_risk":100,"total_threats":5}' | ./secsentinel compliance --max-risk 0 >/dev/null 2>&1
check "t6 bad_risk" "1" "$?"
# max-threats <= 0
echo '{"global_mean_risk":100,"total_threats":5}' | ./secsentinel compliance --max-threats 0 >/dev/null 2>&1
check "t6 bad_threats" "1" "$?"

echo ""
echo "=== Test 7: Regression - histogram still works ==="
INPUT=$(printf '%s\n' \
  '{"enriched_risk_score":100.0}' \
  '{"enriched_risk_score":200.0}' \
  '{"enriched_risk_score":300.0}')
RESULT=$(echo "$INPUT" | ./secsentinel histogram)
check "t7 event_count" "3" "$(echo "$RESULT" | jq '.event_count')"
check_float "t7 mean" "200.0" "$(echo "$RESULT" | jq '.statistics.mean')" "0.001"

echo ""
echo "=== Test 8: Regression - forecast still works ==="
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":200.0,"total_threats":5}' \
  '{"global_mean_risk":300.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel forecast --steps 1)
check_float "t8 slope" "100.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.slope')" "0.001"
check "t8 trend" '"increasing"' "$(echo "$RESULT" | jq '.metrics.global_mean_risk.trend')"

echo ""
echo "=== Test 9: Regression - anomaly still works ==="
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":500.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel anomaly)
check "t9 index" "3" "$(echo "$RESULT" | jq '.index')"

echo ""
echo "=== RESULTS ==="
echo "Passed: $PASS / $TOTAL"
echo "Failed: $FAIL / $TOTAL"
mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then echo "1.0" > /logs/verifier/reward.txt; else echo "0.0" > /logs/verifier/reward.txt; fi
