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

echo "=== Test 1: Conflict - Timeline Dominant Type ERS Tiebreak ==="
# 3 threats, each different type (count tie = 1 each).
# brute_force ERS=100, lateral_movement ERS=300, port_scan ERS=200
# Old behavior (alphabetical): brute_force wins
# New behavior (highest avg ERS): lateral_movement wins (300 > 200 > 100)
TC1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
TC2='{"threat_type":"lateral_movement","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":60,"enriched_risk_score":300.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
TC3='{"threat_type":"port_scan","source_ip":"10.0.0.3","first_seen":"2024-01-15T08:20:00Z","last_seen":"2024-01-15T08:25:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n' "$TC1" "$TC2" "$TC3" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check "t1 dom" '"lateral_movement"' "$(echo "$B" | jq '.dominant_type')"
check "t1 tc" "3" "$(echo "$B" | jq '.threat_count')"

echo ""
echo "=== Test 2: Conflict - ERS Tiebreak with Count > 1 ==="
# 4 threats: 2 brute_force (ERS 100, 200 -> avg 150), 2 port_scan (ERS 300, 100 -> avg 200)
# Count tie at 2 each. port_scan avg ERS 200 > brute_force avg 150. port_scan wins.
TK1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
TK2='{"threat_type":"brute_force","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'
TK3='{"threat_type":"port_scan","source_ip":"10.0.0.3","first_seen":"2024-01-15T08:20:00Z","last_seen":"2024-01-15T08:25:00Z","risk_score":60,"enriched_risk_score":300.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
TK4='{"threat_type":"port_scan","source_ip":"10.0.0.4","first_seen":"2024-01-15T08:30:00Z","last_seen":"2024-01-15T08:35:00Z","risk_score":40,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n%s\n' "$TK1" "$TK2" "$TK3" "$TK4" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check "t2 dom" '"port_scan"' "$(echo "$B" | jq '.dominant_type')"
check "t2 tc" "4" "$(echo "$B" | jq '.threat_count')"

echo ""
echo "=== Test 3: Conflict - ERS Tie Falls to Alphabetical ==="
# 2 threats with equal avg ERS. brute_force ERS=200, port_scan ERS=200. Alphabetical: brute_force.
TE1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'
TE2='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":30,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n' "$TE1" "$TE2" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check "t3 dom" '"brute_force"' "$(echo "$B" | jq '.dominant_type')"

echo ""
echo "=== Test 4: Snapshot Basic ==="
S1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
S2='{"threat_type":"lateral_movement","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:30:00Z","last_seen":"2024-01-15T08:40:00Z","risk_score":80,"enriched_risk_score":300.0,"threat_actors":["APT-29"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
S3='{"threat_type":"port_scan","source_ip":"10.0.0.3","first_seen":"2024-01-15T09:00:00Z","last_seen":"2024-01-15T09:05:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["Lazarus"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n' "$S1" "$S2" "$S3" | ./secsentinel snapshot)
check "t4 total" "3" "$(echo "$RESULT" | jq '.total_threats')"
check "t4 sources" "3" "$(echo "$RESULT" | jq '.unique_sources')"
check_float "t4 mean" "200.0" "$(echo "$RESULT" | jq '.mean_enriched_risk')"
check "t4 risk_cat" '"medium"' "$(echo "$RESULT" | jq '.risk_category')"
check "t4 dom" '"lateral_movement"' "$(echo "$RESULT" | jq '.dominant_threat_type')"
check "t4 top_actor" '"APT-29"' "$(echo "$RESULT" | jq '.top_actor')"
check "t4 apt_count" "2" "$(echo "$RESULT" | jq '.actor_threat_counts["APT-29"]')"
check "t4 laz_count" "1" "$(echo "$RESULT" | jq '.actor_threat_counts["Lazarus"]')"

echo ""
echo "=== Test 5: Snapshot Campaigns ==="
# S1 and S2 share APT-29, within 60 min -> 1 campaign of size 2
# S3 has Lazarus only -> no link
check "t5 campaigns" "1" "$(echo "$RESULT" | jq '.active_campaigns')"
check "t5 max_camp" "2" "$(echo "$RESULT" | jq '.max_campaign_size')"

echo ""
echo "=== Test 6: Snapshot Peak Bucket ==="
# With 60-min bucket: S1(08:00,ERS=200) and S2(08:30,ERS=300) in bucket 08:00. avg=250.
# S3(09:00,ERS=100) in bucket 09:00. avg=100. Peak=250 at 08:00.
check_float "t6 peak_avg" "250.0" "$(echo "$RESULT" | jq '.peak_bucket_avg')"
check "t6 peak_start" '"2024-01-15T08:00:00Z"' "$(echo "$RESULT" | jq '.peak_bucket_start')"

echo ""
echo "=== Test 7: Snapshot Empty Input ==="
RESULT=$(echo "" | ./secsentinel snapshot)
check "t7 total" "0" "$(echo "$RESULT" | jq '.total_threats')"
check "t7 sources" "0" "$(echo "$RESULT" | jq '.unique_sources')"
check "t7 campaigns" "0" "$(echo "$RESULT" | jq '.active_campaigns')"
check "t7 max_camp" "0" "$(echo "$RESULT" | jq '.max_campaign_size')"
check "t7 risk_cat" '"low"' "$(echo "$RESULT" | jq '.risk_category')"
check_float "t7 mean" "0.0" "$(echo "$RESULT" | jq '.mean_enriched_risk')"
check_float "t7 peak" "0.0" "$(echo "$RESULT" | jq '.peak_bucket_avg')"
check "t7 peak_start" '""' "$(echo "$RESULT" | jq '.peak_bucket_start')"
check "t7 dom" '""' "$(echo "$RESULT" | jq '.dominant_threat_type')"
check "t7 actor" '""' "$(echo "$RESULT" | jq '.top_actor')"
check "t7 atc" '{}' "$(echo "$RESULT" | jq -c '.actor_threat_counts')"

echo ""
echo "=== Test 8: Snapshot Risk Categories ==="
# low: mean < 100
SL1='{"threat_type":"port_scan","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":10,"enriched_risk_score":50.0,"threat_actors":[],"ioc_severity":"none","max_ioc_confidence":0.0,"ioc_matches":[]}'
RESULT=$(echo "$SL1" | ./secsentinel snapshot)
check "t8 low" '"low"' "$(echo "$RESULT" | jq '.risk_category')"
# critical: mean >= 500
SC1='{"threat_type":"data_exfiltration","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:30:00Z","risk_score":100,"enriched_risk_score":600.0,"threat_actors":["X"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
RESULT=$(echo "$SC1" | ./secsentinel snapshot)
check "t8 critical" '"critical"' "$(echo "$RESULT" | jq '.risk_category')"
# high: 250 <= mean < 500
SH1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":50,"enriched_risk_score":350.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$SH1" | ./secsentinel snapshot)
check "t8 high" '"high"' "$(echo "$RESULT" | jq '.risk_category')"

echo ""
echo "=== Test 9: Snapshot Dominant Type ERS Tiebreak ==="
# Same tiebreak as updated timeline
SD1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
SD2='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":60,"enriched_risk_score":300.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n' "$SD1" "$SD2" | ./secsentinel snapshot)
check "t9 dom" '"port_scan"' "$(echo "$RESULT" | jq '.dominant_threat_type')"

echo ""
echo "=== Test 10: Snapshot Multiple Campaigns ==="
# 2 campaigns: (T1,T2) share actor A within 60min, (T3,T4) share actor B within 60min
SM1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["Alpha"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
SM2='{"threat_type":"lateral_movement","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:30:00Z","last_seen":"2024-01-15T08:35:00Z","risk_score":80,"enriched_risk_score":300.0,"threat_actors":["Alpha"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
SM3='{"threat_type":"port_scan","source_ip":"10.0.0.3","first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:05:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["Beta"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
SM4='{"threat_type":"data_exfiltration","source_ip":"10.0.0.4","first_seen":"2024-01-15T10:30:00Z","last_seen":"2024-01-15T10:40:00Z","risk_score":90,"enriched_risk_score":400.0,"threat_actors":["Beta"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
SM5='{"threat_type":"brute_force","source_ip":"10.0.0.5","first_seen":"2024-01-15T14:00:00Z","last_seen":"2024-01-15T14:05:00Z","risk_score":20,"enriched_risk_score":50.0,"threat_actors":["Gamma"],"ioc_severity":"none","max_ioc_confidence":0.0,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n%s\n%s\n' "$SM1" "$SM2" "$SM3" "$SM4" "$SM5" | ./secsentinel snapshot)
check "t10 total" "5" "$(echo "$RESULT" | jq '.total_threats')"
check "t10 campaigns" "2" "$(echo "$RESULT" | jq '.active_campaigns')"
check "t10 max_camp" "2" "$(echo "$RESULT" | jq '.max_campaign_size')"
check "t10 sources" "5" "$(echo "$RESULT" | jq '.unique_sources')"
check_float "t10 mean" "210.0" "$(echo "$RESULT" | jq '.mean_enriched_risk')" "0.1"
check "t10 risk_cat" '"medium"' "$(echo "$RESULT" | jq '.risk_category')"

echo ""
echo "=== Test 11: Snapshot Custom Window ==="
# Use short campaign window so S1 and S2 (30min apart) are NOT in same campaign
RESULT=$(printf '%s\n%s\n%s\n' "$S1" "$S2" "$S3" | ./secsentinel snapshot --campaign-window 20)
check "t11 campaigns" "0" "$(echo "$RESULT" | jq '.active_campaigns')"
check "t11 max_camp" "0" "$(echo "$RESULT" | jq '.max_campaign_size')"

echo ""
echo "=== Test 12: Snapshot Custom Bucket ==="
# Use 30-min buckets. S1 at 08:00 (bucket 08:00-08:30, avg=200), S2 at 08:30 (bucket 08:30-09:00, avg=300), S3 at 09:00 (bucket 09:00-09:30, avg=100)
RESULT=$(printf '%s\n%s\n%s\n' "$S1" "$S2" "$S3" | ./secsentinel snapshot --bucket-minutes 30)
check_float "t12 peak" "300.0" "$(echo "$RESULT" | jq '.peak_bucket_avg')"
check "t12 peak_start" '"2024-01-15T08:30:00Z"' "$(echo "$RESULT" | jq '.peak_bucket_start')"

echo ""
echo "=== Test 13: Snapshot No Actors ==="
SN1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":[],"ioc_severity":"none","max_ioc_confidence":0.0,"ioc_matches":[]}'
SN2='{"threat_type":"port_scan","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":[],"ioc_severity":"none","max_ioc_confidence":0.0,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n' "$SN1" "$SN2" | ./secsentinel snapshot)
check "t13 actor" '""' "$(echo "$RESULT" | jq '.top_actor')"
check "t13 atc" '{}' "$(echo "$RESULT" | jq -c '.actor_threat_counts')"
check "t13 campaigns" "0" "$(echo "$RESULT" | jq '.active_campaigns')"
check "t13 sources" "1" "$(echo "$RESULT" | jq '.unique_sources')"

echo ""
echo "=== Test 14: Snapshot Top Actor Tiebreak ==="
# Two actors each appearing twice. Alphabetical: Alpha < Beta
SA1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["Beta"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
SA2='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["Alpha"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
SA3='{"threat_type":"lateral_movement","source_ip":"10.0.0.3","first_seen":"2024-01-15T08:20:00Z","last_seen":"2024-01-15T08:25:00Z","risk_score":60,"enriched_risk_score":300.0,"threat_actors":["Alpha","Beta"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n' "$SA1" "$SA2" "$SA3" | ./secsentinel snapshot)
check "t14 top_actor" '"Alpha"' "$(echo "$RESULT" | jq '.top_actor')"
check "t14 alpha_count" "2" "$(echo "$RESULT" | jq '.actor_threat_counts["Alpha"]')"
check "t14 beta_count" "2" "$(echo "$RESULT" | jq '.actor_threat_counts["Beta"]')"

echo ""
echo "=== Test 15: Regression - timeline still works (with new tiebreak) ==="
# Single threat => no tiebreak needed, just verify it still works
TX1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$TX1" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check "t15 tc" "1" "$(echo "$B" | jq '.threat_count')"
check_float "t15 avg" "200.0" "$(echo "$B" | jq '.avg_risk')"
check "t15 dom" '"brute_force"' "$(echo "$B" | jq '.dominant_type')"
check_float "t15 burst" "0.0" "$(echo "$B" | jq '.burst_score')"
check_float "t15 trend" "0.0" "$(echo "$B" | jq '.risk_trend')"

echo ""
echo "=== Test 16: Regression - correlate still works ==="
RC1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RC2='{"threat_type":"lateral_movement","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:30:00Z","last_seen":"2024-01-15T08:40:00Z","risk_score":120,"enriched_risk_score":350.0,"threat_actors":["APT-29"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n' "$RC1" "$RC2" | ./secsentinel correlate --time-window 60)
check "t16 camp" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check_float "t16 risk" "550.0" "$(echo "$RESULT" | jq '.combined_risk')"

echo ""
echo "=== Test 17: Snapshot with PE Timestamp ==="
SP1='{"threat_type":"port_scan","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["APT-29"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
SP2='{"threat_type":"privilege_escalation","source_ip":"10.0.0.1","user":"admin","timestamp":"2024-01-15T08:30:00Z","risk_score":80,"enriched_risk_score":400.0,"threat_actors":["APT-29"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n' "$SP1" "$SP2" | ./secsentinel snapshot)
check "t17 total" "2" "$(echo "$RESULT" | jq '.total_threats')"
check_float "t17 mean" "250.0" "$(echo "$RESULT" | jq '.mean_enriched_risk')"
check "t17 risk_cat" '"high"' "$(echo "$RESULT" | jq '.risk_category')"
check "t17 campaigns" "1" "$(echo "$RESULT" | jq '.active_campaigns')"
check "t17 max_camp" "2" "$(echo "$RESULT" | jq '.max_campaign_size')"
check_float "t17 peak" "250.0" "$(echo "$RESULT" | jq '.peak_bucket_avg')"

echo ""
echo "=== Test 18: Snapshot Pipeline enrich | snapshot ==="
cat > /tmp/ioc_snap.json << 'IOCEOF'
[{"id":"IOC-S1","indicator":"10.0.0.50","indicator_type":"ipv4","threat_actor":"APT-29","confidence":0.90,"tags":["apt"],"severity":"critical","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24}]
IOCEOF
PE1='{"threat_type":"brute_force","source_ip":"10.0.0.50","target_users":["root"],"first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:05:00Z","risk_score":50.0,"count":6}'
PE2='{"threat_type":"brute_force","source_ip":"10.0.0.50","target_users":["admin"],"first_seen":"2024-01-15T10:30:00Z","last_seen":"2024-01-15T10:35:00Z","risk_score":40.0,"count":5}'
ENRICHED=$(printf '%s\n%s\n' "$PE1" "$PE2" | ./secsentinel enrich --ioc /tmp/ioc_snap.json --reference-time "2024-01-15T10:00:00Z")
RESULT=$(echo "$ENRICHED" | ./secsentinel snapshot)
check "t18 total" "2" "$(echo "$RESULT" | jq '.total_threats')"
check "t18 dom" '"brute_force"' "$(echo "$RESULT" | jq '.dominant_threat_type')"
check "t18 campaigns" "1" "$(echo "$RESULT" | jq '.active_campaigns')"
check "t18 actor" '"APT-29"' "$(echo "$RESULT" | jq '.top_actor')"

echo ""
echo "=== Test 19: Snapshot Campaign Detection Uses Transitive Union-Find ==="
# A-B share Alpha, B-C share Beta, A-C share nothing directly.
# Snapshot must still report one campaign of size 3 because campaign detection
# uses the same union-find semantics as correlate.
ST1='{"threat_type":"brute_force","source_ip":"10.0.1.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":20,"enriched_risk_score":100.0,"threat_actors":["Alpha"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
ST2='{"threat_type":"port_scan","source_ip":"10.0.1.2","first_seen":"2024-01-15T08:20:00Z","last_seen":"2024-01-15T08:25:00Z","risk_score":30,"enriched_risk_score":200.0,"threat_actors":["Alpha","Beta"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'
ST3='{"threat_type":"lateral_movement","source_ip":"10.0.1.3","first_seen":"2024-01-15T08:40:00Z","last_seen":"2024-01-15T08:45:00Z","risk_score":40,"enriched_risk_score":300.0,"threat_actors":["Beta"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n' "$ST1" "$ST2" "$ST3" | ./secsentinel snapshot)
check "t19 total" "3" "$(echo "$RESULT" | jq '.total_threats')"
check "t19 campaigns" "1" "$(echo "$RESULT" | jq '.active_campaigns')"
check "t19 max_camp" "3" "$(echo "$RESULT" | jq '.max_campaign_size')"
check "t19 top_actor alphabetical tie" '"Alpha"' "$(echo "$RESULT" | jq '.top_actor')"

echo ""
echo "=== Test 20: Snapshot Dominant Type Final Tie Falls Back To Alphabetical ==="
# Same count and same mean enriched_risk_score for brute_force and port_scan.
# Final tie-break must be alphabetical ascending.
SF1='{"threat_type":"brute_force","source_ip":"10.0.2.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":20,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
SF2='{"threat_type":"brute_force","source_ip":"10.0.2.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":30,"enriched_risk_score":300.0,"threat_actors":["X"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'
SF3='{"threat_type":"port_scan","source_ip":"10.0.2.3","first_seen":"2024-01-15T08:20:00Z","last_seen":"2024-01-15T08:25:00Z","risk_score":40,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
SF4='{"threat_type":"port_scan","source_ip":"10.0.2.4","first_seen":"2024-01-15T08:30:00Z","last_seen":"2024-01-15T08:35:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n%s\n' "$SF1" "$SF2" "$SF3" "$SF4" | ./secsentinel snapshot)
check "t20 dominant alphabetical fallback" '"brute_force"' "$(echo "$RESULT" | jq '.dominant_threat_type')"
check_float "t20 mean" "200.0" "$(echo "$RESULT" | jq '.mean_enriched_risk')"

echo ""
echo "=== RESULTS ==="
echo "Passed: $PASS / $TOTAL"
echo "Failed: $FAIL / $TOTAL"
mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then echo "1.0" > /logs/verifier/reward.txt; else echo "0.0" > /logs/verifier/reward.txt; fi
