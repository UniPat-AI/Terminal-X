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

echo "=== Test 1: Correction - escalation_index uses abs deltas ==="
# 4 threats: none(0) -> medium(2) -> low(1) -> critical(4)
# deltas: +2, -1, +3. abs sum = 2+1+3 = 6. 6/(4*3) = 0.5
# OLD (positive only): 5/(4*3) = 0.4167
TE1='{"threat_type":"port_scan","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"none","max_ioc_confidence":0.0,"ioc_matches":[]}'
TE2='{"threat_type":"brute_force","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"medium","max_ioc_confidence":0.6,"ioc_matches":[]}'
TE3='{"threat_type":"lateral_movement","source_ip":"10.0.0.3","first_seen":"2024-01-15T08:20:00Z","last_seen":"2024-01-15T08:25:00Z","risk_score":60,"enriched_risk_score":150.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
TE4='{"threat_type":"data_exfiltration","source_ip":"10.0.0.4","first_seen":"2024-01-15T08:30:00Z","last_seen":"2024-01-15T08:40:00Z","risk_score":100,"enriched_risk_score":350.0,"threat_actors":["X"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n%s\n' "$TE1" "$TE2" "$TE3" "$TE4" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check_float "t1 esc_corrected" "0.5" "$(echo "$B" | jq '.escalation_index')" "0.001"
check "t1 tc" "4" "$(echo "$B" | jq '.threat_count')"

echo ""
echo "=== Test 2: Correction - Monotonic Escalation Unchanged ==="
# low(1) -> medium(2) -> high(3). deltas: +1, +1. abs sum = 2. Same as positive-only.
TV1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
TV2='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'
TV3='{"threat_type":"lateral_movement","source_ip":"10.0.0.3","first_seen":"2024-01-15T08:20:00Z","last_seen":"2024-01-15T08:25:00Z","risk_score":80,"enriched_risk_score":300.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n' "$TV1" "$TV2" "$TV3" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check_float "t2 esc" "0.25" "$(echo "$B" | jq '.escalation_index')"

echo ""
echo "=== Test 3: Correction - Pure De-escalation ==="
# critical(4) -> low(1). delta = -3. abs = 3. 3/(4*1) = 0.75
# OLD: positive only = 0/(4*1) = 0.0
TDE1='{"threat_type":"data_exfiltration","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":100,"enriched_risk_score":400.0,"threat_actors":["X"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
TDE2='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n' "$TDE1" "$TDE2" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check_float "t3 esc_deesc" "0.75" "$(echo "$B" | jq '.escalation_index')" "0.001"

echo ""
echo "=== Test 3b: Correction - Same Timestamp Ties Use threat_type ==="
# Same reference timestamp, so order must fall back to threat_type alphabetically:
# brute_force(critical) -> data_exfiltration(none) -> port_scan(critical)
# abs deltas = 4 + 4 = 8, escalation_index = 8 / (4 * 2) = 1.0
TT1='{"threat_type":"port_scan","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
TT2='{"threat_type":"brute_force","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
TT3='{"threat_type":"data_exfiltration","source_ip":"10.0.0.3","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":60,"enriched_risk_score":150.0,"threat_actors":["X"],"ioc_severity":"none","max_ioc_confidence":0.0,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n' "$TT1" "$TT2" "$TT3" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check_float "t3b esc_tie_order" "1.0" "$(echo "$B" | jq '.escalation_index')" "0.001"

echo ""
echo "=== Test 4: Aggregate Basic ==="
SNAP1='{"total_threats":3,"unique_sources":3,"active_campaigns":1,"max_campaign_size":2,"risk_category":"medium","mean_enriched_risk":200.0,"peak_bucket_avg":250.0,"peak_bucket_start":"2024-01-15T08:00:00Z","dominant_threat_type":"brute_force","top_actor":"APT-29","actor_threat_counts":{"APT-29":2,"Lazarus":1}}'
SNAP2='{"total_threats":2,"unique_sources":2,"active_campaigns":0,"max_campaign_size":0,"risk_category":"high","mean_enriched_risk":400.0,"peak_bucket_avg":400.0,"peak_bucket_start":"2024-01-15T09:00:00Z","dominant_threat_type":"lateral_movement","top_actor":"APT-29","actor_threat_counts":{"APT-29":2}}'
RESULT=$(printf '%s\n%s\n' "$SNAP1" "$SNAP2" | ./secsentinel aggregate)
check "t4 snap_count" "2" "$(echo "$RESULT" | jq '.snapshot_count')"
check "t4 total" "5" "$(echo "$RESULT" | jq '.total_threats')"
check "t4 campaigns" "1" "$(echo "$RESULT" | jq '.total_campaigns')"
# global_mean = (200*3 + 400*2)/(3+2) = (600+800)/5 = 1400/5 = 280
check_float "t4 mean" "280.0" "$(echo "$RESULT" | jq '.global_mean_risk')" "0.1"
check_float "t4 max_mean" "400.0" "$(echo "$RESULT" | jq '.global_max_mean_risk')"
check "t4 risk_cat" '"high"' "$(echo "$RESULT" | jq '.global_risk_category')"
check "t4 top_actor" '"APT-29"' "$(echo "$RESULT" | jq '.top_actor')"
check "t4 apt_count" "4" "$(echo "$RESULT" | jq '.combined_actor_counts["APT-29"]')"
check "t4 laz_count" "1" "$(echo "$RESULT" | jq '.combined_actor_counts["Lazarus"]')"
# brute_force dominates 1 snap, lateral_movement 1 snap -> tie -> alphabetical -> brute_force
check "t4 dom" '"brute_force"' "$(echo "$RESULT" | jq '.dominant_threat_type')"
# type_counts: brute_force=3 (from snap1), lateral_movement=2 (from snap2)
check "t4 tc_bf" "3" "$(echo "$RESULT" | jq '.type_counts["brute_force"]')"
check "t4 tc_lm" "2" "$(echo "$RESULT" | jq '.type_counts["lateral_movement"]')"

echo ""
echo "=== Test 5: Aggregate Empty ==="
RESULT=$(echo "" | ./secsentinel aggregate)
check "t5 snap_count" "0" "$(echo "$RESULT" | jq '.snapshot_count')"
check "t5 total" "0" "$(echo "$RESULT" | jq '.total_threats')"
check_float "t5 mean" "0.0" "$(echo "$RESULT" | jq '.global_mean_risk')"
check_float "t5 max_mean" "0.0" "$(echo "$RESULT" | jq '.global_max_mean_risk')"
check "t5 risk_cat" '"low"' "$(echo "$RESULT" | jq '.global_risk_category')"
check "t5 actor" '""' "$(echo "$RESULT" | jq '.top_actor')"
check "t5 dom" '""' "$(echo "$RESULT" | jq '.dominant_threat_type')"
check "t5 atc" '{}' "$(echo "$RESULT" | jq -c '.combined_actor_counts')"
check "t5 tc" '{}' "$(echo "$RESULT" | jq -c '.type_counts')"

echo ""
echo "=== Test 5b: Aggregate Zero-Threat Snapshots Keep Mean At Zero ==="
SNAP_EMPTY='{"total_threats":0,"unique_sources":0,"active_campaigns":0,"max_campaign_size":0,"risk_category":"low","mean_enriched_risk":0.0,"peak_bucket_avg":0.0,"peak_bucket_start":"","dominant_threat_type":"","top_actor":"","actor_threat_counts":{}}'
RESULT=$(printf '%s\n%s\n' "$SNAP_EMPTY" "$SNAP_EMPTY" | ./secsentinel aggregate)
check "t5b snap_count" "2" "$(echo "$RESULT" | jq '.snapshot_count')"
check "t5b total" "0" "$(echo "$RESULT" | jq '.total_threats')"
check_float "t5b mean" "0.0" "$(echo "$RESULT" | jq '.global_mean_risk')"
check_float "t5b max_mean" "0.0" "$(echo "$RESULT" | jq '.global_max_mean_risk')"
check "t5b risk_cat" '"low"' "$(echo "$RESULT" | jq '.global_risk_category')"

echo ""
echo "=== Test 6: Aggregate Weighted Mean ==="
# snap1: 10 threats, mean=100. snap2: 1 threat, mean=1000. weighted = (1000+1000)/11 = 2000/11 = 181.82
SNAP3='{"total_threats":10,"unique_sources":5,"active_campaigns":2,"max_campaign_size":3,"risk_category":"medium","mean_enriched_risk":100.0,"peak_bucket_avg":150.0,"peak_bucket_start":"2024-01-15T08:00:00Z","dominant_threat_type":"port_scan","top_actor":"X","actor_threat_counts":{"X":10}}'
SNAP4='{"total_threats":1,"unique_sources":1,"active_campaigns":0,"max_campaign_size":0,"risk_category":"critical","mean_enriched_risk":1000.0,"peak_bucket_avg":1000.0,"peak_bucket_start":"2024-01-15T09:00:00Z","dominant_threat_type":"data_exfiltration","top_actor":"Y","actor_threat_counts":{"Y":1}}'
RESULT=$(printf '%s\n%s\n' "$SNAP3" "$SNAP4" | ./secsentinel aggregate)
check_float "t6 mean" "181.82" "$(echo "$RESULT" | jq '.global_mean_risk')" "0.1"
check "t6 risk_cat" '"medium"' "$(echo "$RESULT" | jq '.global_risk_category')"
check "t6 top_actor" '"X"' "$(echo "$RESULT" | jq '.top_actor')"
check_float "t6 max_mean" "1000.0" "$(echo "$RESULT" | jq '.global_max_mean_risk')"

echo ""
echo "=== Test 6b: Aggregate top_actor Tiebreak ==="
SNAP_TA1='{"total_threats":1,"unique_sources":1,"active_campaigns":0,"max_campaign_size":0,"risk_category":"low","mean_enriched_risk":50.0,"peak_bucket_avg":50.0,"peak_bucket_start":"2024-01-15T08:00:00Z","dominant_threat_type":"brute_force","top_actor":"Zulu","actor_threat_counts":{"Zulu":1}}'
SNAP_TA2='{"total_threats":1,"unique_sources":1,"active_campaigns":0,"max_campaign_size":0,"risk_category":"low","mean_enriched_risk":50.0,"peak_bucket_avg":50.0,"peak_bucket_start":"2024-01-15T09:00:00Z","dominant_threat_type":"port_scan","top_actor":"Alpha","actor_threat_counts":{"Alpha":1}}'
RESULT=$(printf '%s\n%s\n' "$SNAP_TA1" "$SNAP_TA2" | ./secsentinel aggregate)
check "t6b top_actor" '"Alpha"' "$(echo "$RESULT" | jq '.top_actor')"
check "t6b zulu_count" "1" "$(echo "$RESULT" | jq '.combined_actor_counts["Zulu"]')"
check "t6b alpha_count" "1" "$(echo "$RESULT" | jq '.combined_actor_counts["Alpha"]')"

echo ""
echo "=== Test 7: Aggregate Dominant Type Tiebreak ==="
# 3 snapshots: bf, lm, bf. bf dominates 2, lm 1. bf wins.
SNAP5='{"total_threats":2,"unique_sources":2,"active_campaigns":0,"max_campaign_size":0,"risk_category":"medium","mean_enriched_risk":200.0,"peak_bucket_avg":200.0,"peak_bucket_start":"2024-01-15T08:00:00Z","dominant_threat_type":"brute_force","top_actor":"X","actor_threat_counts":{"X":2}}'
SNAP6='{"total_threats":3,"unique_sources":3,"active_campaigns":1,"max_campaign_size":2,"risk_category":"high","mean_enriched_risk":300.0,"peak_bucket_avg":300.0,"peak_bucket_start":"2024-01-15T09:00:00Z","dominant_threat_type":"lateral_movement","top_actor":"Y","actor_threat_counts":{"Y":3}}'
SNAP7='{"total_threats":1,"unique_sources":1,"active_campaigns":0,"max_campaign_size":0,"risk_category":"low","mean_enriched_risk":50.0,"peak_bucket_avg":50.0,"peak_bucket_start":"2024-01-15T10:00:00Z","dominant_threat_type":"brute_force","top_actor":"X","actor_threat_counts":{"X":1}}'
RESULT=$(printf '%s\n%s\n%s\n' "$SNAP5" "$SNAP6" "$SNAP7" | ./secsentinel aggregate)
check "t7 dom" '"brute_force"' "$(echo "$RESULT" | jq '.dominant_threat_type')"
check "t7 tc_bf" "3" "$(echo "$RESULT" | jq '.type_counts["brute_force"]')"
check "t7 tc_lm" "3" "$(echo "$RESULT" | jq '.type_counts["lateral_movement"]')"

echo ""
echo "=== Test 8: Pipeline snapshot | aggregate ==="
T1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
T2='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:15:00Z","last_seen":"2024-01-15T08:20:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["Lazarus"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
SNAP_A=$(printf '%s\n%s\n' "$T1" "$T2" | ./secsentinel snapshot)
T3='{"threat_type":"lateral_movement","source_ip":"10.0.0.3","first_seen":"2024-01-15T09:00:00Z","last_seen":"2024-01-15T09:10:00Z","risk_score":80,"enriched_risk_score":300.0,"threat_actors":["APT-29"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
SNAP_B=$(echo "$T3" | ./secsentinel snapshot)
RESULT=$(printf '%s\n%s\n' "$SNAP_A" "$SNAP_B" | ./secsentinel aggregate)
check "t8 snap_count" "2" "$(echo "$RESULT" | jq '.snapshot_count')"
check "t8 total" "3" "$(echo "$RESULT" | jq '.total_threats')"
check "t8 apt_count" "2" "$(echo "$RESULT" | jq '.combined_actor_counts["APT-29"]')"

echo ""
echo "=== Test 9: Regression - alert still works ==="
cat > /tmp/rules_r7.json << 'EOF'
[{"id":"R001","name":"All BF","priority":3,"conditions":{"threat_types":["brute_force"]}}]
EOF
RA1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$RA1" | ./secsentinel alert --rules /tmp/rules_r7.json)
check "t9 count" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check_float "t9 pri" "600.0" "$(echo "$RESULT" | jq '.alert_priority')"

echo ""
echo "=== Test 10: Regression - correlate still works ==="
RC1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RC2='{"threat_type":"lateral_movement","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:30:00Z","last_seen":"2024-01-15T08:40:00Z","risk_score":120,"enriched_risk_score":350.0,"threat_actors":["APT-29"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n' "$RC1" "$RC2" | ./secsentinel correlate --time-window 60)
check "t10 camp" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check_float "t10 risk" "550.0" "$(echo "$RESULT" | jq '.combined_risk')"

echo ""
echo "=== Test 11: Aggregate Error Handling ==="
echo 'not json' | ./secsentinel aggregate >/dev/null 2>&1; check "t11 bad_json" "2" "$?"

echo ""
echo "=== RESULTS ==="
echo "Passed: $PASS / $TOTAL"
echo "Failed: $FAIL / $TOTAL"
mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then echo "1.0" > /logs/verifier/reward.txt; else echo "0.0" > /logs/verifier/reward.txt; fi
