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

echo "=== Test 1: Basic Increasing Diff ==="
SNAP_A='{"snapshot_count":2,"total_threats":5,"total_campaigns":1,"global_mean_risk":200.0,"global_max_mean_risk":300.0,"global_risk_category":"medium","combined_actor_counts":{"APT-29":3,"Lazarus":2},"top_actor":"APT-29","dominant_threat_type":"brute_force","type_counts":{"brute_force":3,"port_scan":2}}'
SNAP_B='{"snapshot_count":3,"total_threats":8,"total_campaigns":3,"global_mean_risk":350.0,"global_max_mean_risk":500.0,"global_risk_category":"high","combined_actor_counts":{"APT-29":5,"Lazarus":1,"APT-41":2},"top_actor":"APT-29","dominant_threat_type":"brute_force","type_counts":{"brute_force":5,"lateral_movement":3}}'
RESULT=$(printf '%s\n%s\n' "$SNAP_A" "$SNAP_B" | ./secsentinel diff)
check "t1 threat_delta" "3" "$(echo "$RESULT" | jq '.threat_count_delta')"
check_float "t1 threat_pct" "60.0" "$(echo "$RESULT" | jq '.threat_count_pct_change')" "0.01"
check_float "t1 risk_delta" "150.0" "$(echo "$RESULT" | jq '.risk_delta')" "0.01"
check_float "t1 risk_pct" "75.0" "$(echo "$RESULT" | jq '.risk_pct_change')" "0.01"
check "t1 trend" '"increasing"' "$(echo "$RESULT" | jq '.risk_trend')"
check "t1 new" '["APT-41"]' "$(echo "$RESULT" | jq -c '.new_actors')"
check "t1 gone" '[]' "$(echo "$RESULT" | jq -c '.gone_actors')"
check "t1 persist" '["APT-29","Lazarus"]' "$(echo "$RESULT" | jq -c '.persistent_actors')"
check "t1 camp_delta" "2" "$(echo "$RESULT" | jq '.campaign_delta')"
check "t1 escalation" "true" "$(echo "$RESULT" | jq '.escalation')"
check "t1 cat_from" '"medium"' "$(echo "$RESULT" | jq '.risk_category_change.from')"
check "t1 cat_to" '"high"' "$(echo "$RESULT" | jq '.risk_category_change.to')"

echo ""
echo "=== Test 2: Decreasing Risk ==="
SNAP_C='{"snapshot_count":2,"total_threats":10,"total_campaigns":3,"global_mean_risk":400.0,"global_max_mean_risk":500.0,"global_risk_category":"high","combined_actor_counts":{"X":5,"Y":3,"Z":2},"top_actor":"X","dominant_threat_type":"lateral_movement","type_counts":{"lateral_movement":10}}'
SNAP_D='{"snapshot_count":1,"total_threats":5,"total_campaigns":1,"global_mean_risk":150.0,"global_max_mean_risk":150.0,"global_risk_category":"medium","combined_actor_counts":{"X":3,"Y":2},"top_actor":"X","dominant_threat_type":"port_scan","type_counts":{"port_scan":5}}'
RESULT=$(printf '%s\n%s\n' "$SNAP_C" "$SNAP_D" | ./secsentinel diff)
check "t2 threat_delta" "-5" "$(echo "$RESULT" | jq '.threat_count_delta')"
check_float "t2 threat_pct" "-50.0" "$(echo "$RESULT" | jq '.threat_count_pct_change')" "0.01"
check_float "t2 risk_pct" "-62.5" "$(echo "$RESULT" | jq '.risk_pct_change')" "0.01"
check "t2 trend" '"decreasing"' "$(echo "$RESULT" | jq '.risk_trend')"
check "t2 gone" '["Z"]' "$(echo "$RESULT" | jq -c '.gone_actors')"
check "t2 escalation" "false" "$(echo "$RESULT" | jq '.escalation')"
check "t2 z_delta" "-2" "$(echo "$RESULT" | jq '.actor_count_deltas["Z"]')"
check "t2 type_lm" "-10" "$(echo "$RESULT" | jq '.type_shift["lateral_movement"]')"
check "t2 type_ps" "5" "$(echo "$RESULT" | jq '.type_shift["port_scan"]')"

echo ""
echo "=== Test 3: Zero Division Edge Case ==="
SNAP_E='{"snapshot_count":0,"total_threats":0,"total_campaigns":0,"global_mean_risk":0.0,"global_max_mean_risk":0.0,"global_risk_category":"low","combined_actor_counts":{},"top_actor":"","dominant_threat_type":"","type_counts":{}}'
SNAP_F='{"snapshot_count":1,"total_threats":3,"total_campaigns":1,"global_mean_risk":200.0,"global_max_mean_risk":200.0,"global_risk_category":"medium","combined_actor_counts":{"A":3},"top_actor":"A","dominant_threat_type":"brute_force","type_counts":{"brute_force":3}}'
RESULT=$(printf '%s\n%s\n' "$SNAP_E" "$SNAP_F" | ./secsentinel diff)
check "t3 threat_delta" "3" "$(echo "$RESULT" | jq '.threat_count_delta')"
check_float "t3 threat_pct" "100.0" "$(echo "$RESULT" | jq '.threat_count_pct_change')" "0.01"
check_float "t3 risk_pct" "100.0" "$(echo "$RESULT" | jq '.risk_pct_change')" "0.01"
check "t3 new" '["A"]' "$(echo "$RESULT" | jq -c '.new_actors')"
check "t3 persist" '[]' "$(echo "$RESULT" | jq -c '.persistent_actors')"
check "t3 escalation" "true" "$(echo "$RESULT" | jq '.escalation')"

echo ""
echo "=== Test 4: No Change (Stable) ==="
SNAP_G='{"snapshot_count":2,"total_threats":4,"total_campaigns":1,"global_mean_risk":250.0,"global_max_mean_risk":300.0,"global_risk_category":"high","combined_actor_counts":{"APT-29":4},"top_actor":"APT-29","dominant_threat_type":"brute_force","type_counts":{"brute_force":4}}'
RESULT=$(printf '%s\n%s\n' "$SNAP_G" "$SNAP_G" | ./secsentinel diff)
check "t4 threat_delta" "0" "$(echo "$RESULT" | jq '.threat_count_delta')"
check_float "t4 threat_pct" "0.0" "$(echo "$RESULT" | jq '.threat_count_pct_change')" "0.01"
check "t4 trend" '"stable"' "$(echo "$RESULT" | jq '.risk_trend')"
check "t4 escalation" "false" "$(echo "$RESULT" | jq '.escalation')"
check "t4 new" '[]' "$(echo "$RESULT" | jq -c '.new_actors')"
check "t4 gone" '[]' "$(echo "$RESULT" | jq -c '.gone_actors')"
check "t4 persist" '["APT-29"]' "$(echo "$RESULT" | jq -c '.persistent_actors')"
check "t4 actor_delta" "0" "$(echo "$RESULT" | jq '.actor_count_deltas["APT-29"]')"

echo ""
echo "=== Test 4b: Zero Baseline With Zero Delta ==="
SNAP_Z='{"snapshot_count":0,"total_threats":0,"total_campaigns":0,"global_mean_risk":0.0,"global_max_mean_risk":0.0,"global_risk_category":"low","combined_actor_counts":{},"top_actor":"","dominant_threat_type":"","type_counts":{}}'
RESULT=$(printf '%s\n%s\n' "$SNAP_Z" "$SNAP_Z" | ./secsentinel diff)
check "t4b threat_delta" "0" "$(echo "$RESULT" | jq '.threat_count_delta')"
check_float "t4b threat_pct" "0.0" "$(echo "$RESULT" | jq '.threat_count_pct_change')" "0.01"
check_float "t4b risk_delta" "0.0" "$(echo "$RESULT" | jq '.risk_delta')" "0.01"
check_float "t4b risk_pct" "0.0" "$(echo "$RESULT" | jq '.risk_pct_change')" "0.01"
check "t4b trend" '"stable"' "$(echo "$RESULT" | jq '.risk_trend')"

echo ""
echo "=== Test 5: Actor Count Deltas Include All Actors ==="
# Verify that actors only in one side get proper delta (not omitted)
RESULT=$(printf '%s\n%s\n' "$SNAP_A" "$SNAP_B" | ./secsentinel diff)
check "t5 apt29_delta" "2" "$(echo "$RESULT" | jq '.actor_count_deltas["APT-29"]')"
check "t5 lazarus_delta" "-1" "$(echo "$RESULT" | jq '.actor_count_deltas["Lazarus"]')"
check "t5 apt41_delta" "2" "$(echo "$RESULT" | jq '.actor_count_deltas["APT-41"]')"

echo ""
echo "=== Test 5b: Actor Lists Sorted Alphabetically ==="
SNAP_SORT_A='{"snapshot_count":1,"total_threats":2,"total_campaigns":1,"global_mean_risk":100.0,"global_max_mean_risk":100.0,"global_risk_category":"medium","combined_actor_counts":{"Zulu":1,"Bravo":1,"Echo":1},"top_actor":"Zulu","dominant_threat_type":"brute_force","type_counts":{"brute_force":2}}'
SNAP_SORT_B='{"snapshot_count":1,"total_threats":3,"total_campaigns":1,"global_mean_risk":120.0,"global_max_mean_risk":120.0,"global_risk_category":"medium","combined_actor_counts":{"Alpha":1,"Bravo":2,"Echo":1},"top_actor":"Bravo","dominant_threat_type":"brute_force","type_counts":{"brute_force":3}}'
RESULT=$(printf '%s\n%s\n' "$SNAP_SORT_A" "$SNAP_SORT_B" | ./secsentinel diff)
check "t5b new_sorted" '["Alpha"]' "$(echo "$RESULT" | jq -c '.new_actors')"
check "t5b gone_sorted" '["Zulu"]' "$(echo "$RESULT" | jq -c '.gone_actors')"
check "t5b persist_sorted" '["Bravo","Echo"]' "$(echo "$RESULT" | jq -c '.persistent_actors')"

echo ""
echo "=== Test 6: Type Shift With Mixed Changes ==="
RESULT=$(printf '%s\n%s\n' "$SNAP_A" "$SNAP_B" | ./secsentinel diff)
check "t6 bf_shift" "2" "$(echo "$RESULT" | jq '.type_shift["brute_force"]')"
check "t6 lm_shift" "3" "$(echo "$RESULT" | jq '.type_shift["lateral_movement"]')"
check "t6 ps_shift" "-2" "$(echo "$RESULT" | jq '.type_shift["port_scan"]')"

echo ""
echo "=== Test 6b: Type Shift Includes Zero Deltas For Shared Types ==="
SNAP_TYPE_A='{"snapshot_count":1,"total_threats":4,"total_campaigns":1,"global_mean_risk":100.0,"global_max_mean_risk":100.0,"global_risk_category":"medium","combined_actor_counts":{},"top_actor":"","dominant_threat_type":"brute_force","type_counts":{"brute_force":2,"port_scan":2}}'
SNAP_TYPE_B='{"snapshot_count":1,"total_threats":5,"total_campaigns":2,"global_mean_risk":150.0,"global_max_mean_risk":150.0,"global_risk_category":"medium","combined_actor_counts":{},"top_actor":"","dominant_threat_type":"brute_force","type_counts":{"brute_force":2,"port_scan":5}}'
RESULT=$(printf '%s\n%s\n' "$SNAP_TYPE_A" "$SNAP_TYPE_B" | ./secsentinel diff)
check "t6b bf_zero" "0" "$(echo "$RESULT" | jq '.type_shift["brute_force"]')"
check "t6b ps_delta" "3" "$(echo "$RESULT" | jq '.type_shift["port_scan"]')"
check "t6b camp_delta" "1" "$(echo "$RESULT" | jq '.campaign_delta')"

echo ""
echo "=== Test 7: Pipeline snapshot | aggregate | diff ==="
T1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
T2='{"threat_type":"lateral_movement","source_ip":"10.0.0.2","first_seen":"2024-01-15T09:00:00Z","last_seen":"2024-01-15T09:10:00Z","risk_score":80,"enriched_risk_score":400.0,"threat_actors":["APT-29"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
SNAP_X=$(echo "$T1" | ./secsentinel snapshot)
SNAP_Y=$(echo "$T2" | ./secsentinel snapshot)
AGG_1=$(echo "$SNAP_X" | ./secsentinel aggregate)
AGG_2=$(echo "$SNAP_Y" | ./secsentinel aggregate)
RESULT=$(printf '%s\n%s\n' "$AGG_1" "$AGG_2" | ./secsentinel diff)
check "t7 trend" '"increasing"' "$(echo "$RESULT" | jq '.risk_trend')"
check "t7 escalation" "true" "$(echo "$RESULT" | jq '.escalation')"

echo ""
echo "=== Test 8: Error Handling ==="
echo '{}' | ./secsentinel diff >/dev/null 2>&1; check "t8 one_line" "1" "$?"
echo 'not json' | ./secsentinel diff >/dev/null 2>&1; check "t8 bad_json" "2" "$?"
printf '' | ./secsentinel diff >/dev/null 2>&1; check "t8 empty" "1" "$?"

echo ""
echo "=== Test 9: Regression - prioritize still works ==="
RP='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$RP" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check "t9 has_score" "true" "$(echo "$RESULT" | jq 'has("priority_score")')"
check "t9 label" '"high"' "$(echo "$RESULT" | jq '.priority_label')"

echo ""
echo "=== Test 10: Regression - aggregate still works ==="
SNAP_R='{"total_threats":3,"unique_sources":3,"active_campaigns":1,"max_campaign_size":2,"risk_category":"medium","mean_enriched_risk":200.0,"peak_bucket_avg":250.0,"peak_bucket_start":"2024-01-15T08:00:00Z","dominant_threat_type":"brute_force","top_actor":"APT-29","actor_threat_counts":{"APT-29":2,"Lazarus":1}}'
RESULT=$(echo "$SNAP_R" | ./secsentinel aggregate)
check "t10 total" "3" "$(echo "$RESULT" | jq '.total_threats')"

echo ""
echo "=== RESULTS ==="
echo "Passed: $PASS / $TOTAL"
echo "Failed: $FAIL / $TOTAL"
mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then echo "1.0" > /logs/verifier/reward.txt; else echo "0.0" > /logs/verifier/reward.txt; fi
