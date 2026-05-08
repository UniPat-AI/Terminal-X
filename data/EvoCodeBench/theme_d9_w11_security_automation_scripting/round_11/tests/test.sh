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

echo "=== Test 1: Simple Risk Spike (stddev=0 baseline) ==="
# 5 snapshots: risk=[100,100,100,100,500], threats=[5,5,5,5,5]
# Only index 4 is anomaly: risk baseline all 100, stddev=0, current=500 -> z_risk=999
# threats baseline all 5, stddev=0, current=5 -> z_threats=0
# combined=999.0, direction=above, severity=extreme
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":500.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel anomaly)
LINES=$(echo "$RESULT" | grep -c '{' || true)
check "t1 count" "1" "$LINES"
check "t1 index" "4" "$(echo "$RESULT" | jq '.index')"
check_float "t1 combined_z" "999.0" "$(echo "$RESULT" | jq '.combined_z')" "0.001"
check_float "t1 risk_z" "999.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.z_score')" "0.001"
check_float "t1 threats_z" "0.0" "$(echo "$RESULT" | jq '.metrics.total_threats.z_score')" "0.001"
check_float "t1 risk_mean" "100.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.baseline_mean')" "0.001"
check_float "t1 risk_std" "0.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.baseline_stddev')" "0.001"
check "t1 baseline_count" "4" "$(echo "$RESULT" | jq '.baseline_count')"
check "t1 direction" '"above"' "$(echo "$RESULT" | jq '.direction')"
check "t1 severity" '"extreme"' "$(echo "$RESULT" | jq '.severity')"
check_float "t1 risk_value" "500.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.value')" "0.001"
check "t1 threats_value" "5" "$(echo "$RESULT" | jq '.metrics.total_threats.value')"

echo ""
echo "=== Test 2: No Anomalies (stable data) ==="
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":200.0,"total_threats":5}' \
  '{"global_mean_risk":200.0,"total_threats":5}' \
  '{"global_mean_risk":200.0,"total_threats":5}' \
  '{"global_mean_risk":200.0,"total_threats":5}' \
  '{"global_mean_risk":200.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel anomaly 2>&1)
LINES=$(echo "$RESULT" | grep -c '{' || true)
check "t2 no_output" "0" "$LINES"

echo ""
echo "=== Test 3: Non-Zero Stddev With Multiple Anomalies ==="
# risk=[100,120,80,110,90,100,400], threats=[5,6,4,5,5,5,5]
# Index 2: baseline=[100,120], risk_mean=110, risk_std=10, z_risk=-3.0
#   threats baseline=[5,6], mean=5.5, std=0.5, z_threats=-3.0
#   combined=sqrt(9+9)=4.2426, direction=below, severity=extreme
# Index 6: baseline=[120,80,110,90,100], risk_mean=100, risk_std=14.1421, z_risk=21.2132
#   threats baseline=[6,4,5,5,5], mean=5, std=0.6325, z_threats=0
#   combined=21.2132, direction=above, severity=extreme
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":120.0,"total_threats":6}' \
  '{"global_mean_risk":80.0,"total_threats":4}' \
  '{"global_mean_risk":110.0,"total_threats":5}' \
  '{"global_mean_risk":90.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":400.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel anomaly)
LINES=$(echo "$RESULT" | wc -l | tr -d ' ')
check "t3 count" "2" "$LINES"
# Sorted by combined_z desc: index 6 first (21.2132), then index 2 (4.2426)
LINE1=$(echo "$RESULT" | head -1)
LINE2=$(echo "$RESULT" | tail -1)
check "t3 first_index" "6" "$(echo "$LINE1" | jq '.index')"
check_float "t3 first_combined" "21.2132" "$(echo "$LINE1" | jq '.combined_z')" "0.001"
check_float "t3 first_risk_z" "21.2132" "$(echo "$LINE1" | jq '.metrics.global_mean_risk.z_score')" "0.001"
check_float "t3 first_risk_std" "14.1421" "$(echo "$LINE1" | jq '.metrics.global_mean_risk.baseline_stddev')" "0.001"
check_float "t3 first_risk_mean" "100.0" "$(echo "$LINE1" | jq '.metrics.global_mean_risk.baseline_mean')" "0.001"
check_float "t3 first_threats_std" "0.6325" "$(echo "$LINE1" | jq '.metrics.total_threats.baseline_stddev')" "0.001"
check "t3 first_direction" '"above"' "$(echo "$LINE1" | jq '.direction')"
check "t3 first_baseline_count" "5" "$(echo "$LINE1" | jq '.baseline_count')"
check "t3 second_index" "2" "$(echo "$LINE2" | jq '.index')"
check_float "t3 second_combined" "4.2426" "$(echo "$LINE2" | jq '.combined_z')" "0.001"
check_float "t3 second_risk_z" "-3.0" "$(echo "$LINE2" | jq '.metrics.global_mean_risk.z_score')" "0.001"
check_float "t3 second_threats_z" "-3.0" "$(echo "$LINE2" | jq '.metrics.total_threats.z_score')" "0.001"
check "t3 second_direction" '"below"' "$(echo "$LINE2" | jq '.direction')"
check "t3 second_baseline_count" "2" "$(echo "$LINE2" | jq '.baseline_count')"

echo ""
echo "=== Test 4: Mixed Direction ==="
# risk=[100,100,100,100,500], threats=[10,10,10,10,2]
# Index 4: risk_z=999.0, threats_z=-999.0
# combined=sqrt(999^2+999^2)=999*sqrt(2)=1412.7993
# direction=mixed, severity=extreme
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":10}' \
  '{"global_mean_risk":100.0,"total_threats":10}' \
  '{"global_mean_risk":100.0,"total_threats":10}' \
  '{"global_mean_risk":100.0,"total_threats":10}' \
  '{"global_mean_risk":500.0,"total_threats":2}')
RESULT=$(echo "$INPUT" | ./secsentinel anomaly)
check "t4 index" "4" "$(echo "$RESULT" | jq '.index')"
check_float "t4 combined" "1412.7993" "$(echo "$RESULT" | jq '.combined_z')" "0.01"
check "t4 direction" '"mixed"' "$(echo "$RESULT" | jq '.direction')"
check_float "t4 risk_z" "999.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.z_score')" "0.001"
check_float "t4 threats_z" "-999.0" "$(echo "$RESULT" | jq '.metrics.total_threats.z_score')" "0.001"

echo ""
echo "=== Test 5: Custom Window and Threshold ==="
# Same data as Test 3, but --window 3 --threshold 5.0
# Only index 6 should be anomaly
# baseline=[110,90,100] (window=3), risk_mean=100, risk_std=sqrt(200/3)=8.165
# z_risk=300/8.165=36.7423, threats_z=0, combined=36.7423
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":120.0,"total_threats":6}' \
  '{"global_mean_risk":80.0,"total_threats":4}' \
  '{"global_mean_risk":110.0,"total_threats":5}' \
  '{"global_mean_risk":90.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":400.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel anomaly --window 3 --threshold 5.0)
LINES=$(echo "$RESULT" | wc -l | tr -d ' ')
check "t5 count" "1" "$LINES"
check "t5 index" "6" "$(echo "$RESULT" | jq '.index')"
check_float "t5 combined" "36.7423" "$(echo "$RESULT" | jq '.combined_z')" "0.01"
check_float "t5 risk_std" "8.165" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.baseline_stddev')" "0.01"
check "t5 baseline_count" "3" "$(echo "$RESULT" | jq '.baseline_count')"
check "t5 direction" '"above"' "$(echo "$RESULT" | jq '.direction')"

echo ""
echo "=== Test 6: Severity Levels ==="
# Create data where combined_z falls in each severity band
# moderate: 2.0 <= z < 3.0
# Use: risk=[100,110,100,110,130], threats=[5,5,5,5,5]
# Index 4: baseline=[100,110,100,110] (window=5,count=4)
#   risk_mean=105, risk_std=sqrt(((5)^2+(-5)^2+(5)^2+(-5)^2)/4)=sqrt(25)=5
#   z_risk=(130-105)/5=25/5=5.0, threats_z=0
#   combined=5.0 -> extreme (>= 4.0)
# Need something with combined 2.5...
# risk=[100,100,100,100,112.5], threats=[10,10,10,10,10]
# Index 4: risk_mean=100, risk_std=0, z_risk=999 -> too high
# Let me use non-zero std: risk=[90,110,90,110,125]
# Index 4: baseline=[90,110,90,110], mean=100, std=sqrt(((10)^2*2+(-10)^2*2)/4)=sqrt(400/4)=sqrt(100)=10
#   z_risk=(125-100)/10=2.5, threats_z=0, combined=2.5 -> moderate
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":90.0,"total_threats":10}' \
  '{"global_mean_risk":110.0,"total_threats":10}' \
  '{"global_mean_risk":90.0,"total_threats":10}' \
  '{"global_mean_risk":110.0,"total_threats":10}' \
  '{"global_mean_risk":125.0,"total_threats":10}')
RESULT=$(echo "$INPUT" | ./secsentinel anomaly)
check_float "t6 combined" "2.5" "$(echo "$RESULT" | jq '.combined_z')" "0.001"
check "t6 severity" '"moderate"' "$(echo "$RESULT" | jq '.severity')"

# high: 3.0 <= z < 4.0
# z_risk=(135-100)/10=3.5, threats_z=0, combined=3.5
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":90.0,"total_threats":10}' \
  '{"global_mean_risk":110.0,"total_threats":10}' \
  '{"global_mean_risk":90.0,"total_threats":10}' \
  '{"global_mean_risk":110.0,"total_threats":10}' \
  '{"global_mean_risk":135.0,"total_threats":10}')
RESULT=$(echo "$INPUT" | ./secsentinel anomaly)
check_float "t6h combined" "3.5" "$(echo "$RESULT" | jq '.combined_z')" "0.001"
check "t6h severity" '"high"' "$(echo "$RESULT" | jq '.severity')"

echo ""
echo "=== Test 6b: Direction Zero-Sign Boundaries ==="
# z_risk = 0, z_threats < 0 -> below (because 0 satisfies <= 0)
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":200.0,"total_threats":10}' \
  '{"global_mean_risk":200.0,"total_threats":10}' \
  '{"global_mean_risk":200.0,"total_threats":10}' \
  '{"global_mean_risk":200.0,"total_threats":10}' \
  '{"global_mean_risk":200.0,"total_threats":2}')
RESULT=$(echo "$INPUT" | ./secsentinel anomaly)
check_float "t6b below_risk_z" "0.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.z_score')" "0.001"
check_float "t6b below_threats_z" "-999.0" "$(echo "$RESULT" | jq '.metrics.total_threats.z_score')" "0.001"
check "t6b below_direction" '"below"' "$(echo "$RESULT" | jq '.direction')"
# z_risk > 0, z_threats = 0 -> above (because 0 satisfies >= 0)
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":500.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel anomaly)
check_float "t6b above_risk_z" "999.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.z_score')" "0.001"
check_float "t6b above_threats_z" "0.0" "$(echo "$RESULT" | jq '.metrics.total_threats.z_score')" "0.001"
check "t6b above_direction" '"above"' "$(echo "$RESULT" | jq '.direction')"

echo ""
echo "=== Test 7: Error Handling ==="
# Fewer than 3 lines
printf '%s\n%s\n' '{"global_mean_risk":100,"total_threats":5}' '{"global_mean_risk":100,"total_threats":5}' | ./secsentinel anomaly >/dev/null 2>&1
check "t7 too_few" "1" "$?"
# Malformed JSON
printf '%s\n%s\n%s\n' '{"global_mean_risk":100,"total_threats":5}' 'bad json' '{"global_mean_risk":100,"total_threats":5}' | ./secsentinel anomaly >/dev/null 2>&1
check "t7 bad_json" "2" "$?"
# Window < 2
printf '%s\n%s\n%s\n' '{"global_mean_risk":100,"total_threats":5}' '{"global_mean_risk":100,"total_threats":5}' '{"global_mean_risk":100,"total_threats":5}' | ./secsentinel anomaly --window 1 >/dev/null 2>&1
check "t7 bad_window" "1" "$?"

echo ""
echo "=== Test 8: Baseline Count Verification ==="
# With window=5 and 7 inputs, index 6 should have baseline_count=5
# With window=5 and 4 inputs (index 2,3 checked), index 2 has count=2, index 3 has count=3
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":500.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel anomaly)
check "t8 baseline_count_3" "3" "$(echo "$RESULT" | head -1 | jq '.baseline_count')"
check "t8 index_3" "3" "$(echo "$RESULT" | head -1 | jq '.index')"

echo ""
echo "=== Test 8b: Combined Z Tie Breaks By Index ==="
# With window=2, indices 2 and 5 both have combined_z = 999.0; lower index must come first
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":500.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":500.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel anomaly --window 2)
check "t8b count" "2" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check "t8b first_index" "2" "$(echo "$RESULT" | head -1 | jq '.index')"
check "t8b second_index" "5" "$(echo "$RESULT" | tail -1 | jq '.index')"
check_float "t8b first_combined" "999.0" "$(echo "$RESULT" | head -1 | jq '.combined_z')" "0.001"
check_float "t8b second_combined" "999.0" "$(echo "$RESULT" | tail -1 | jq '.combined_z')" "0.001"

echo ""
echo "=== Test 9: Threats Spike Only ==="
# risk stable, threats spike: z_risk=0, z_threats=999, combined=999
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":200.0,"total_threats":10}' \
  '{"global_mean_risk":200.0,"total_threats":10}' \
  '{"global_mean_risk":200.0,"total_threats":10}' \
  '{"global_mean_risk":200.0,"total_threats":10}' \
  '{"global_mean_risk":200.0,"total_threats":50}')
RESULT=$(echo "$INPUT" | ./secsentinel anomaly)
check "t9 index" "4" "$(echo "$RESULT" | jq '.index')"
check_float "t9 threats_z" "999.0" "$(echo "$RESULT" | jq '.metrics.total_threats.z_score')" "0.001"
check_float "t9 risk_z" "0.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.z_score')" "0.001"
check_float "t9 combined" "999.0" "$(echo "$RESULT" | jq '.combined_z')" "0.001"
check "t9 direction" '"above"' "$(echo "$RESULT" | jq '.direction')"
check "t9 threats_value" "50" "$(echo "$RESULT" | jq '.metrics.total_threats.value')"

echo ""
echo "=== Test 10: Regression - track still works ==="
ET='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":300.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$ET" | ./secsentinel track)
check "t10 ip" '"10.0.0.1"' "$(echo "$RESULT" | jq '.source_ip')"
check "t10 count" "1" "$(echo "$RESULT" | jq '.event_count')"

echo ""
echo "=== Test 11: Regression - diff still works ==="
SNAP_G='{"snapshot_count":2,"total_threats":4,"total_campaigns":1,"global_mean_risk":250.0,"global_max_mean_risk":300.0,"global_risk_category":"high","combined_actor_counts":{"APT-29":4},"top_actor":"APT-29","dominant_threat_type":"brute_force","type_counts":{"brute_force":4}}'
RESULT=$(printf '%s\n%s\n' "$SNAP_G" "$SNAP_G" | ./secsentinel diff)
check "t11 trend" '"stable"' "$(echo "$RESULT" | jq '.risk_trend')"

echo ""
echo "=== Test 12: Regression - prioritize still works ==="
RP='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$RP" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check "t12 has_score" "true" "$(echo "$RESULT" | jq 'has("priority_score")')"
check "t12 label" '"high"' "$(echo "$RESULT" | jq '.priority_label')"

echo ""
echo "=== RESULTS ==="
echo "Passed: $PASS / $TOTAL"
echo "Failed: $FAIL / $TOTAL"
mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then echo "1.0" > /logs/verifier/reward.txt; else echo "0.0" > /logs/verifier/reward.txt; fi
