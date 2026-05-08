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

echo "=== Test 1: Prioritize - New Half-Life (30min old) ==="
# age=30min, half-life=30 -> recency = 2^(-30/30) = 2^(-1) = 0.5
# severity=high(3) -> 0.75, risk=200/500=0.4, conf=0.8, actors=1/3=0.333
# score = 0.30*0.75 + 0.25*0.5 + 0.25*0.4 + 0.15*0.8 + 0.05*0.333 = 0.58667
P1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T07:30:00Z","last_seen":"2024-01-15T07:40:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$P1" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check_float "t1 score" "0.58667" "$(echo "$RESULT" | jq '.priority_score')" "0.001"
check_float "t1 recency" "0.5" "$(echo "$RESULT" | jq '.components.recency')" "0.001"
check "t1 label" '"high"' "$(echo "$RESULT" | jq '.priority_label')"

echo ""
echo "=== Test 2: Prioritize - New Half-Life (60min old) ==="
# age=60min, half-life=30 -> recency = 2^(-60/30) = 2^(-2) = 0.25
# score = 0.30*0.75 + 0.25*0.25 + 0.25*0.4 + 0.15*0.8 + 0.05*0.333 = 0.52417
P2='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T07:00:00Z","last_seen":"2024-01-15T07:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$P2" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check_float "t2 score" "0.52417" "$(echo "$RESULT" | jq '.priority_score')" "0.001"
check_float "t2 recency" "0.25" "$(echo "$RESULT" | jq '.components.recency')" "0.001"

echo ""
echo "=== Test 3: Prioritize - At Reference Time (unchanged) ==="
# age=0, recency=1.0 regardless of half-life
# score = 0.30*0.75 + 0.25*1.0 + 0.25*0.4 + 0.15*0.8 + 0.05*0.333 = 0.71167
P3='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$P3" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check_float "t3 score" "0.71167" "$(echo "$RESULT" | jq '.priority_score')" "0.001"
check_float "t3 recency" "1.0" "$(echo "$RESULT" | jq '.components.recency')" "0.001"

echo ""
echo "=== Test 4: Track - Basic Grouping ==="
E1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":300.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
E2='{"threat_type":"port_scan","source_ip":"10.0.0.1","first_seen":"2024-01-15T09:00:00Z","last_seen":"2024-01-15T09:05:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":[],"ioc_severity":"low","max_ioc_confidence":0.3,"ioc_matches":[]}'
E3='{"threat_type":"lateral_movement","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:15:00Z","last_seen":"2024-01-15T08:25:00Z","risk_score":80,"enriched_risk_score":400.0,"threat_actors":["APT-41"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n' "$E1" "$E2" "$E3" | ./secsentinel track)
# First line should be 10.0.0.2 (max_risk=400)
LINE1=$(echo "$RESULT" | head -1)
LINE2=$(echo "$RESULT" | tail -1)
check "t4 first_ip" '"10.0.0.2"' "$(echo "$LINE1" | jq '.source_ip')"
check "t4 first_count" "1" "$(echo "$LINE1" | jq '.event_count')"
check_float "t4 first_risk" "400.0" "$(echo "$LINE1" | jq '.max_enriched_risk')" "0.01"
check "t4 first_types" '["lateral_movement"]' "$(echo "$LINE1" | jq -c '.threat_types')"
check "t4 first_actors" '["APT-41"]' "$(echo "$LINE1" | jq -c '.threat_actors')"
check "t4 first_level" '"high"' "$(echo "$LINE1" | jq '.threat_level')"
# Second line should be 10.0.0.1 (max_risk=300)
check "t4 second_ip" '"10.0.0.1"' "$(echo "$LINE2" | jq '.source_ip')"
check "t4 second_count" "2" "$(echo "$LINE2" | jq '.event_count')"
check_float "t4 second_risk" "300.0" "$(echo "$LINE2" | jq '.max_enriched_risk')" "0.01"
check "t4 second_types" '["brute_force","port_scan"]' "$(echo "$LINE2" | jq -c '.threat_types')"
check "t4 second_actors" '["APT-29"]' "$(echo "$LINE2" | jq -c '.threat_actors')"
check "t4 second_first_act" '"2024-01-15T08:00:00Z"' "$(echo "$LINE2" | jq '.first_activity')"
check "t4 second_last_act" '"2024-01-15T09:05:00Z"' "$(echo "$LINE2" | jq '.last_activity')"
check "t4 second_level" '"high"' "$(echo "$LINE2" | jq '.threat_level')"

echo ""
echo "=== Test 5: Track - Critical Threshold (event count) ==="
EC='{"threat_type":"port_scan","source_ip":"10.0.0.5","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:01:00Z","risk_score":10,"enriched_risk_score":50.0,"threat_actors":[],"ioc_severity":"low","max_ioc_confidence":0.2,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n%s\n%s\n' "$EC" "$EC" "$EC" "$EC" "$EC" | ./secsentinel track)
check "t5 count" "5" "$(echo "$RESULT" | jq '.event_count')"
check "t5 level" '"critical"' "$(echo "$RESULT" | jq '.threat_level')"

echo ""
echo "=== Test 6: Track - Critical Threshold (high risk) ==="
EH='{"threat_type":"data_exfiltration","source_ip":"10.0.0.6","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:30:00Z","risk_score":100,"enriched_risk_score":600.0,"threat_actors":["APT-29","Lazarus"],"ioc_severity":"critical","max_ioc_confidence":0.95,"ioc_matches":[]}'
RESULT=$(echo "$EH" | ./secsentinel track)
check "t6 count" "1" "$(echo "$RESULT" | jq '.event_count')"
check_float "t6 risk" "600.0" "$(echo "$RESULT" | jq '.max_enriched_risk')" "0.01"
check "t6 level" '"critical"' "$(echo "$RESULT" | jq '.threat_level')"
check "t6 actors" '["APT-29","Lazarus"]' "$(echo "$RESULT" | jq -c '.threat_actors')"

echo ""
echo "=== Test 7: Track - Sorting Tie-Break ==="
ET1='{"threat_type":"brute_force","source_ip":"10.0.0.9","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
ET2='{"threat_type":"port_scan","source_ip":"10.0.0.3","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["Y"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n' "$ET1" "$ET2" | ./secsentinel track)
check "t7 first_ip" '"10.0.0.3"' "$(echo "$RESULT" | head -1 | jq '.source_ip')"
check "t7 second_ip" '"10.0.0.9"' "$(echo "$RESULT" | tail -1 | jq '.source_ip')"

echo ""
echo "=== Test 8: Track - Medium and Low Levels ==="
EM='{"threat_type":"port_scan","source_ip":"10.0.0.7","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":20,"enriched_risk_score":80.0,"threat_actors":[],"ioc_severity":"low","max_ioc_confidence":0.3,"ioc_matches":[]}'
# Two events from same IP: event_count=2, max_risk=80 -> medium (count>=2)
RESULT=$(printf '%s\n%s\n' "$EM" "$EM" | ./secsentinel track)
check "t8 medium_level" '"medium"' "$(echo "$RESULT" | jq '.threat_level')"
check "t8 medium_count" "2" "$(echo "$RESULT" | jq '.event_count')"
# Single event, low risk -> low
EL='{"threat_type":"port_scan","source_ip":"10.0.0.8","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:02:00Z","risk_score":10,"enriched_risk_score":30.0,"threat_actors":[],"ioc_severity":"none","max_ioc_confidence":0.1,"ioc_matches":[]}'
RESULT=$(echo "$EL" | ./secsentinel track)
check "t8 low_level" '"low"' "$(echo "$RESULT" | jq '.threat_level')"
check "t8 low_actors" '[]' "$(echo "$RESULT" | jq -c '.threat_actors')"

echo ""
echo "=== Test 8b: Track - Unique Sorted Types And Actors ==="
EU1='{"threat_type":"port_scan","source_ip":"10.0.0.10","first_seen":"2024-01-15T08:30:00Z","last_seen":"2024-01-15T08:40:00Z","risk_score":20,"enriched_risk_score":120.0,"threat_actors":["Zulu","Alpha"],"ioc_severity":"medium","max_ioc_confidence":0.4,"ioc_matches":[]}'
EU2='{"threat_type":"brute_force","source_ip":"10.0.0.10","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T09:10:00Z","risk_score":40,"enriched_risk_score":180.0,"threat_actors":["Alpha","Bravo"],"ioc_severity":"high","max_ioc_confidence":0.7,"ioc_matches":[]}'
EU3='{"threat_type":"port_scan","source_ip":"10.0.0.10","first_seen":"2024-01-15T07:50:00Z","last_seen":"2024-01-15T09:20:00Z","risk_score":15,"enriched_risk_score":90.0,"threat_actors":["Zulu"],"ioc_severity":"low","max_ioc_confidence":0.2,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n' "$EU1" "$EU2" "$EU3" | ./secsentinel track)
check "t8b types_unique_sorted" '["brute_force","port_scan"]' "$(echo "$RESULT" | jq -c '.threat_types')"
check "t8b actors_unique_sorted" '["Alpha","Bravo","Zulu"]' "$(echo "$RESULT" | jq -c '.threat_actors')"
check "t8b first_activity" '"2024-01-15T07:50:00Z"' "$(echo "$RESULT" | jq '.first_activity')"
check "t8b last_activity" '"2024-01-15T09:20:00Z"' "$(echo "$RESULT" | jq '.last_activity')"

echo ""
echo "=== Test 8c: Track - Exact Threat Level Boundaries ==="
TB1='{"threat_type":"port_scan","source_ip":"10.0.0.11","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:01:00Z","risk_score":10,"enriched_risk_score":150.0,"threat_actors":[],"ioc_severity":"low","max_ioc_confidence":0.1,"ioc_matches":[]}'
TB2='{"threat_type":"port_scan","source_ip":"10.0.0.12","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:01:00Z","risk_score":10,"enriched_risk_score":300.0,"threat_actors":[],"ioc_severity":"low","max_ioc_confidence":0.1,"ioc_matches":[]}'
TB3='{"threat_type":"port_scan","source_ip":"10.0.0.13","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:01:00Z","risk_score":10,"enriched_risk_score":500.0,"threat_actors":[],"ioc_severity":"low","max_ioc_confidence":0.1,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n' "$TB1" "$TB2" "$TB3" | ./secsentinel track)
check "t8c first_ip" '"10.0.0.13"' "$(echo "$RESULT" | head -1 | jq '.source_ip')"
check "t8c first_level" '"critical"' "$(echo "$RESULT" | head -1 | jq '.threat_level')"
check "t8c second_ip" '"10.0.0.12"' "$(echo "$RESULT" | sed -n '2p' | jq '.source_ip')"
check "t8c second_level" '"high"' "$(echo "$RESULT" | sed -n '2p' | jq '.threat_level')"
check "t8c third_ip" '"10.0.0.11"' "$(echo "$RESULT" | tail -1 | jq '.source_ip')"
check "t8c third_level" '"medium"' "$(echo "$RESULT" | tail -1 | jq '.threat_level')"

echo ""
echo "=== Test 8d: Prioritize - PE Timestamp And Future Clamp Unchanged ==="
PPET='{"threat_type":"privilege_escalation","source_ip":"10.0.0.14","user":"admin","timestamp":"2024-01-15T08:30:00Z","first_seen":"2024-01-15T06:00:00Z","last_seen":"2024-01-15T08:30:00Z","risk_score":80,"enriched_risk_score":350.0,"threat_actors":["APT-29","Lazarus"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
RESULT=$(echo "$PPET" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check "t8d ref_time" '"2024-01-15T08:30:00Z"' "$(echo "$RESULT" | jq '.reference_time')"
check_float "t8d recency_future" "1.0" "$(echo "$RESULT" | jq '.components.recency')" "0.001"
check_float "t8d score" "0.89333" "$(echo "$RESULT" | jq '.priority_score')" "0.001"

echo ""
echo "=== Test 9: Track - Error Handling ==="
echo 'not json' | ./secsentinel track >/dev/null 2>&1; check "t9 bad_json" "2" "$?"
printf '' | ./secsentinel track >/dev/null 2>&1; check "t9 empty" "0" "$?"
EMPTY_LINES=$(printf '' | ./secsentinel track 2>/dev/null | wc -l | tr -d ' ')
check "t9 empty_no_output" "0" "$EMPTY_LINES"

echo ""
echo "=== Test 10: Regression - diff still works ==="
SNAP_G='{"snapshot_count":2,"total_threats":4,"total_campaigns":1,"global_mean_risk":250.0,"global_max_mean_risk":300.0,"global_risk_category":"high","combined_actor_counts":{"APT-29":4},"top_actor":"APT-29","dominant_threat_type":"brute_force","type_counts":{"brute_force":4}}'
RESULT=$(printf '%s\n%s\n' "$SNAP_G" "$SNAP_G" | ./secsentinel diff)
check "t10 threat_delta" "0" "$(echo "$RESULT" | jq '.threat_count_delta')"
check "t10 trend" '"stable"' "$(echo "$RESULT" | jq '.risk_trend')"
check "t10 escalation" "false" "$(echo "$RESULT" | jq '.escalation')"

echo ""
echo "=== Test 11: Regression - aggregate still works ==="
SNAP_R='{"total_threats":3,"unique_sources":3,"active_campaigns":1,"max_campaign_size":2,"risk_category":"medium","mean_enriched_risk":200.0,"peak_bucket_avg":250.0,"peak_bucket_start":"2024-01-15T08:00:00Z","dominant_threat_type":"brute_force","top_actor":"APT-29","actor_threat_counts":{"APT-29":2,"Lazarus":1}}'
RESULT=$(echo "$SNAP_R" | ./secsentinel aggregate)
check "t11 total" "3" "$(echo "$RESULT" | jq '.total_threats')"

echo ""
echo "=== RESULTS ==="
echo "Passed: $PASS / $TOTAL"
echo "Failed: $FAIL / $TOTAL"
mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then echo "1.0" > /logs/verifier/reward.txt; else echo "0.0" > /logs/verifier/reward.txt; fi
