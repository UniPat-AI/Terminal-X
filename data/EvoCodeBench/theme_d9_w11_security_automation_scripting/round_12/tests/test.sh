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

echo "=== Test 1: Correction - Priority boundary (was critical, now high) ==="
# severity=critical(1.0), recency=1.0 (age=0), risk=200/500=0.4, conf=0.8, actor=1/3
# score = 0.30*1.0 + 0.25*1.0 + 0.25*0.4 + 0.15*0.8 + 0.05*0.333 = 0.78667
# New boundaries: 0.78667 < 0.80 -> high (was critical with old 0.75 boundary)
P1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"critical","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$P1" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check_float "t1 score" "0.78667" "$(echo "$RESULT" | jq '.priority_score')" "0.001"
check "t1 label" '"high"' "$(echo "$RESULT" | jq '.priority_label')"

echo ""
echo "=== Test 2: Correction - Priority boundary (was high, now medium) ==="
# severity=high(0.75), recency=0.5 (age=30min), risk=200/500=0.4, conf=0.6, actor=0
# score = 0.225 + 0.125 + 0.10 + 0.09 + 0 = 0.54
# New boundaries: 0.54 < 0.55 -> medium (was high with old 0.50 boundary)
P2='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T07:30:00Z","last_seen":"2024-01-15T07:40:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":[],"ioc_severity":"high","max_ioc_confidence":0.6,"ioc_matches":[]}'
RESULT=$(echo "$P2" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check_float "t2 score" "0.54" "$(echo "$RESULT" | jq '.priority_score')" "0.001"
check "t2 label" '"medium"' "$(echo "$RESULT" | jq '.priority_label')"

echo ""
echo "=== Test 3: Correction - Priority boundary (was medium, now low) ==="
# severity=low(0.25), recency=0.5 (age=30min), risk=100/500=0.2, conf=0.3, actor=0
# score = 0.075 + 0.125 + 0.05 + 0.045 + 0 = 0.295
# New boundaries: 0.295 < 0.30 -> low (was medium with old 0.25 boundary)
P3='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T07:30:00Z","last_seen":"2024-01-15T07:35:00Z","risk_score":20,"enriched_risk_score":100.0,"threat_actors":[],"ioc_severity":"low","max_ioc_confidence":0.3,"ioc_matches":[]}'
RESULT=$(echo "$P3" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check_float "t3 score" "0.295" "$(echo "$RESULT" | jq '.priority_score')" "0.001"
check "t3 label" '"low"' "$(echo "$RESULT" | jq '.priority_label')"

echo ""
echo "=== Test 3b: Correction - Exact Priority Boundaries ==="
# 0.30 exactly -> medium
PB1='{"threat_type":"port_scan","source_ip":"10.0.0.31","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:01:00Z","risk_score":0,"enriched_risk_score":100.0,"threat_actors":[],"ioc_severity":"none","max_ioc_confidence":0.0,"ioc_matches":[]}'
# 0.55 exactly -> high
PB2='{"threat_type":"port_scan","source_ip":"10.0.0.32","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:01:00Z","risk_score":0,"enriched_risk_score":300.0,"threat_actors":[],"ioc_severity":"medium","max_ioc_confidence":0.0,"ioc_matches":[]}'
# 0.80 exactly -> critical
PB3='{"threat_type":"port_scan","source_ip":"10.0.0.33","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:01:00Z","risk_score":0,"enriched_risk_score":500.0,"threat_actors":[],"ioc_severity":"critical","max_ioc_confidence":0.0,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n' "$PB1" "$PB2" "$PB3" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check "t3b count" "3" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check_float "t3b score_030" "0.30" "$(echo "$RESULT" | tail -1 | jq '.priority_score')" "0.001"
check "t3b label_030" '"medium"' "$(echo "$RESULT" | tail -1 | jq '.priority_label')"
check_float "t3b score_055" "0.55" "$(echo "$RESULT" | sed -n '2p' | jq '.priority_score')" "0.001"
check "t3b label_055" '"high"' "$(echo "$RESULT" | sed -n '2p' | jq '.priority_label')"
check_float "t3b score_080" "0.80" "$(echo "$RESULT" | head -1 | jq '.priority_score')" "0.001"
check "t3b label_080" '"critical"' "$(echo "$RESULT" | head -1 | jq '.priority_label')"

echo ""
echo "=== Test 4: Forecast - Perfect linear increase (normal alert) ==="
# risk=[100,120,140,160,180], threats=[5,5,5,5,5]
# Risk: slope=20, intercept=100, trend=increasing, last=180, preds=[200,220,240]
#   mean=140, ratio=20/140=0.1429 < 0.2 -> normal
# Threats: slope=0, intercept=5, trend=stable, last=5, preds=[5,5,5]
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":120.0,"total_threats":5}' \
  '{"global_mean_risk":140.0,"total_threats":5}' \
  '{"global_mean_risk":160.0,"total_threats":5}' \
  '{"global_mean_risk":180.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel forecast)
check "t4 input_count" "5" "$(echo "$RESULT" | jq '.input_count')"
check_float "t4 risk_slope" "20.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.slope')" "0.001"
check_float "t4 risk_intercept" "100.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.intercept')" "0.001"
check "t4 risk_trend" '"increasing"' "$(echo "$RESULT" | jq '.metrics.global_mean_risk.trend')"
check_float "t4 risk_last" "180.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.last_value')" "0.001"
check_float "t4 risk_pred0" "200.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.predictions[0]')" "0.001"
check_float "t4 risk_pred1" "220.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.predictions[1]')" "0.001"
check_float "t4 risk_pred2" "240.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.predictions[2]')" "0.001"
check_float "t4 threats_slope" "0.0" "$(echo "$RESULT" | jq '.metrics.total_threats.slope')" "0.001"
check_float "t4 threats_intercept" "5.0" "$(echo "$RESULT" | jq '.metrics.total_threats.intercept')" "0.001"
check "t4 threats_trend" '"stable"' "$(echo "$RESULT" | jq '.metrics.total_threats.trend')"
check "t4 threats_last" "5" "$(echo "$RESULT" | jq '.metrics.total_threats.last_value')"
check_float "t4 threats_pred0" "5.0" "$(echo "$RESULT" | jq '.metrics.total_threats.predictions[0]')" "0.001"
check "t4 overall" '"increasing"' "$(echo "$RESULT" | jq '.overall_trend')"
check "t4 alert" '"normal"' "$(echo "$RESULT" | jq '.alert_level')"

echo ""
echo "=== Test 5: Forecast - Both decreasing ==="
# risk=[500,400,300,200,100], threats=[10,8,6,4,2]
# Risk: slope=-100, intercept=500, decreasing, last=100, preds=[0,-100,-200]
# Threats: slope=-2, intercept=10, decreasing, last=2, preds=[0,-2,-4]
# overall=decreasing, alert=normal (negative slopes ignored)
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":500.0,"total_threats":10}' \
  '{"global_mean_risk":400.0,"total_threats":8}' \
  '{"global_mean_risk":300.0,"total_threats":6}' \
  '{"global_mean_risk":200.0,"total_threats":4}' \
  '{"global_mean_risk":100.0,"total_threats":2}')
RESULT=$(echo "$INPUT" | ./secsentinel forecast)
check_float "t5 risk_slope" "-100.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.slope')" "0.001"
check_float "t5 risk_intercept" "500.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.intercept')" "0.001"
check "t5 risk_trend" '"decreasing"' "$(echo "$RESULT" | jq '.metrics.global_mean_risk.trend')"
check_float "t5 risk_last" "100.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.last_value')" "0.001"
check_float "t5 risk_pred0" "0.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.predictions[0]')" "0.001"
check_float "t5 risk_pred2" "-200.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.predictions[2]')" "0.001"
check_float "t5 threats_slope" "-2.0" "$(echo "$RESULT" | jq '.metrics.total_threats.slope')" "0.001"
check "t5 threats_trend" '"decreasing"' "$(echo "$RESULT" | jq '.metrics.total_threats.trend')"
check "t5 overall" '"decreasing"' "$(echo "$RESULT" | jq '.overall_trend')"
check "t5 alert" '"normal"' "$(echo "$RESULT" | jq '.alert_level')"

echo ""
echo "=== Test 6: Forecast - Critical alert (explosive growth) ==="
# risk=[100,200,400,800,1600], threats=[5,5,5,5,5]
# Risk: slope=360, intercept=-100, increasing, last=1600, preds=[1700,2060,2420]
#   mean=620, ratio=360/620=0.5806 >= 0.5 -> critical
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":200.0,"total_threats":5}' \
  '{"global_mean_risk":400.0,"total_threats":5}' \
  '{"global_mean_risk":800.0,"total_threats":5}' \
  '{"global_mean_risk":1600.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel forecast)
check_float "t6 risk_slope" "360.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.slope')" "0.001"
check_float "t6 risk_intercept" "-100.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.intercept')" "0.001"
check_float "t6 risk_pred0" "1700.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.predictions[0]')" "0.001"
check_float "t6 risk_pred1" "2060.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.predictions[1]')" "0.001"
check_float "t6 risk_pred2" "2420.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.predictions[2]')" "0.001"
check "t6 overall" '"increasing"' "$(echo "$RESULT" | jq '.overall_trend')"
check "t6 alert" '"critical"' "$(echo "$RESULT" | jq '.alert_level')"

echo ""
echo "=== Test 7: Forecast - Warning alert (moderate growth) ==="
# risk=[100,150,200,250,300], threats=[5,5,5,5,5]
# Risk: slope=50, intercept=100, increasing, last=300, preds=[350,400,450]
#   mean=200, ratio=50/200=0.25 >= 0.2 -> warning (< 0.5 so not critical)
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":150.0,"total_threats":5}' \
  '{"global_mean_risk":200.0,"total_threats":5}' \
  '{"global_mean_risk":250.0,"total_threats":5}' \
  '{"global_mean_risk":300.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel forecast)
check_float "t7 risk_slope" "50.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.slope')" "0.001"
check_float "t7 risk_pred0" "350.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.predictions[0]')" "0.001"
check_float "t7 risk_pred2" "450.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.predictions[2]')" "0.001"
check "t7 overall" '"increasing"' "$(echo "$RESULT" | jq '.overall_trend')"
check "t7 alert" '"warning"' "$(echo "$RESULT" | jq '.alert_level')"

echo ""
echo "=== Test 8: Forecast - Mixed trend ==="
# risk=[100,200,300,400,500], threats=[50,40,30,20,10]
# Risk: slope=100, intercept=100, increasing. mean=300, ratio=100/300=0.333 -> warning
# Threats: slope=-10, intercept=50, decreasing
# overall=mixed, alert=warning
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":50}' \
  '{"global_mean_risk":200.0,"total_threats":40}' \
  '{"global_mean_risk":300.0,"total_threats":30}' \
  '{"global_mean_risk":400.0,"total_threats":20}' \
  '{"global_mean_risk":500.0,"total_threats":10}')
RESULT=$(echo "$INPUT" | ./secsentinel forecast --steps 2)
check_float "t8 risk_slope" "100.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.slope')" "0.001"
check_float "t8 risk_pred0" "600.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.predictions[0]')" "0.001"
check_float "t8 risk_pred1" "700.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.predictions[1]')" "0.001"
check_float "t8 threats_slope" "-10.0" "$(echo "$RESULT" | jq '.metrics.total_threats.slope')" "0.001"
check_float "t8 threats_pred0" "0.0" "$(echo "$RESULT" | jq '.metrics.total_threats.predictions[0]')" "0.001"
check_float "t8 threats_pred1" "-10.0" "$(echo "$RESULT" | jq '.metrics.total_threats.predictions[1]')" "0.001"
check "t8 overall" '"mixed"' "$(echo "$RESULT" | jq '.overall_trend')"
check "t8 alert" '"warning"' "$(echo "$RESULT" | jq '.alert_level')"

echo ""
echo "=== Test 9: Forecast - Custom steps ==="
# risk=[100,200,300], threats=[10,20,30], --steps 1
# Risk: slope=100, intercept=100, preds=[400]
#   mean=200, ratio=100/200=0.5 >= 0.5 -> critical
# Threats: slope=10, intercept=10, preds=[40]
#   mean=20, ratio=10/20=0.5 >= 0.5 -> critical
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":10}' \
  '{"global_mean_risk":200.0,"total_threats":20}' \
  '{"global_mean_risk":300.0,"total_threats":30}')
RESULT=$(echo "$INPUT" | ./secsentinel forecast --steps 1)
check "t9 input_count" "3" "$(echo "$RESULT" | jq '.input_count')"
check_float "t9 risk_slope" "100.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.slope')" "0.001"
check_float "t9 risk_intercept" "100.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.intercept')" "0.001"
check_float "t9 risk_pred0" "400.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.predictions[0]')" "0.001"
check_float "t9 threats_slope" "10.0" "$(echo "$RESULT" | jq '.metrics.total_threats.slope')" "0.001"
check_float "t9 threats_intercept" "10.0" "$(echo "$RESULT" | jq '.metrics.total_threats.intercept')" "0.001"
check_float "t9 threats_pred0" "40.0" "$(echo "$RESULT" | jq '.metrics.total_threats.predictions[0]')" "0.001"
check "t9 threats_last" "30" "$(echo "$RESULT" | jq '.metrics.total_threats.last_value')"
check "t9 overall" '"increasing"' "$(echo "$RESULT" | jq '.overall_trend')"
check "t9 alert" '"critical"' "$(echo "$RESULT" | jq '.alert_level')"

echo ""
echo "=== Test 10: Forecast - Stable data ==="
# All same values: risk=200, threats=10
# slope=0 for both, trend=stable, overall=stable, alert=normal
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":200.0,"total_threats":10}' \
  '{"global_mean_risk":200.0,"total_threats":10}' \
  '{"global_mean_risk":200.0,"total_threats":10}' \
  '{"global_mean_risk":200.0,"total_threats":10}')
RESULT=$(echo "$INPUT" | ./secsentinel forecast)
check_float "t10 risk_slope" "0.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.slope')" "0.001"
check_float "t10 risk_intercept" "200.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.intercept')" "0.001"
check "t10 risk_trend" '"stable"' "$(echo "$RESULT" | jq '.metrics.global_mean_risk.trend')"
check_float "t10 risk_pred0" "200.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.predictions[0]')" "0.001"
check_float "t10 threats_slope" "0.0" "$(echo "$RESULT" | jq '.metrics.total_threats.slope')" "0.001"
check "t10 threats_trend" '"stable"' "$(echo "$RESULT" | jq '.metrics.total_threats.trend')"
check "t10 overall" '"stable"' "$(echo "$RESULT" | jq '.overall_trend')"
check "t10 alert" '"normal"' "$(echo "$RESULT" | jq '.alert_level')"

echo ""
echo "=== Test 10b: Forecast - Trend Uses Rounded Slope Sign ==="
# risk slope is positive but smaller than 0.00005, so round4(slope) == 0 -> stable
# threats are stable as well, so overall_trend must be stable
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":10}' \
  '{"global_mean_risk":100.00004,"total_threats":10}' \
  '{"global_mean_risk":100.00008,"total_threats":10}')
RESULT=$(echo "$INPUT" | ./secsentinel forecast)
check_float "t10b risk_slope_raw" "0.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.slope')" "0.0001"
check "t10b risk_trend" '"stable"' "$(echo "$RESULT" | jq '.metrics.global_mean_risk.trend')"
check "t10b threats_trend" '"stable"' "$(echo "$RESULT" | jq '.metrics.total_threats.trend')"
check "t10b overall" '"stable"' "$(echo "$RESULT" | jq '.overall_trend')"
check "t10b alert" '"normal"' "$(echo "$RESULT" | jq '.alert_level')"

echo ""
echo "=== Test 10c: Forecast - Positive Threats Slope Drives Alert ==="
# Risk stable, threats increasing enough to trigger warning
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":10}' \
  '{"global_mean_risk":100.0,"total_threats":15}' \
  '{"global_mean_risk":100.0,"total_threats":20}' \
  '{"global_mean_risk":100.0,"total_threats":25}' \
  '{"global_mean_risk":100.0,"total_threats":30}')
RESULT=$(echo "$INPUT" | ./secsentinel forecast)
check_float "t10c risk_slope" "0.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.slope')" "0.001"
check_float "t10c threats_slope" "5.0" "$(echo "$RESULT" | jq '.metrics.total_threats.slope')" "0.001"
check "t10c risk_trend" '"stable"' "$(echo "$RESULT" | jq '.metrics.global_mean_risk.trend')"
check "t10c threats_trend" '"increasing"' "$(echo "$RESULT" | jq '.metrics.total_threats.trend')"
check "t10c overall" '"increasing"' "$(echo "$RESULT" | jq '.overall_trend')"
check "t10c alert" '"warning"' "$(echo "$RESULT" | jq '.alert_level')"

echo ""
echo "=== Test 11: Forecast - Error handling ==="
# Fewer than 3 lines
printf '%s\n%s\n' '{"global_mean_risk":100,"total_threats":5}' '{"global_mean_risk":100,"total_threats":5}' | ./secsentinel forecast >/dev/null 2>&1
check "t11 too_few" "1" "$?"
# Malformed JSON
printf '%s\n%s\n%s\n' '{"global_mean_risk":100,"total_threats":5}' 'bad json' '{"global_mean_risk":100,"total_threats":5}' | ./secsentinel forecast >/dev/null 2>&1
check "t11 bad_json" "2" "$?"
# Steps < 1
printf '%s\n%s\n%s\n' '{"global_mean_risk":100,"total_threats":5}' '{"global_mean_risk":100,"total_threats":5}' '{"global_mean_risk":100,"total_threats":5}' | ./secsentinel forecast --steps 0 >/dev/null 2>&1
check "t11 bad_steps" "1" "$?"

echo ""
echo "=== Test 12: Regression - anomaly still works ==="
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":500.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel anomaly)
check "t12 anomaly_index" "4" "$(echo "$RESULT" | jq '.index')"
check_float "t12 anomaly_combined" "999.0" "$(echo "$RESULT" | jq '.combined_z')" "0.001"
check "t12 anomaly_direction" '"above"' "$(echo "$RESULT" | jq '.direction')"

echo ""
echo "=== Test 13: Regression - track still works ==="
ET='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":300.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$ET" | ./secsentinel track)
check "t13 ip" '"10.0.0.1"' "$(echo "$RESULT" | jq '.source_ip')"
check "t13 level" '"high"' "$(echo "$RESULT" | jq '.threat_level')"

echo ""
echo "=== Test 14: Regression - diff still works ==="
SNAP_G='{"snapshot_count":2,"total_threats":4,"total_campaigns":1,"global_mean_risk":250.0,"global_max_mean_risk":300.0,"global_risk_category":"high","combined_actor_counts":{"APT-29":4},"top_actor":"APT-29","dominant_threat_type":"brute_force","type_counts":{"brute_force":4}}'
RESULT=$(printf '%s\n%s\n' "$SNAP_G" "$SNAP_G" | ./secsentinel diff)
check "t14 trend" '"stable"' "$(echo "$RESULT" | jq '.risk_trend')"

echo ""
echo "=== RESULTS ==="
echo "Passed: $PASS / $TOTAL"
echo "Failed: $FAIL / $TOTAL"
mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then echo "1.0" > /logs/verifier/reward.txt; else echo "0.0" > /logs/verifier/reward.txt; fi
