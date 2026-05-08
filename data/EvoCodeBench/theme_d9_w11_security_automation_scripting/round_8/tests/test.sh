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

echo "=== Test 1: Basic Single Event at Reference Time ==="
# severity=high(3), recency=2^0=1.0, risk=200/500=0.4, conf=0.8, actor=1/3=0.333
# score = 0.30*0.75 + 0.25*1.0 + 0.25*0.4 + 0.15*0.8 + 0.05*0.333 = 0.225+0.25+0.1+0.12+0.01667 = 0.71167
P1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$P1" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check_float "t1 score" "0.71167" "$(echo "$RESULT" | jq '.priority_score')" "0.001"
check "t1 label" '"high"' "$(echo "$RESULT" | jq '.priority_label')"
check_float "t1 comp_sev" "0.75" "$(echo "$RESULT" | jq '.components.severity')" "0.001"
check_float "t1 comp_rec" "1.0" "$(echo "$RESULT" | jq '.components.recency')" "0.001"
check_float "t1 comp_risk" "0.4" "$(echo "$RESULT" | jq '.components.risk')" "0.001"
check "t1 ref_time" '"2024-01-15T08:00:00Z"' "$(echo "$RESULT" | jq '.reference_time')"

echo ""
echo "=== Test 2: Sorting Multiple Events ==="
# P2a: brute_force at ref time, high severity, risk=200, conf=0.8, 1 actor -> score ~0.7117
# P2b: port_scan 30min old, low severity, risk=100, conf=0.5, 0 actors
#   sev=0.25, rec=2^(-0.5)=0.7071, risk=0.2, conf=0.5, actor=0
#   score = 0.30*0.25 + 0.25*0.7071 + 0.25*0.2 + 0.15*0.5 + 0.05*0 = 0.075+0.17678+0.05+0.075+0 = 0.37678
P2a='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
P2b='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T07:30:00Z","last_seen":"2024-01-15T07:35:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":[],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n' "$P2a" "$P2b" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check "t2 first_ip" '"10.0.0.1"' "$(echo "$RESULT" | head -1 | jq '.source_ip')"
check "t2 second_ip" '"10.0.0.2"' "$(echo "$RESULT" | tail -1 | jq '.source_ip')"
check_float "t2 second_score" "0.37678" "$(echo "$RESULT" | tail -1 | jq '.priority_score')" "0.001"
check "t2 second_label" '"medium"' "$(echo "$RESULT" | tail -1 | jq '.priority_label')"

echo ""
echo "=== Test 3: PE Event Uses Timestamp ==="
# privilege_escalation with timestamp field, at reference time
# severity=critical(4), rec=1.0, risk=350/500=0.7, conf=0.9, actors=2 -> 2/3=0.6667
# score = 0.30*1.0 + 0.25*1.0 + 0.25*0.7 + 0.15*0.9 + 0.05*0.6667 = 0.30+0.25+0.175+0.135+0.03333 = 0.89333
P3='{"threat_type":"privilege_escalation","source_ip":"10.0.0.3","user":"admin","timestamp":"2024-01-15T09:00:00Z","first_seen":"2024-01-15T07:00:00Z","last_seen":"2024-01-15T09:00:00Z","risk_score":80,"enriched_risk_score":350.0,"threat_actors":["APT-29","Lazarus"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
RESULT=$(echo "$P3" | ./secsentinel prioritize --reference-time "2024-01-15T09:00:00Z")
check_float "t3 score" "0.89333" "$(echo "$RESULT" | jq '.priority_score')" "0.001"
check "t3 label" '"critical"' "$(echo "$RESULT" | jq '.priority_label')"
check "t3 ref" '"2024-01-15T09:00:00Z"' "$(echo "$RESULT" | jq '.reference_time')"

echo ""
echo "=== Test 4: Risk Capping at 1.0 ==="
# enriched_risk=800, risk_component = min(800/500, 1.0) = 1.0
# severity=critical(4), rec=1.0, conf=0.95, actors=4 -> min(4/3,1)=1.0
# score = 0.30*1.0 + 0.25*1.0 + 0.25*1.0 + 0.15*0.95 + 0.05*1.0 = 0.30+0.25+0.25+0.1425+0.05 = 0.9925
P4='{"threat_type":"data_exfiltration","source_ip":"10.0.0.4","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:30:00Z","risk_score":100,"enriched_risk_score":800.0,"threat_actors":["A","B","C","D"],"ioc_severity":"critical","max_ioc_confidence":0.95,"ioc_matches":[]}'
RESULT=$(echo "$P4" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check_float "t4 score" "0.9925" "$(echo "$RESULT" | jq '.priority_score')" "0.001"
check_float "t4 risk_comp" "1.0" "$(echo "$RESULT" | jq '.components.risk')" "0.001"
check_float "t4 actor_comp" "1.0" "$(echo "$RESULT" | jq '.components.actor')" "0.001"

echo ""
echo "=== Test 5: Future Event (Age Clamped to 0) ==="
# first_seen is 10min AFTER reference -> age clamped to 0, recency=1.0
# severity=medium(2), risk=150/500=0.3, conf=0.6, actors=1 -> 1/3=0.333
# score = 0.30*0.5 + 0.25*1.0 + 0.25*0.3 + 0.15*0.6 + 0.05*0.333 = 0.15+0.25+0.075+0.09+0.01667 = 0.58167
P5='{"threat_type":"lateral_movement","source_ip":"10.0.0.5","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:20:00Z","risk_score":60,"enriched_risk_score":150.0,"threat_actors":["X"],"ioc_severity":"medium","max_ioc_confidence":0.6,"ioc_matches":[]}'
RESULT=$(echo "$P5" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check_float "t5 score" "0.58167" "$(echo "$RESULT" | jq '.priority_score')" "0.001"
check_float "t5 recency" "1.0" "$(echo "$RESULT" | jq '.components.recency')" "0.001"

echo ""
echo "=== Test 6: Very Old Event ==="
# 360 minutes old (6 hours), recency = 2^(-6) = 0.015625
# severity=low(1), risk=50/500=0.1, conf=0.3, actors=0
# score = 0.30*0.25 + 0.25*0.015625 + 0.25*0.1 + 0.15*0.3 + 0.05*0 = 0.075+0.003906+0.025+0.045+0 = 0.148906
P6='{"threat_type":"port_scan","source_ip":"10.0.0.6","first_seen":"2024-01-15T02:00:00Z","last_seen":"2024-01-15T02:05:00Z","risk_score":20,"enriched_risk_score":50.0,"threat_actors":[],"ioc_severity":"low","max_ioc_confidence":0.3,"ioc_matches":[]}'
RESULT=$(echo "$P6" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check_float "t6 score" "0.14891" "$(echo "$RESULT" | jq '.priority_score')" "0.001"
check "t6 label" '"low"' "$(echo "$RESULT" | jq '.priority_label')"
check_float "t6 recency" "0.015625" "$(echo "$RESULT" | jq '.components.recency')" "0.0001"

echo ""
echo "=== Test 7: Tie-Breaking by Source IP ==="
# Two identical events with same score but different IPs -> ascending IP order
P7a='{"threat_type":"brute_force","source_ip":"10.0.0.9","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
P7b='{"threat_type":"brute_force","source_ip":"10.0.0.3","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n' "$P7a" "$P7b" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check "t7 first_ip" '"10.0.0.3"' "$(echo "$RESULT" | head -1 | jq '.source_ip')"
check "t7 second_ip" '"10.0.0.9"' "$(echo "$RESULT" | tail -1 | jq '.source_ip')"

echo ""
echo "=== Test 8: Severity None and Zero Confidence ==="
# severity=none(0), risk=30/500=0.06, conf=0.0, actors=[], age=0
# score = 0.30*0 + 0.25*1.0 + 0.25*0.06 + 0.15*0 + 0.05*0 = 0+0.25+0.015+0+0 = 0.265
P8='{"threat_type":"port_scan","source_ip":"10.0.0.7","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:02:00Z","risk_score":15,"enriched_risk_score":30.0,"threat_actors":[],"ioc_severity":"none","max_ioc_confidence":0.0,"ioc_matches":[]}'
RESULT=$(echo "$P8" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check_float "t8 score" "0.265" "$(echo "$RESULT" | jq '.priority_score')" "0.001"
check "t8 label" '"medium"' "$(echo "$RESULT" | jq '.priority_label')"
check_float "t8 sev_comp" "0.0" "$(echo "$RESULT" | jq '.components.severity')" "0.001"

echo ""
echo "=== Test 8b: Label Threshold Boundaries ==="
# score = 0.25 exactly -> medium
PB1='{"threat_type":"port_scan","source_ip":"10.0.0.21","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:01:00Z","risk_score":0,"enriched_risk_score":0.0,"threat_actors":[],"ioc_severity":"none","max_ioc_confidence":0.0,"ioc_matches":[]}'
# score = 0.50 exactly -> high
# 0.25*1.0 + 0.30*0.5 + 0.25*0.4 = 0.25 + 0.15 + 0.10 = 0.50
PB2='{"threat_type":"port_scan","source_ip":"10.0.0.22","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:01:00Z","risk_score":0,"enriched_risk_score":200.0,"threat_actors":[],"ioc_severity":"medium","max_ioc_confidence":0.0,"ioc_matches":[]}'
# score = 0.75 exactly -> critical
# 0.25*1.0 + 0.30*1.0 + 0.25*0.8 = 0.25 + 0.30 + 0.20 = 0.75
PB3='{"threat_type":"port_scan","source_ip":"10.0.0.23","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:01:00Z","risk_score":0,"enriched_risk_score":400.0,"threat_actors":[],"ioc_severity":"critical","max_ioc_confidence":0.0,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n' "$PB1" "$PB2" "$PB3" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check_float "t8b score_025" "0.25" "$(echo "$RESULT" | tail -1 | jq '.priority_score')" "0.001"
check "t8b label_025" '"medium"' "$(echo "$RESULT" | tail -1 | jq '.priority_label')"
check_float "t8b score_050" "0.50" "$(echo "$RESULT" | sed -n '2p' | jq '.priority_score')" "0.001"
check "t8b label_050" '"high"' "$(echo "$RESULT" | sed -n '2p' | jq '.priority_label')"
check_float "t8b score_075" "0.75" "$(echo "$RESULT" | head -1 | jq '.priority_score')" "0.001"
check "t8b label_075" '"critical"' "$(echo "$RESULT" | head -1 | jq '.priority_label')"

echo ""
echo "=== Test 8c: Preserve Actor Order And Raw Components ==="
PC1='{"threat_type":"lateral_movement","source_ip":"10.0.0.24","first_seen":"2024-01-15T07:30:00Z","last_seen":"2024-01-15T07:40:00Z","risk_score":70,"enriched_risk_score":250.0,"threat_actors":["Zulu","Alpha","Mike"],"ioc_severity":"high","max_ioc_confidence":0.42,"ioc_matches":[]}'
RESULT=$(echo "$PC1" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check "t8c actors_order" '["Zulu","Alpha","Mike"]' "$(echo "$RESULT" | jq -c '.threat_actors')"
check_float "t8c conf_raw" "0.42" "$(echo "$RESULT" | jq '.components.confidence')" "0.001"
check_float "t8c actor_raw" "1.0" "$(echo "$RESULT" | jq '.components.actor')" "0.001"
check "t8c event_ref" '"2024-01-15T07:30:00Z"' "$(echo "$RESULT" | jq '.reference_time')"

echo ""
echo "=== Test 9: Pipeline enrich | prioritize ==="
cat > /tmp/ioc_pri.json << 'IOCEOF'
[{"id":"IOC-P1","indicator":"10.0.0.50","indicator_type":"ipv4","threat_actor":"APT-29","confidence":0.90,"tags":["apt"],"severity":"critical","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24}]
IOCEOF
PP1='{"threat_type":"brute_force","source_ip":"10.0.0.50","target_users":["root"],"first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:05:00Z","risk_score":50.0,"count":6}'
ENRICHED=$(echo "$PP1" | ./secsentinel enrich --ioc /tmp/ioc_pri.json --reference-time "2024-01-15T10:00:00Z")
RESULT=$(echo "$ENRICHED" | ./secsentinel prioritize --reference-time "2024-01-15T10:00:00Z")
check "t9 count" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check "t9 type" '"brute_force"' "$(echo "$RESULT" | jq '.threat_type')"
check "t9 has_score" "true" "$(echo "$RESULT" | jq 'has("priority_score")')"
check "t9 has_comps" "true" "$(echo "$RESULT" | jq 'has("components")')"

echo ""
echo "=== Test 10: Error Handling ==="
echo '{}' | ./secsentinel prioritize >/dev/null 2>&1; check "t10 no_ref" "1" "$?"
echo '{}' | ./secsentinel prioritize --reference-time "bad-time" >/dev/null 2>&1; check "t10 bad_ref" "1" "$?"
echo 'not json' | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z" >/dev/null 2>&1; check "t10 bad_json" "2" "$?"

echo ""
echo "=== Test 11: Regression - aggregate still works ==="
SNAP1='{"total_threats":3,"unique_sources":3,"active_campaigns":1,"max_campaign_size":2,"risk_category":"medium","mean_enriched_risk":200.0,"peak_bucket_avg":250.0,"peak_bucket_start":"2024-01-15T08:00:00Z","dominant_threat_type":"brute_force","top_actor":"APT-29","actor_threat_counts":{"APT-29":2,"Lazarus":1}}'
RESULT=$(echo "$SNAP1" | ./secsentinel aggregate)
check "t11 snap_count" "1" "$(echo "$RESULT" | jq '.snapshot_count')"
check "t11 total" "3" "$(echo "$RESULT" | jq '.total_threats')"

echo ""
echo "=== Test 12: Regression - alert still works ==="
cat > /tmp/rules_r8.json << 'EOF'
[{"id":"R001","name":"All BF","priority":3,"conditions":{"threat_types":["brute_force"]}}]
EOF
RA1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$RA1" | ./secsentinel alert --rules /tmp/rules_r8.json)
check "t12 count" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check_float "t12 pri" "600.0" "$(echo "$RESULT" | jq '.alert_priority')"

echo ""
echo "=== RESULTS ==="
echo "Passed: $PASS / $TOTAL"
echo "Failed: $FAIL / $TOTAL"
mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then echo "1.0" > /logs/verifier/reward.txt; else echo "0.0" > /logs/verifier/reward.txt; fi
