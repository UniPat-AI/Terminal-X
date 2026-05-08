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

echo "=== Test 1: Basic Single Rule Match ==="
cat > /tmp/rules1.json << 'EOF'
[{"id":"R001","name":"High BF","priority":3,"conditions":{"threat_types":["brute_force"],"min_enriched_risk":150.0}}]
EOF
A1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$A1" | ./secsentinel alert --rules /tmp/rules1.json)
check "t1 count" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check "t1 rule_id" '"R001"' "$(echo "$RESULT" | jq '.rule_id')"
check_float "t1 priority" "600.0" "$(echo "$RESULT" | jq '.alert_priority')"
check "t1 actors" '["APT-29"]' "$(echo "$RESULT" | jq -c '.matched_actors')"

echo ""
echo "=== Test 2: No Match - Wrong Type ==="
A2='{"threat_type":"port_scan","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":30,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$A2" | ./secsentinel alert --rules /tmp/rules1.json)
check "t2 count" "0" "$(echo "$RESULT" | wc -w | tr -d ' ')"

echo ""
echo "=== Test 3: No Match - Below Threshold ==="
A3='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":20,"enriched_risk_score":100.0,"threat_actors":["APT-29"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
RESULT=$(echo "$A3" | ./secsentinel alert --rules /tmp/rules1.json)
check "t3 count" "0" "$(echo "$RESULT" | wc -w | tr -d ' ')"

echo ""
echo "=== Test 4: Actor Pattern Match ==="
cat > /tmp/rules4.json << 'EOF'
[{"id":"R004","name":"APT Alert","priority":5,"conditions":{"actor_pattern":"APT-.*"}}]
EOF
A4='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29","Lazarus","APT-41"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$A4" | ./secsentinel alert --rules /tmp/rules4.json)
check "t4 count" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check "t4 matched" '["APT-29","APT-41"]' "$(echo "$RESULT" | jq -c '.matched_actors')"
check_float "t4 priority" "1000.0" "$(echo "$RESULT" | jq '.alert_priority')"

echo ""
echo "=== Test 5: Actor Pattern No Match ==="
A5='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["Lazarus"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$A5" | ./secsentinel alert --rules /tmp/rules4.json)
check "t5 count" "0" "$(echo "$RESULT" | wc -w | tr -d ' ')"

echo ""
echo "=== Test 6: Empty Actors Fails Actor Pattern ==="
A6='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":[],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$A6" | ./secsentinel alert --rules /tmp/rules4.json)
check "t6 count" "0" "$(echo "$RESULT" | wc -w | tr -d ' ')"

echo ""
echo "=== Test 7: Multiple Rules Match Same Threat ==="
cat > /tmp/rules7.json << 'EOF'
[
  {"id":"R001","name":"Type Match","priority":2,"conditions":{"threat_types":["brute_force"]}},
  {"id":"R002","name":"Risk Match","priority":4,"conditions":{"min_enriched_risk":100.0}},
  {"id":"R003","name":"No Conditions","priority":1,"conditions":{}}
]
EOF
A7='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$A7" | ./secsentinel alert --rules /tmp/rules7.json)
check "t7 count" "3" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check "t7 r1" '"R001"' "$(echo "$RESULT" | head -1 | jq '.rule_id')"
check "t7 r2" '"R002"' "$(echo "$RESULT" | sed -n '2p' | jq '.rule_id')"
check "t7 r3" '"R003"' "$(echo "$RESULT" | tail -1 | jq '.rule_id')"
check_float "t7 p1" "400.0" "$(echo "$RESULT" | head -1 | jq '.alert_priority')"
check_float "t7 p2" "800.0" "$(echo "$RESULT" | sed -n '2p' | jq '.alert_priority')"
check_float "t7 p3" "200.0" "$(echo "$RESULT" | tail -1 | jq '.alert_priority')"

echo ""
echo "=== Test 8: Severity Rank Condition ==="
cat > /tmp/rules8.json << 'EOF'
[{"id":"R008","name":"Critical Only","priority":5,"conditions":{"min_severity_rank":4}}]
EOF
A8a='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
A8b='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":80,"enriched_risk_score":300.0,"threat_actors":["X"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n' "$A8a" "$A8b" | ./secsentinel alert --rules /tmp/rules8.json)
check "t8 count" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check "t8 type" '"port_scan"' "$(echo "$RESULT" | jq '.threat_type')"
check "t8 sev" '"critical"' "$(echo "$RESULT" | jq '.ioc_severity')"

echo ""
echo "=== Test 9: Dedup Window ==="
cat > /tmp/rules9.json << 'EOF'
[{"id":"R009","name":"All BF","priority":3,"conditions":{"threat_types":["brute_force"]}}]
EOF
D1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":30,"enriched_risk_score":100.0,"threat_actors":["X"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
D2='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":50,"enriched_risk_score":300.0,"threat_actors":["X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
D3='{"threat_type":"brute_force","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:05:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":40,"enriched_risk_score":200.0,"threat_actors":["X"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'
# With dedup window 30: D1 and D2 have same IP and same rule within 10min -> dedup. D2 wins (higher ERS).
# D3 has different IP -> separate alert.
RESULT=$(printf '%s\n%s\n%s\n' "$D1" "$D2" "$D3" | ./secsentinel alert --rules /tmp/rules9.json --dedup-window 30)
check "t9 count" "2" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check_float "t9 first_ers" "300.0" "$(echo "$RESULT" | head -1 | jq '.enriched_risk_score')"
check "t9 first_ip" '"10.0.0.1"' "$(echo "$RESULT" | head -1 | jq '.source_ip')"
check_float "t9 second_ers" "200.0" "$(echo "$RESULT" | tail -1 | jq '.enriched_risk_score')"

echo ""
echo "=== Test 10: Dedup Window 0 = No Dedup ==="
RESULT=$(printf '%s\n%s\n%s\n' "$D1" "$D2" "$D3" | ./secsentinel alert --rules /tmp/rules9.json --dedup-window 0)
check "t10 count" "3" "$(echo "$RESULT" | wc -l | tr -d ' ')"

echo ""
echo "=== Test 10b: Dedup Creates Multiple Windows For Same Rule And IP ==="
D4='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T09:00:00Z","last_seen":"2024-01-15T09:05:00Z","risk_score":45,"enriched_risk_score":250.0,"threat_actors":["X"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'
RESULT=$(printf '%s\n%s\n%s\n' "$D1" "$D2" "$D4" | ./secsentinel alert --rules /tmp/rules9.json --dedup-window 30)
check "t10b count" "2" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check_float "t10b first_ers" "300.0" "$(echo "$RESULT" | head -1 | jq '.enriched_risk_score')"
check_float "t10b second_ers" "250.0" "$(echo "$RESULT" | tail -1 | jq '.enriched_risk_score')"
check "t10b second_ref" '"2024-01-15T09:00:00Z"' "$(echo "$RESULT" | tail -1 | jq '.reference_time')"

echo ""
echo "=== Test 11: Combined Conditions ==="
cat > /tmp/rules11.json << 'EOF'
[{"id":"R011","name":"Strict","priority":5,"conditions":{"threat_types":["brute_force"],"min_enriched_risk":200.0,"min_severity_rank":3,"actor_pattern":"APT-.*"}}]
EOF
# This threat matches all conditions
C1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":250.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$C1" | ./secsentinel alert --rules /tmp/rules11.json)
check "t11 count" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check_float "t11 pri" "1250.0" "$(echo "$RESULT" | jq '.alert_priority')"
# This threat fails severity (medium=2 < 3)
C2='{"threat_type":"brute_force","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":50,"enriched_risk_score":300.0,"threat_actors":["APT-29"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'
RESULT=$(echo "$C2" | ./secsentinel alert --rules /tmp/rules11.json)
check "t11 no_sev" "0" "$(echo "$RESULT" | wc -w | tr -d ' ')"

echo ""
echo "=== Test 12: PE Timestamp ==="
cat > /tmp/rules12.json << 'EOF'
[{"id":"R012","name":"All","priority":1,"conditions":{}}]
EOF
P1='{"threat_type":"privilege_escalation","source_ip":"10.0.0.1","user":"admin","timestamp":"2024-01-15T08:45:00Z","risk_score":75,"enriched_risk_score":300.0,"threat_actors":["APT-29"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
RESULT=$(echo "$P1" | ./secsentinel alert --rules /tmp/rules12.json)
check "t12 count" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check "t12 ref" '"2024-01-15T08:45:00Z"' "$(echo "$RESULT" | jq '.reference_time')"
check "t12 type" '"privilege_escalation"' "$(echo "$RESULT" | jq '.threat_type')"

echo ""
echo "=== Test 13: Error Handling ==="
echo '{}' | ./secsentinel alert >/dev/null 2>&1; check "t13 no_rules" "1" "$?"
echo '{}' | ./secsentinel alert --rules /tmp/nonexistent.json >/dev/null 2>&1; check "t13 bad_file" "1" "$?"
printf '%s\n' 'not json' > /tmp/rules13_bad.json
echo '{}' | ./secsentinel alert --rules /tmp/rules13_bad.json >/dev/null 2>&1; check "t13 bad_rules_json" "1" "$?"
echo 'not json' | ./secsentinel alert --rules /tmp/rules1.json >/dev/null 2>&1; check "t13 bad_input" "2" "$?"

echo ""
echo "=== Test 14: No Actor Pattern = Full Actors ==="
cat > /tmp/rules14.json << 'EOF'
[{"id":"R014","name":"All Types","priority":2,"conditions":{"threat_types":["brute_force"]}}]
EOF
N1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["Zeta","Alpha"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$N1" | ./secsentinel alert --rules /tmp/rules14.json)
check "t14 actors" '["Alpha","Zeta"]' "$(echo "$RESULT" | jq -c '.matched_actors')"

echo ""
echo "=== Test 15: Empty Conditions = Match All ==="
cat > /tmp/rules15.json << 'EOF'
[{"id":"R015","name":"Catch All","priority":1,"conditions":{}}]
EOF
E1='{"threat_type":"data_exfiltration","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:30:00Z","risk_score":100,"enriched_risk_score":500.0,"threat_actors":[],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
RESULT=$(echo "$E1" | ./secsentinel alert --rules /tmp/rules15.json)
check "t15 count" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check "t15 actors" '[]' "$(echo "$RESULT" | jq -c '.matched_actors')"
check_float "t15 pri" "500.0" "$(echo "$RESULT" | jq '.alert_priority')"

echo ""
echo "=== Test 15b: Missing Conditions = Match All ==="
cat > /tmp/rules15b.json << 'EOF'
[{"id":"R015B","name":"Catch All Missing","priority":2}]
EOF
RESULT=$(echo "$E1" | ./secsentinel alert --rules /tmp/rules15b.json)
check "t15b count" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check "t15b rule" '"R015B"' "$(echo "$RESULT" | jq '.rule_id')"
check_float "t15b pri" "1000.0" "$(echo "$RESULT" | jq '.alert_priority')"

echo ""
echo "=== Test 16: Regression - snapshot still works ==="
RS1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$RS1" | ./secsentinel snapshot)
check "t16 total" "1" "$(echo "$RESULT" | jq '.total_threats')"
check_float "t16 mean" "200.0" "$(echo "$RESULT" | jq '.mean_enriched_risk')"

echo ""
echo "=== Test 17: Regression - timeline still works ==="
RT1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$RT1" | ./secsentinel timeline --bucket-minutes 60)
B=$(echo "$RESULT" | head -1)
check "t17 tc" "1" "$(echo "$B" | jq '.threat_count')"
check_float "t17 avg" "200.0" "$(echo "$B" | jq '.avg_risk')"

echo ""
echo "=== Test 18: Pipeline enrich | alert ==="
cat > /tmp/ioc_alert.json << 'IOCEOF'
[{"id":"IOC-A1","indicator":"10.0.0.50","indicator_type":"ipv4","threat_actor":"APT-29","confidence":0.90,"tags":["apt"],"severity":"critical","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24}]
IOCEOF
cat > /tmp/rules18.json << 'EOF'
[{"id":"R018","name":"APT Enriched","priority":4,"conditions":{"actor_pattern":"APT-.*","min_enriched_risk":100.0}}]
EOF
PA1='{"threat_type":"brute_force","source_ip":"10.0.0.50","target_users":["root"],"first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:05:00Z","risk_score":50.0,"count":6}'
ENRICHED=$(echo "$PA1" | ./secsentinel enrich --ioc /tmp/ioc_alert.json --reference-time "2024-01-15T10:00:00Z")
RESULT=$(echo "$ENRICHED" | ./secsentinel alert --rules /tmp/rules18.json)
check "t18 count" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check "t18 rule" '"R018"' "$(echo "$RESULT" | jq '.rule_id')"
check "t18 actors" '["APT-29"]' "$(echo "$RESULT" | jq -c '.matched_actors')"

echo ""
echo "=== RESULTS ==="
echo "Passed: $PASS / $TOTAL"
echo "Failed: $FAIL / $TOTAL"
mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then echo "1.0" > /logs/verifier/reward.txt; else echo "0.0" > /logs/verifier/reward.txt; fi
