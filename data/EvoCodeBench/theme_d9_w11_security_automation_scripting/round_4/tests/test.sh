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

echo "=== Test 1: Basic Two-Threat Same Bucket ==="
TL1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
TL2='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:15:00Z","last_seen":"2024-01-15T08:20:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["APT-29","Lazarus"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n' "$TL1" "$TL2" | ./secsentinel timeline --bucket-minutes 30)
B=$(echo "$RESULT" | head -1)
check "tl1 output count" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check "tl1 bucket_start" '"2024-01-15T08:00:00Z"' "$(echo "$B" | jq '.bucket_start')"
check "tl1 bucket_end" '"2024-01-15T08:30:00Z"' "$(echo "$B" | jq '.bucket_end')"
check "tl1 threat_count" "2" "$(echo "$B" | jq '.threat_count')"
check_float "tl1 avg_risk" "150.0" "$(echo "$B" | jq '.avg_risk')"
check_float "tl1 max_risk" "200.0" "$(echo "$B" | jq '.max_risk')"
check_float "tl1 min_risk" "100.0" "$(echo "$B" | jq '.min_risk')"
check_float "tl1 std_dev" "50.0" "$(echo "$B" | jq '.risk_std_dev')"
check "tl1 dominant" '"brute_force"' "$(echo "$B" | jq '.dominant_type')"
check "tl1 actors" '["APT-29","Lazarus"]' "$(echo "$B" | jq -c '.unique_actors')"
check "tl1 sev_none" "0" "$(echo "$B" | jq '.severity_histogram.none')"
check "tl1 sev_low" "1" "$(echo "$B" | jq '.severity_histogram.low')"
check "tl1 sev_med" "0" "$(echo "$B" | jq '.severity_histogram.medium')"
check "tl1 sev_high" "1" "$(echo "$B" | jq '.severity_histogram.high')"
check "tl1 sev_crit" "0" "$(echo "$B" | jq '.severity_histogram.critical')"
check_float "tl1 escalation" "0.0" "$(echo "$B" | jq '.escalation_index')"
check "tl1 top0" '"brute_force"' "$(echo "$B" | jq '.top_threats[0].threat_type')"
check "tl1 top1" '"port_scan"' "$(echo "$B" | jq '.top_threats[1].threat_type')"
check_float "tl1 risk_trend" "-6.6667" "$(echo "$B" | jq '.risk_trend')" "0.01"
check_float "tl1 burst" "0.0625" "$(echo "$B" | jq '.burst_score')" "0.001"

echo ""
echo "=== Test 2: Multiple Buckets ==="
TM1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
TM2='{"threat_type":"lateral_movement","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:30:00Z","last_seen":"2024-01-15T08:40:00Z","risk_score":80,"enriched_risk_score":300.0,"threat_actors":["APT-29"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
TM3='{"threat_type":"port_scan","source_ip":"10.0.0.3","first_seen":"2024-01-15T09:30:00Z","last_seen":"2024-01-15T09:35:00Z","risk_score":30,"enriched_risk_score":150.0,"threat_actors":["Lazarus"],"ioc_severity":"medium","max_ioc_confidence":0.5,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n' "$TM1" "$TM2" "$TM3" | ./secsentinel timeline --bucket-minutes 60)
check "tl2 count" "2" "$(echo "$RESULT" | wc -l | tr -d ' ')"
B1=$(echo "$RESULT" | head -1)
B2=$(echo "$RESULT" | tail -1)
check "tl2 b1 tc" "2" "$(echo "$B1" | jq '.threat_count')"
check_float "tl2 b1 avg" "250.0" "$(echo "$B1" | jq '.avg_risk')"
check_float "tl2 b1 esc" "0.25" "$(echo "$B1" | jq '.escalation_index')"
check "tl2 b1 actors" '["APT-29"]' "$(echo "$B1" | jq -c '.unique_actors')"
check "tl2 b2 tc" "1" "$(echo "$B2" | jq '.threat_count')"
check_float "tl2 b2 std" "0.0" "$(echo "$B2" | jq '.risk_std_dev')"
check_float "tl2 b2 esc" "0.0" "$(echo "$B2" | jq '.escalation_index')"

echo ""
echo "=== Test 3: Escalation Index Complex ==="
TE1='{"threat_type":"port_scan","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"none","max_ioc_confidence":0.0,"ioc_matches":[]}'
TE2='{"threat_type":"brute_force","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"medium","max_ioc_confidence":0.6,"ioc_matches":[]}'
TE3='{"threat_type":"lateral_movement","source_ip":"10.0.0.3","first_seen":"2024-01-15T08:20:00Z","last_seen":"2024-01-15T08:25:00Z","risk_score":60,"enriched_risk_score":150.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
TE4='{"threat_type":"data_exfiltration","source_ip":"10.0.0.4","first_seen":"2024-01-15T08:30:00Z","last_seen":"2024-01-15T08:40:00Z","risk_score":100,"enriched_risk_score":350.0,"threat_actors":["X"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n%s\n' "$TE1" "$TE2" "$TE3" "$TE4" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check "tl3 tc" "4" "$(echo "$B" | jq '.threat_count')"
check_float "tl3 esc" "0.4167" "$(echo "$B" | jq '.escalation_index')" "0.001"
check_float "tl3 std" "93.541" "$(echo "$B" | jq '.risk_std_dev')" "0.1"
check_float "tl3 avg" "200.0" "$(echo "$B" | jq '.avg_risk')"
check "tl3 sev_none" "1" "$(echo "$B" | jq '.severity_histogram.none')"
check "tl3 sev_high" "0" "$(echo "$B" | jq '.severity_histogram.high')"
check "tl3 sev_crit" "1" "$(echo "$B" | jq '.severity_histogram.critical')"
check_float "tl3 risk_trend" "7.0" "$(echo "$B" | jq '.risk_trend')" "0.01"
check_float "tl3 burst" "0.06671" "$(echo "$B" | jq '.burst_score')" "0.001"

echo ""
echo "=== Test 4: PE Timestamp ==="
TP1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
TP2='{"threat_type":"privilege_escalation","source_ip":"10.0.0.1","user":"admin","timestamp":"2024-01-15T08:45:00Z","risk_score":75,"enriched_risk_score":300.0,"threat_actors":["APT-29"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n' "$TP1" "$TP2" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check "tl4 tc" "2" "$(echo "$B" | jq '.threat_count')"
check "tl4 start" '"2024-01-15T08:00:00Z"' "$(echo "$B" | jq '.bucket_start')"
check_float "tl4 esc" "0.25" "$(echo "$B" | jq '.escalation_index')"
check_float "tl4 avg" "250.0" "$(echo "$B" | jq '.avg_risk')"

echo ""
echo "=== Test 5: Severity Histogram All 5 Keys ==="
TS1='{"threat_type":"data_exfiltration","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:30:00Z","risk_score":100,"enriched_risk_score":400.0,"threat_actors":["APT-29"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
RESULT=$(echo "$TS1" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check "tl5 sev_none" "0" "$(echo "$B" | jq '.severity_histogram.none')"
check "tl5 sev_low" "0" "$(echo "$B" | jq '.severity_histogram.low')"
check "tl5 sev_med" "0" "$(echo "$B" | jq '.severity_histogram.medium')"
check "tl5 sev_high" "0" "$(echo "$B" | jq '.severity_histogram.high')"
check "tl5 sev_crit" "1" "$(echo "$B" | jq '.severity_histogram.critical')"
check_float "tl5 std" "0.0" "$(echo "$B" | jq '.risk_std_dev')"

echo ""
echo "=== Test 6: Dominant Type Tiebreak ==="
TD1='{"threat_type":"port_scan","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
TD2='{"threat_type":"lateral_movement","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":60,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'
TD3='{"threat_type":"brute_force","source_ip":"10.0.0.3","first_seen":"2024-01-15T08:20:00Z","last_seen":"2024-01-15T08:25:00Z","risk_score":50,"enriched_risk_score":150.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n' "$TD1" "$TD2" "$TD3" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check "tl6 dom" '"brute_force"' "$(echo "$B" | jq '.dominant_type')"
check "tl6 tc" "3" "$(echo "$B" | jq '.threat_count')"

echo ""
echo "=== Test 7: Top-N Parameter ==="
TN1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":50,"enriched_risk_score":500.0,"threat_actors":["X"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
TN2='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:05:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
TN3='{"threat_type":"lateral_movement","source_ip":"10.0.0.3","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":60,"enriched_risk_score":300.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
TN4='{"threat_type":"data_exfiltration","source_ip":"10.0.0.4","first_seen":"2024-01-15T08:15:00Z","last_seen":"2024-01-15T08:25:00Z","risk_score":80,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'
TN5='{"threat_type":"privilege_escalation","source_ip":"10.0.0.5","user":"admin","timestamp":"2024-01-15T08:20:00Z","risk_score":70,"enriched_risk_score":400.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n%s\n%s\n' "$TN1" "$TN2" "$TN3" "$TN4" "$TN5" | ./secsentinel timeline --bucket-minutes 60 --top-n 2)
B=$(echo "$RESULT" | head -1)
check "tl7 topn len" "2" "$(echo "$B" | jq '.top_threats | length')"
check_float "tl7 top0 ers" "500.0" "$(echo "$B" | jq '.top_threats[0].enriched_risk_score')"
check_float "tl7 top1 ers" "400.0" "$(echo "$B" | jq '.top_threats[1].enriched_risk_score')"

echo ""
echo "=== Test 8: Single Threat Edge ==="
TX1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$TX1" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check "tl8 tc" "1" "$(echo "$B" | jq '.threat_count')"
check_float "tl8 std" "0.0" "$(echo "$B" | jq '.risk_std_dev')"
check_float "tl8 esc" "0.0" "$(echo "$B" | jq '.escalation_index')"
check "tl8 dom" '"brute_force"' "$(echo "$B" | jq '.dominant_type')"
check_float "tl8 risk_trend" "0.0" "$(echo "$B" | jq '.risk_trend')" "0.001"
check_float "tl8 burst" "0.0" "$(echo "$B" | jq '.burst_score')" "0.001"

echo ""
echo "=== Test 9: Error Handling ==="
echo '{}' | ./secsentinel timeline >/dev/null 2>&1; check "tl9 no flag" "1" "$?"
echo '{}' | ./secsentinel timeline --bucket-minutes 0 >/dev/null 2>&1; check "tl9 zero" "1" "$?"
echo 'not json' | ./secsentinel timeline --bucket-minutes 60 >/dev/null 2>&1; check "tl9 bad json" "2" "$?"

echo ""
echo "=== Test 10: 45-Min Bucket Epoch Alignment ==="
# 2024-01-15T08:00:00Z=1705305600. floor(1705305600/2700)=631594*2700=1705303800=07:30
# 2024-01-15T08:20:00Z=1705306800. floor(1705306800/2700)=631595*2700=1705306500=08:15
TA1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
TA2='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:20:00Z","last_seen":"2024-01-15T08:25:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n' "$TA1" "$TA2" | ./secsentinel timeline --bucket-minutes 45)
check "tl10 count" "2" "$(echo "$RESULT" | wc -l | tr -d ' ')"
B1=$(echo "$RESULT" | head -1)
B2=$(echo "$RESULT" | tail -1)
check "tl10 b1 start" '"2024-01-15T07:30:00Z"' "$(echo "$B1" | jq '.bucket_start')"
check "tl10 b1 end" '"2024-01-15T08:15:00Z"' "$(echo "$B1" | jq '.bucket_end')"
check "tl10 b2 start" '"2024-01-15T08:15:00Z"' "$(echo "$B2" | jq '.bucket_start')"
check "tl10 b2 end" '"2024-01-15T09:00:00Z"' "$(echo "$B2" | jq '.bucket_end')"

echo ""
echo "=== Test 11: Empty Actors ==="
TY1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":[],"ioc_severity":"none","max_ioc_confidence":0.0,"ioc_matches":[]}'
TY2='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:05:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":[],"ioc_severity":"none","max_ioc_confidence":0.0,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n' "$TY1" "$TY2" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check "tl11 actors" '[]' "$(echo "$B" | jq -c '.unique_actors')"
check "tl11 tc" "2" "$(echo "$B" | jq '.threat_count')"

echo ""
echo "=== Test 12: Escalation Timestamp Tiebreak ==="
# Same time: brute_force(low,1) < port_scan(high,3) alphabetically
# delta=3-1=+2. 2/(4*1)=0.5
TT1='{"threat_type":"port_scan","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
TT2='{"threat_type":"brute_force","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n' "$TT1" "$TT2" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check_float "tl12 esc" "0.5" "$(echo "$B" | jq '.escalation_index')"
check "tl12 dom" '"brute_force"' "$(echo "$B" | jq '.dominant_type')"
check_float "tl12 risk_trend" "0.0" "$(echo "$B" | jq '.risk_trend')" "0.001"
check_float "tl12 burst" "1.0" "$(echo "$B" | jq '.burst_score')" "0.001"

echo ""
echo "=== Test 13: Pipeline enrich | timeline ==="
cat > /tmp/ioc_tl.json << 'IOCEOF'
[{"id":"IOC-TL1","indicator":"10.0.0.50","indicator_type":"ipv4","threat_actor":"APT-29","confidence":0.90,"tags":["apt"],"severity":"critical","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24}]
IOCEOF
P1='{"threat_type":"brute_force","source_ip":"10.0.0.50","target_users":["root"],"first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:05:00Z","risk_score":50.0,"count":6}'
P2='{"threat_type":"brute_force","source_ip":"10.0.0.50","target_users":["admin"],"first_seen":"2024-01-15T10:30:00Z","last_seen":"2024-01-15T10:35:00Z","risk_score":40.0,"count":5}'
ENRICHED=$(printf '%s\n%s\n' "$P1" "$P2" | ./secsentinel enrich --ioc /tmp/ioc_tl.json --reference-time "2024-01-15T10:00:00Z")
RESULT=$(echo "$ENRICHED" | ./secsentinel timeline --bucket-minutes 60)
check "tl13 count" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check "tl13 tc" "2" "$(echo "$RESULT" | jq '.threat_count')"
check "tl13 actors" '["APT-29"]' "$(echo "$RESULT" | jq -c '.unique_actors')"

echo ""
echo "=== Test 14: Population Std Dev (not sample) ==="
# ers=100,200,300. mean=200. pop_var=(10000+0+10000)/3=6666.67. pop_std=81.65
# sample_std would be sqrt(10000)=100 (WRONG)
TV1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
TV2='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'
TV3='{"threat_type":"lateral_movement","source_ip":"10.0.0.3","first_seen":"2024-01-15T08:20:00Z","last_seen":"2024-01-15T08:25:00Z","risk_score":80,"enriched_risk_score":300.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n' "$TV1" "$TV2" "$TV3" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check_float "tl14 pop_std" "81.65" "$(echo "$B" | jq '.risk_std_dev')" "0.1"
check_float "tl14 avg" "200.0" "$(echo "$B" | jq '.avg_risk')"
check_float "tl14 esc" "0.25" "$(echo "$B" | jq '.escalation_index')"
check_float "tl14 risk_trend" "10.0" "$(echo "$B" | jq '.risk_trend')" "0.01"

echo ""
echo "=== Test 15: Regression - correlate still works ==="
TC1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
TC2='{"threat_type":"lateral_movement","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:30:00Z","last_seen":"2024-01-15T08:40:00Z","risk_score":120,"enriched_risk_score":350.0,"threat_actors":["APT-29"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n' "$TC1" "$TC2" | ./secsentinel correlate --time-window 60)
check "tl15 corr camp" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check_float "tl15 corr risk" "550.0" "$(echo "$RESULT" | jq '.combined_risk')"

echo ""
echo "=== Test 16: Risk Trend Same-Timestamp Guard ==="
TZ1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:05:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
TZ2='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:05:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":30,"enriched_risk_score":400.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
TZ3='{"threat_type":"lateral_movement","source_ip":"10.0.0.3","first_seen":"2024-01-15T08:05:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":60,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n' "$TZ1" "$TZ2" "$TZ3" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check "tl16 tc" "3" "$(echo "$B" | jq '.threat_count')"
check_float "tl16 risk_trend" "0.0" "$(echo "$B" | jq '.risk_trend')" "0.001"
check_float "tl16 burst" "1.0" "$(echo "$B" | jq '.burst_score')" "0.001"
check_float "tl16 avg" "233.33" "$(echo "$B" | jq '.avg_risk')" "0.1"

echo ""
echo "=== Test 17: Risk Trend with PE Timestamp ==="
TR1='{"threat_type":"port_scan","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
TR2='{"threat_type":"privilege_escalation","source_ip":"10.0.0.2","user":"admin","timestamp":"2024-01-15T08:30:00Z","risk_score":80,"enriched_risk_score":400.0,"threat_actors":["X"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n' "$TR1" "$TR2" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check "tl17 tc" "2" "$(echo "$B" | jq '.threat_count')"
check_float "tl17 risk_trend" "10.0" "$(echo "$B" | jq '.risk_trend')" "0.01"
check_float "tl17 burst" "0.03226" "$(echo "$B" | jq '.burst_score')" "0.001"

echo ""
echo "=== Test 18: Buckets Sorted by bucket_start Ascending ==="
SO1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:05:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
SO2='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
SO3='{"threat_type":"lateral_movement","source_ip":"10.0.0.3","first_seen":"2024-01-15T09:00:00Z","last_seen":"2024-01-15T09:05:00Z","risk_score":60,"enriched_risk_score":300.0,"threat_actors":["X"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n' "$SO1" "$SO2" "$SO3" | ./secsentinel timeline --bucket-minutes 60)
check "tl18 output count" "3" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check "tl18 first start" '"2024-01-15T08:00:00Z"' "$(echo "$RESULT" | sed -n '1p' | jq '.bucket_start')"
check "tl18 second start" '"2024-01-15T09:00:00Z"' "$(echo "$RESULT" | sed -n '2p' | jq '.bucket_start')"
check "tl18 third start" '"2024-01-15T10:00:00Z"' "$(echo "$RESULT" | sed -n '3p' | jq '.bucket_start')"

echo ""
echo "=== Test 19: type_distribution Only Includes Present Types ==="
TDI1='{"threat_type":"brute_force","source_ip":"10.0.1.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
TDI2='{"threat_type":"port_scan","source_ip":"10.0.1.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n' "$TDI1" "$TDI2" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check "tl19 has brute_force" "true" "$(echo "$B" | jq -r '.type_distribution | has("brute_force")')"
check "tl19 has port_scan" "true" "$(echo "$B" | jq -r '.type_distribution | has("port_scan")')"
check "tl19 omits absent lateral_movement" "false" "$(echo "$B" | jq -r '.type_distribution | has("lateral_movement")')"
check "tl19 omits absent data_exfiltration" "false" "$(echo "$B" | jq -r '.type_distribution | has("data_exfiltration")')"

echo ""
echo "=== Test 20: top_threats Default Limit Is 3 ==="
DT1='{"threat_type":"brute_force","source_ip":"10.0.2.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":10,"enriched_risk_score":500.0,"threat_actors":["X"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
DT2='{"threat_type":"port_scan","source_ip":"10.0.2.2","first_seen":"2024-01-15T08:05:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":20,"enriched_risk_score":400.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
DT3='{"threat_type":"lateral_movement","source_ip":"10.0.2.3","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":30,"enriched_risk_score":300.0,"threat_actors":["X"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'
DT4='{"threat_type":"data_exfiltration","source_ip":"10.0.2.4","first_seen":"2024-01-15T08:15:00Z","last_seen":"2024-01-15T08:20:00Z","risk_score":40,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.6,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n%s\n' "$DT1" "$DT2" "$DT3" "$DT4" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check "tl20 default top len" "3" "$(echo "$B" | jq '.top_threats | length')"
check_float "tl20 default top0" "500.0" "$(echo "$B" | jq '.top_threats[0].enriched_risk_score')"
check_float "tl20 default top1" "400.0" "$(echo "$B" | jq '.top_threats[1].enriched_risk_score')"
check_float "tl20 default top2" "300.0" "$(echo "$B" | jq '.top_threats[2].enriched_risk_score')"

echo ""
echo "=== Test 21: top_threats Tie-Break Uses Reference Time Then threat_type ==="
TTA='{"threat_type":"port_scan","source_ip":"10.0.3.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":10,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
TTB='{"threat_type":"brute_force","source_ip":"10.0.3.2","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":20,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"medium","max_ioc_confidence":0.6,"ioc_matches":[]}'
TTC='{"threat_type":"privilege_escalation","source_ip":"10.0.3.3","user":"admin","timestamp":"2024-01-15T08:30:00Z","risk_score":30,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.7,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n' "$TTA" "$TTB" "$TTC" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check "tl21 top tie first" '"brute_force"' "$(echo "$B" | jq '.top_threats[0].threat_type')"
check "tl21 top tie second" '"port_scan"' "$(echo "$B" | jq '.top_threats[1].threat_type')"
check "tl21 top tie third" '"privilege_escalation"' "$(echo "$B" | jq '.top_threats[2].threat_type')"
check "tl21 top tie uses PE timestamp" '"2024-01-15T08:30:00Z"' "$(echo "$B" | jq '.top_threats[2].timestamp')"

echo ""
echo "=== RESULTS ==="
echo "Passed: $PASS / $TOTAL"
echo "Failed: $FAIL / $TOTAL"
mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then echo "1.0" > /logs/verifier/reward.txt; else echo "0.0" > /logs/verifier/reward.txt; fi
