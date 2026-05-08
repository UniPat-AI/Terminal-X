#!/bin/bash

PASS=0
FAIL=0
TOTAL=0

check() {
    local desc="$1"
    local expected="$2"
    local actual="$3"
    TOTAL=$((TOTAL + 1))
    if [ "$expected" = "$actual" ]; then
        echo "PASS: $desc"
        PASS=$((PASS + 1))
    else
        echo "FAIL: $desc"
        echo "  Expected: $expected"
        echo "  Actual:   $actual"
        FAIL=$((FAIL + 1))
    fi
}

check_float() {
    local desc="$1"
    local expected="$2"
    local actual="$3"
    local tolerance="${4:-0.01}"
    TOTAL=$((TOTAL + 1))
    local diff=$(echo "$expected $actual" | awk '{d=$1-$2; if(d<0)d=-d; print d}')
    local ok=$(echo "$diff $tolerance" | awk '{print ($1 <= $2) ? "yes" : "no"}')
    if [ "$ok" = "yes" ]; then
        echo "PASS: $desc"
        PASS=$((PASS + 1))
    else
        echo "FAIL: $desc"
        echo "  Expected: $expected (tolerance: $tolerance)"
        echo "  Actual:   $actual (diff: $diff)"
        FAIL=$((FAIL + 1))
    fi
}

check_contains() {
    local desc="$1" needle="$2" haystack="$3"
    TOTAL=$((TOTAL+1))
    if echo "$haystack" | grep -qF "$needle"; then
        echo "PASS: $desc"
        PASS=$((PASS+1))
    else
        echo "FAIL: $desc"
        echo "  expected to contain: $needle"
        echo "  actual: $haystack"
        FAIL=$((FAIL+1))
    fi
}

cd /app

if [ ! -f secsentinel ]; then
    echo "Binary not found, attempting build..."
    go build -o secsentinel . 2>/dev/null
fi

echo "=== Test 1: Enrich IPv4 Shadow - Full Elimination ==="
# IOC-EXACT (ipv4 10.0.0.50) shadows IOC-CIDR (10.0.0.0/24) on source_ip
# IOC-CIDR has no other matching fields -> completely eliminated
cat > /tmp/ioc_shadow1.json << 'IOCEOF'
[
  {"id":"IOC-EXACT","indicator":"10.0.0.50","indicator_type":"ipv4","threat_actor":"AlphaGroup","confidence":0.90,"tags":["apt"],"severity":"critical","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24},
  {"id":"IOC-CIDR","indicator":"10.0.0.0/24","indicator_type":"ipv4_cidr","threat_actor":"BetaGroup","confidence":0.80,"tags":["ransomware"],"severity":"high","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24}
]
IOCEOF

E_SHADOW1='{"threat_type":"brute_force","source_ip":"10.0.0.50","target_users":["root"],"first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:05:00Z","risk_score":50.0,"count":6}'

RESULT=$(echo "$E_SHADOW1" | ./secsentinel enrich --ioc /tmp/ioc_shadow1.json --reference-time "2024-01-15T10:00:00Z")
# With shadow: only IOC-EXACT matches source_ip
# IOC-EXACT: adj_conf = 0.90 * 1.0(ff) * 1.0(source_ip mult) = 0.90
# No IOC-CIDR match -> 1 actor, 1 type
# tag_bonus = apt*1.0 = 100
# enriched = 50*(1+0.90) + 100 + 0 + 40 + 0 = 95 + 100 + 40 = 235
# Without shadow: IOC-CIDR also matches -> 2 actors, 2 types
# enriched = 50*(1+0.90) + 175 + 25 + 60 + 15 = 370

check_float "shadow1 enriched score" "235.0" "$(echo "$RESULT" | jq '.enriched_risk_score')"
check "shadow1 ioc_matches count" "1" "$(echo "$RESULT" | jq '.ioc_matches | length')"
check "shadow1 only IOC-EXACT" '"IOC-EXACT"' "$(echo "$RESULT" | jq '.ioc_matches[0].ioc_id')"
check "shadow1 threat_actors" '["AlphaGroup"]' "$(echo "$RESULT" | jq -c '.threat_actors')"
check "shadow1 ioc_severity" '"critical"' "$(echo "$RESULT" | jq '.ioc_severity')"

echo ""
echo "=== Test 2: Enrich IPv4 Shadow - Partial (CIDR keeps other field) ==="
# IOC-LOW (ipv4 10.0.0.50) shadows source_ip for IOC-HIGH (10.0.0.0/24)
# But IOC-HIGH still matches dest_ips=[10.0.0.100] (unshadowed)
# Key: IOC-HIGH adj_conf changes from 0.95 (source_ip mult=1.0) to 0.76 (dest_ips mult=0.8)
cat > /tmp/ioc_shadow2.json << 'IOCEOF'
[
  {"id":"IOC-LOW","indicator":"10.0.0.50","indicator_type":"ipv4","threat_actor":"LowGroup","confidence":0.50,"tags":["scanner"],"severity":"low","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24},
  {"id":"IOC-HIGH","indicator":"10.0.0.0/24","indicator_type":"ipv4_cidr","threat_actor":"HighGroup","confidence":0.95,"tags":["apt"],"severity":"critical","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24}
]
IOCEOF

E_SHADOW2='{"threat_type":"data_exfiltration","source_ip":"10.0.0.50","dest_ips":["10.0.0.100"],"first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T11:00:00Z","risk_score":80.0,"total_bytes":200000000}'

RESULT=$(echo "$E_SHADOW2" | ./secsentinel enrich --ioc /tmp/ioc_shadow2.json --reference-time "2024-01-15T10:00:00Z")
# IOC-LOW: matches source_ip -> shadow (source_ip, 10.0.0.50)
# IOC-HIGH: source_ip shadowed; dest_ips=10.0.0.100 NOT shadowed -> matches dest_ips
# IOC-LOW: matched_fields=["source_ip"], adj=0.50*1.0=0.50
# IOC-HIGH: matched_fields=["dest_ips"], adj=0.95*0.8=0.76
# max_adj = 0.76
# tag_bonus = scanner*1.0=25 + apt*1.0=100 = 125
# multi_vec = 25 (2 types: ipv4, ipv4_cidr)
# severity = 5+40 = 45
# actors = 2 -> 15
# enriched = 80*(1+0.76) + 125 + 25 + 45 + 15 = 140.8 + 125 + 25 + 45 + 15 = 350.8
# WITHOUT shadow: IOC-HIGH gets source_ip+dest_ips, adj=0.95*max(1.0,0.8)=0.95
# enriched = 80*(1+0.95)+125+25+45+15 = 156+125+25+45+15 = 366

check_float "shadow2 enriched score" "350.8" "$(echo "$RESULT" | jq '.enriched_risk_score')"
check_float "shadow2 max_ioc_confidence" "0.76" "$(echo "$RESULT" | jq '.max_ioc_confidence')"
check "shadow2 IOC-HIGH matched_fields" '["dest_ips"]' "$(echo "$RESULT" | jq -c '[.ioc_matches[] | select(.ioc_id=="IOC-HIGH")] | .[0].matched_fields')"
check "shadow2 IOC-LOW matched_fields" '["source_ip"]' "$(echo "$RESULT" | jq -c '[.ioc_matches[] | select(.ioc_id=="IOC-LOW")] | .[0].matched_fields')"
check "shadow2 ioc_matches count" "2" "$(echo "$RESULT" | jq '.ioc_matches | length')"

echo ""
echo "=== Test 3: Enrich IPv4 Shadow - Array Element Granularity ==="
# IOC-EXACT (ipv4 10.0.0.50) matches through compromised_hosts
# IOC-CIDR (10.0.0.0/24) covers both 10.0.0.50 and 10.0.0.75
# Shadow only (compromised_hosts, 10.0.0.50), NOT (compromised_hosts, 10.0.0.75)
# IOC-CIDR still gets compromised_hosts through 10.0.0.75
cat > /tmp/ioc_shadow3.json << 'IOCEOF'
[
  {"id":"IOC-EX3","indicator":"10.0.0.50","indicator_type":"ipv4","threat_actor":"Actor-A","confidence":0.85,"tags":["apt"],"severity":"high","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24},
  {"id":"IOC-CD3","indicator":"10.0.0.0/24","indicator_type":"ipv4_cidr","threat_actor":"Actor-B","confidence":0.75,"tags":["botnet"],"severity":"medium","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24}
]
IOCEOF

E_SHADOW3='{"threat_type":"lateral_movement","source_ip":"192.168.1.1","compromised_hosts":["10.0.0.50","10.0.0.75"],"first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:30:00Z","risk_score":120.0}'

RESULT=$(echo "$E_SHADOW3" | ./secsentinel enrich --ioc /tmp/ioc_shadow3.json --reference-time "2024-01-15T10:00:00Z")
# IOC-EX3 matches compromised_hosts (10.0.0.50) -> shadow (compromised_hosts, 10.0.0.50)
# IOC-CD3: (compromised_hosts, 10.0.0.50) shadowed; (compromised_hosts, 10.0.0.75) NOT shadowed -> matches
# Both IOCs match compromised_hosts
# IOC-EX3: adj = 0.85*1.0 = 0.85; IOC-CD3: adj = 0.75*1.0 = 0.75
# max_adj = 0.85
# tags: apt=1.0->100, botnet=1.0->50 = 150
# multi_vec=25 (ipv4, ipv4_cidr); severity=20+10=30; actors=2->15
# enriched = 120*(1+0.85)+150+25+30+15 = 222+150+25+30+15 = 442

check_float "shadow3 enriched score" "442.0" "$(echo "$RESULT" | jq '.enriched_risk_score')"
check "shadow3 IOC-CD3 matched_fields" '["compromised_hosts"]' "$(echo "$RESULT" | jq -c '[.ioc_matches[] | select(.ioc_id=="IOC-CD3")] | .[0].matched_fields')"
check "shadow3 IOC-EX3 matched_fields" '["compromised_hosts"]' "$(echo "$RESULT" | jq -c '[.ioc_matches[] | select(.ioc_id=="IOC-EX3")] | .[0].matched_fields')"
check "shadow3 ioc_matches count" "2" "$(echo "$RESULT" | jq '.ioc_matches | length')"

echo ""
echo "=== Test 4: Correlate - Basic Campaign Formation ==="
# Two threats share actor APT-29 and are within 60 min -> one campaign
# Third threat has different actor -> singleton (excluded)

T1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50.0,"enriched_risk_score":200.0,"threat_actors":["APT-29","DarkSide"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
T2='{"threat_type":"lateral_movement","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:30:00Z","last_seen":"2024-01-15T08:40:00Z","risk_score":120.0,"enriched_risk_score":350.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
T3='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T09:00:00Z","last_seen":"2024-01-15T09:05:00Z","risk_score":30.0,"enriched_risk_score":100.0,"threat_actors":["Lazarus"],"ioc_severity":"medium","max_ioc_confidence":0.5,"ioc_matches":[]}'

RESULT=$(printf '%s\n%s\n%s\n' "$T1" "$T2" "$T3" | ./secsentinel correlate --time-window 60)
CAMP=$(echo "$RESULT" | head -1)

check "corr basic campaign_id" '"CAMP-001"' "$(echo "$CAMP" | jq '.campaign_id')"
check "corr basic threat_count" "2" "$(echo "$CAMP" | jq '.threat_count')"
check "corr basic threat_types" '["brute_force","lateral_movement"]' "$(echo "$CAMP" | jq -c '.threat_types')"
check "corr basic shared_actors" '["APT-29"]' "$(echo "$CAMP" | jq -c '.shared_actors')"
check "corr basic all_actors" '["APT-29","DarkSide"]' "$(echo "$CAMP" | jq -c '.all_actors')"
check_float "corr basic combined_risk" "550.0" "$(echo "$CAMP" | jq '.combined_risk')"
check "corr basic max_severity" '"critical"' "$(echo "$CAMP" | jq '.max_severity')"
check_float "corr basic time_span" "30.0" "$(echo "$CAMP" | jq '.time_span_minutes')"
check "corr basic earliest" '"2024-01-15T08:00:00Z"' "$(echo "$CAMP" | jq '.earliest')"
check "corr basic latest" '"2024-01-15T08:30:00Z"' "$(echo "$CAMP" | jq '.latest')"
check "corr basic direct_link_count" "1" "$(echo "$CAMP" | jq '.direct_link_count')"
check_float "corr basic cohesion" "1.0" "$(echo "$CAMP" | jq '.cohesion')"
check_float "corr basic propagation_score" "27.5" "$(echo "$CAMP" | jq '.propagation_score')"
check "corr basic output count" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"
# threats array sorted by enriched desc -> T2(350) then T1(200)
check "corr basic threats[0] type" '"lateral_movement"' "$(echo "$CAMP" | jq '.threats[0].threat_type')"
check "corr basic threats[1] type" '"brute_force"' "$(echo "$CAMP" | jq '.threats[1].threat_type')"

echo ""
echo "=== Test 5: Correlate - Transitive Linking ==="
# A-B share actor X, B-C share actor Y, A-C share nothing directly
# All three in one campaign. shared_actors = intersection = [] (empty!)

TA='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50.0,"enriched_risk_score":150.0,"threat_actors":["Alpha","Bravo"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
TB='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:20:00Z","last_seen":"2024-01-15T08:25:00Z","risk_score":40.0,"enriched_risk_score":120.0,"threat_actors":["Bravo","Charlie"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'
TC='{"threat_type":"data_exfiltration","source_ip":"10.0.0.3","first_seen":"2024-01-15T08:40:00Z","last_seen":"2024-01-15T09:00:00Z","risk_score":80.0,"enriched_risk_score":250.0,"threat_actors":["Charlie","Delta"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'

RESULT=$(printf '%s\n%s\n%s\n' "$TA" "$TB" "$TC" | ./secsentinel correlate --time-window 60)
CAMP=$(echo "$RESULT" | head -1)

check "corr transitive threat_count" "3" "$(echo "$CAMP" | jq '.threat_count')"
# shared_actors = intersection of {Alpha,Bravo} ∩ {Bravo,Charlie} ∩ {Charlie,Delta} = {} (empty!)
check "corr transitive shared_actors" '[]' "$(echo "$CAMP" | jq -c '.shared_actors')"
check "corr transitive all_actors" '["Alpha","Bravo","Charlie","Delta"]' "$(echo "$CAMP" | jq -c '.all_actors')"
check_float "corr transitive combined_risk" "520.0" "$(echo "$CAMP" | jq '.combined_risk')"
check "corr transitive max_severity" '"critical"' "$(echo "$CAMP" | jq '.max_severity')"
check_float "corr transitive time_span" "40.0" "$(echo "$CAMP" | jq '.time_span_minutes')"
check "corr transitive direct_link_count" "2" "$(echo "$CAMP" | jq '.direct_link_count')"
check_float "corr transitive cohesion" "0.6667" "$(echo "$CAMP" | jq '.cohesion')" "0.001"
check_float "corr transitive propagation" "32.0" "$(echo "$CAMP" | jq '.propagation_score')"
check "corr transitive output count" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"

echo ""
echo "=== Test 6: Correlate - Time Window Exclusion ==="
# Two threats share actor but are >60 min apart -> no campaign

TW1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50.0,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
TW2='{"threat_type":"lateral_movement","source_ip":"10.0.0.1","first_seen":"2024-01-15T10:01:00Z","last_seen":"2024-01-15T10:10:00Z","risk_score":120.0,"enriched_risk_score":350.0,"threat_actors":["APT-29"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'

RESULT=$(printf '%s\n%s\n' "$TW1" "$TW2" | ./secsentinel correlate --time-window 120)
# |10:01 - 08:00| = 121 min > 120 -> not linked
check "corr time exclusion" "0" "$(echo "$RESULT" | grep -c 'campaign_id' || true)"

echo ""
echo "=== Test 7: Correlate - Time Window Boundary (exactly equal) ==="
# Two threats exactly 60 min apart -> linked (<=)

TBD1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50.0,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
TBD2='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T09:00:00Z","last_seen":"2024-01-15T09:05:00Z","risk_score":30.0,"enriched_risk_score":100.0,"threat_actors":["APT-29"],"ioc_severity":"medium","max_ioc_confidence":0.5,"ioc_matches":[]}'

RESULT=$(printf '%s\n%s\n' "$TBD1" "$TBD2" | ./secsentinel correlate --time-window 60)
check "corr boundary linked" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check "corr boundary threat_count" "2" "$(echo "$RESULT" | jq '.threat_count')"

echo ""
echo "=== Test 8: Correlate - Empty Actors Not Linkable ==="

TE1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50.0,"enriched_risk_score":200.0,"threat_actors":[],"ioc_severity":"none","max_ioc_confidence":0.0,"ioc_matches":[]}'
TE2='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:05:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":30.0,"enriched_risk_score":100.0,"threat_actors":[],"ioc_severity":"none","max_ioc_confidence":0.0,"ioc_matches":[]}'

RESULT=$(printf '%s\n%s\n' "$TE1" "$TE2" | ./secsentinel correlate --time-window 60)
check "corr empty actors" "0" "$(echo "$RESULT" | grep -c 'campaign_id' || true)"

echo ""
echo "=== Test 9: Correlate - Min Campaign Size Filter ==="

TM1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50.0,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
TM2='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":30.0,"enriched_risk_score":100.0,"threat_actors":["APT-29"],"ioc_severity":"medium","max_ioc_confidence":0.5,"ioc_matches":[]}'
TM3='{"threat_type":"lateral_movement","source_ip":"10.0.0.3","first_seen":"2024-01-15T08:20:00Z","last_seen":"2024-01-15T08:25:00Z","risk_score":120.0,"enriched_risk_score":350.0,"threat_actors":["APT-29"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'

# With min-campaign-size 3: all three linked -> one campaign of size 3 -> output
RESULT=$(printf '%s\n%s\n%s\n' "$TM1" "$TM2" "$TM3" | ./secsentinel correlate --time-window 60 --min-campaign-size 3)
check "corr min-size 3 output" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"

# With min-campaign-size 4: campaign size=3 < 4 -> excluded
RESULT=$(printf '%s\n%s\n%s\n' "$TM1" "$TM2" "$TM3" | ./secsentinel correlate --time-window 60 --min-campaign-size 4)
check "corr min-size 4 no output" "0" "$(echo "$RESULT" | grep -c 'campaign_id' || true)"

echo ""
echo "=== Test 10: Correlate - Multiple Campaigns Sorted by Risk ==="

TC1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50.0,"enriched_risk_score":100.0,"threat_actors":["APT-29"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
TC2='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":30.0,"enriched_risk_score":80.0,"threat_actors":["APT-29"],"ioc_severity":"medium","max_ioc_confidence":0.6,"ioc_matches":[]}'
TC3='{"threat_type":"lateral_movement","source_ip":"10.0.0.3","first_seen":"2024-01-15T09:00:00Z","last_seen":"2024-01-15T09:10:00Z","risk_score":120.0,"enriched_risk_score":500.0,"threat_actors":["Lazarus"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
TC4='{"threat_type":"data_exfiltration","source_ip":"10.0.0.4","first_seen":"2024-01-15T09:05:00Z","last_seen":"2024-01-15T09:30:00Z","risk_score":80.0,"enriched_risk_score":400.0,"threat_actors":["Lazarus"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'

RESULT=$(printf '%s\n%s\n%s\n%s\n' "$TC1" "$TC2" "$TC3" "$TC4" | ./secsentinel correlate --time-window 60)
# Campaign A: TC1+TC2 (APT-29), combined=180, earliest=08:00
# Campaign B: TC3+TC4 (Lazarus), combined=900, earliest=09:00
# Sorted by combined_risk desc -> B first, A second
# But campaign IDs assigned by earliest: A=CAMP-001 (08:00), B=CAMP-002 (09:00)
# Output order: B (900, CAMP-002) then A (180, CAMP-001)

check "corr multi output count" "2" "$(echo "$RESULT" | wc -l | tr -d ' ')"
FIRST=$(echo "$RESULT" | head -1)
SECOND=$(echo "$RESULT" | tail -1)
check "corr multi first id" '"CAMP-002"' "$(echo "$FIRST" | jq '.campaign_id')"
check_float "corr multi first risk" "900.0" "$(echo "$FIRST" | jq '.combined_risk')"
check "corr multi second id" '"CAMP-001"' "$(echo "$SECOND" | jq '.campaign_id')"
check_float "corr multi second risk" "180.0" "$(echo "$SECOND" | jq '.combined_risk')"

echo ""
echo "=== Test 11: Correlate - Privilege Escalation Timestamp ==="
# PE threat uses 'timestamp' not 'first_seen' for time calculations

TPE1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50.0,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
TPE2='{"threat_type":"privilege_escalation","source_ip":"10.0.0.1","user":"admin","timestamp":"2024-01-15T08:45:00Z","risk_score":75.0,"enriched_risk_score":300.0,"threat_actors":["APT-29"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'

RESULT=$(printf '%s\n%s\n' "$TPE1" "$TPE2" | ./secsentinel correlate --time-window 60)
CAMP=$(echo "$RESULT" | head -1)
# |08:45 - 08:00| = 45 min <= 60 -> linked
check "corr PE linked" "2" "$(echo "$CAMP" | jq '.threat_count')"
check_float "corr PE time_span" "45.0" "$(echo "$CAMP" | jq '.time_span_minutes')"
check "corr PE earliest" '"2024-01-15T08:00:00Z"' "$(echo "$CAMP" | jq '.earliest')"
check "corr PE latest" '"2024-01-15T08:45:00Z"' "$(echo "$CAMP" | jq '.latest')"

echo ""
echo "=== Test 12: Correlate - Error Handling ==="

# Missing --time-window -> exit 1
echo '{}' | ./secsentinel correlate >/dev/null 2>&1
EXIT_CODE=$?
check "corr err no time-window exit" "1" "$EXIT_CODE"

# Malformed JSON -> exit 2
echo 'not json' | ./secsentinel correlate --time-window 60 >/dev/null 2>&1
EXIT_CODE=$?
check "corr err malformed json exit" "2" "$EXIT_CODE"

echo ""
echo "=== Test 13: Correlate - Campaign ID Tie-Breaking ==="
# Two campaigns with same earliest timestamp
# Tie-break by smallest threat_type in campaign

TT1='{"threat_type":"data_exfiltration","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":80.0,"enriched_risk_score":300.0,"threat_actors":["Actor-X"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
TT2='{"threat_type":"lateral_movement","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:05:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":120.0,"enriched_risk_score":400.0,"threat_actors":["Actor-X"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
TT3='{"threat_type":"brute_force","source_ip":"10.0.0.3","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50.0,"enriched_risk_score":150.0,"threat_actors":["Actor-Y"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'
TT4='{"threat_type":"port_scan","source_ip":"10.0.0.4","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":30.0,"enriched_risk_score":100.0,"threat_actors":["Actor-Y"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'

RESULT=$(printf '%s\n%s\n%s\n%s\n' "$TT1" "$TT2" "$TT3" "$TT4" | ./secsentinel correlate --time-window 60)
# Campaign A: TT1+TT2 (Actor-X), earliest=08:00, min_threat_type="data_exfiltration", combined=700
# Campaign B: TT3+TT4 (Actor-Y), earliest=08:00, min_threat_type="brute_force", combined=250
# Same earliest -> tie-break by min threat_type: "brute_force" < "data_exfiltration"
# So B=CAMP-001, A=CAMP-002
# Output sorted by combined_risk desc: A(700)=CAMP-002 first, B(250)=CAMP-001 second

FIRST=$(echo "$RESULT" | head -1)
SECOND=$(echo "$RESULT" | tail -1)
check "corr tiebreak first id" '"CAMP-002"' "$(echo "$FIRST" | jq '.campaign_id')"
check_float "corr tiebreak first risk" "700.0" "$(echo "$FIRST" | jq '.combined_risk')"
check "corr tiebreak second id" '"CAMP-001"' "$(echo "$SECOND" | jq '.campaign_id')"
check_float "corr tiebreak second risk" "250.0" "$(echo "$SECOND" | jq '.combined_risk')"

echo ""
echo "=== Test 14: Enrich Shadow - No Shadow When No Exact Match ==="
# Only CIDR IOCs, no exact ipv4 -> shadow set is empty -> CIDR matching proceeds normally

cat > /tmp/ioc_noshadow.json << 'IOCEOF'
[
  {"id":"IOC-CIDR1","indicator":"10.0.0.0/24","indicator_type":"ipv4_cidr","threat_actor":"GroupA","confidence":0.90,"tags":["apt"],"severity":"critical","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24},
  {"id":"IOC-CIDR2","indicator":"10.0.0.0/16","indicator_type":"ipv4_cidr","threat_actor":"GroupB","confidence":0.80,"tags":["ransomware"],"severity":"high","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24}
]
IOCEOF

E_NOSHADOW='{"threat_type":"brute_force","source_ip":"10.0.0.50","target_users":["root"],"first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:05:00Z","risk_score":50.0,"count":6}'

RESULT=$(echo "$E_NOSHADOW" | ./secsentinel enrich --ioc /tmp/ioc_noshadow.json --reference-time "2024-01-15T10:00:00Z")
# CIDR specificity: /24 wins over /16 for source_ip -> only IOC-CIDR1 matches
# IOC-CIDR1: matched_fields=["source_ip"], adj=0.90*1.0=0.90
# tag_bonus = apt*1.0=100; severity=40; 1 actor->0; 1 type->0
# enriched = 50*(1+0.90)+100+0+40+0 = 95+100+40 = 235

check_float "noshadow enriched" "235.0" "$(echo "$RESULT" | jq '.enriched_risk_score')"
check "noshadow ioc count" "1" "$(echo "$RESULT" | jq '.ioc_matches | length')"
check "noshadow winner" '"IOC-CIDR1"' "$(echo "$RESULT" | jq '.ioc_matches[0].ioc_id')"

echo ""
echo "=== Test 15: Correlate - Severity Ordering with none ==="

TN1='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50.0,"enriched_risk_score":50.0,"threat_actors":["APT-29"],"ioc_severity":"none","max_ioc_confidence":0.0,"ioc_matches":[]}'
TN2='{"threat_type":"port_scan","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":30.0,"enriched_risk_score":30.0,"threat_actors":["APT-29"],"ioc_severity":"low","max_ioc_confidence":0.3,"ioc_matches":[]}'

RESULT=$(printf '%s\n%s\n' "$TN1" "$TN2" | ./secsentinel correlate --time-window 60)
CAMP=$(echo "$RESULT" | head -1)
# max_severity: max(none, low) = low
check "corr sev none vs low" '"low"' "$(echo "$CAMP" | jq '.max_severity')"

echo ""
echo "=== Test 16: End-to-End Pipeline (enrich | correlate) ==="
# Pipe threats through enrich then correlate to test full pipeline

cat > /tmp/ioc_pipeline.json << 'IOCEOF'
[
  {"id":"IOC-P1","indicator":"10.0.0.50","indicator_type":"ipv4","threat_actor":"APT-29","confidence":0.90,"tags":["apt"],"severity":"critical","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24},
  {"id":"IOC-P2","indicator":"admin","indicator_type":"user","threat_actor":"APT-29","confidence":0.70,"tags":["phishing"],"severity":"medium","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24}
]
IOCEOF

PIPE_T1='{"threat_type":"brute_force","source_ip":"10.0.0.50","target_users":["admin","root"],"first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:05:00Z","risk_score":50.0,"count":6}'
PIPE_T2='{"threat_type":"brute_force","source_ip":"10.0.0.50","target_users":["user1"],"first_seen":"2024-01-15T10:30:00Z","last_seen":"2024-01-15T10:35:00Z","risk_score":40.0,"count":5}'

ENRICHED=$(printf '%s\n%s\n' "$PIPE_T1" "$PIPE_T2" | ./secsentinel enrich --ioc /tmp/ioc_pipeline.json --reference-time "2024-01-15T10:00:00Z")
RESULT=$(echo "$ENRICHED" | ./secsentinel correlate --time-window 60)

# Both enriched threats should have APT-29 as actor -> linked within 30 min
check "pipeline campaign count" "1" "$(echo "$RESULT" | wc -l | tr -d ' ')"
check "pipeline threat_count" "2" "$(echo "$RESULT" | jq '.threat_count')"
check "pipeline shared_actors" '["APT-29"]' "$(echo "$RESULT" | jq -c '.shared_actors')"

echo ""
echo "=== Test 17: Enrich Shadow - Expired Exact IPv4 No Shadow ==="
# Exact IPv4 IOC has ttl_hours=1, last_updated=08:00, reference=10:00 -> age=2h, ttl=1h -> frac=2.0>=1 -> ff=0 -> filtered
# CIDR IOC is still fresh -> matches source_ip without shadow
cat > /tmp/ioc_expired_shadow.json << 'IOCEOF'
[
  {"id":"IOC-EXPIRED","indicator":"10.0.0.50","indicator_type":"ipv4","threat_actor":"OldGroup","confidence":0.95,"tags":["apt"],"severity":"critical","last_updated":"2024-01-15T08:00:00Z","ttl_hours":1},
  {"id":"IOC-FRESH-CIDR","indicator":"10.0.0.0/24","indicator_type":"ipv4_cidr","threat_actor":"FreshGroup","confidence":0.85,"tags":["ransomware"],"severity":"high","last_updated":"2024-01-15T09:30:00Z","ttl_hours":24}
]
IOCEOF

E_EXPIRED='{"threat_type":"brute_force","source_ip":"10.0.0.50","target_users":["root"],"first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:05:00Z","risk_score":50.0,"count":6}'

RESULT=$(echo "$E_EXPIRED" | ./secsentinel enrich --ioc /tmp/ioc_expired_shadow.json --reference-time "2024-01-15T10:00:00Z")
# IOC-EXPIRED: age=2h, ttl=1h, frac=2.0 -> ff=0 -> FILTERED (no shadow created)
# IOC-FRESH-CIDR: age=0.5h, ttl=24h, frac=0.021 -> ff=1.0, bec=0.85 -> passes
# No shadow -> CIDR matches source_ip normally
# adj = 0.85*1.0(source_ip)=0.85
# tag_bonus = ransomware*1.0=75
# severity=20; 1 actor=0; 1 type=0
# enriched = 50*(1+0.85)+75+0+20+0 = 92.5+75+20 = 187.5

check_float "expired shadow enriched" "187.5" "$(echo "$RESULT" | jq '.enriched_risk_score')"
check "expired shadow ioc count" "1" "$(echo "$RESULT" | jq '.ioc_matches | length')"
check "expired shadow winner" '"IOC-FRESH-CIDR"' "$(echo "$RESULT" | jq '.ioc_matches[0].ioc_id')"
check "expired shadow actors" '["FreshGroup"]' "$(echo "$RESULT" | jq -c '.threat_actors')"

echo ""
echo "=== Test 18: Correlate - Cohesion Sort Tiebreaker ==="
# Campaign B (chain): 3 threats, actors chain-linked, combined=300, cohesion=2/3
# Campaign A (fully connected): 3 threats, all share actor, combined=300, cohesion=1.0
# Same combined_risk -> tiebreak by cohesion desc -> A first
# Campaign B has earlier timestamps -> gets CAMP-001
# Campaign A has later timestamps -> gets CAMP-002
# Output: CAMP-002 (cohesion=1.0) first, CAMP-001 (cohesion=0.667) second

TFC1='{"threat_type":"brute_force","source_ip":"10.0.0.10","first_seen":"2024-01-15T09:00:00Z","last_seen":"2024-01-15T09:10:00Z","risk_score":50.0,"enriched_risk_score":100.0,"threat_actors":["Omega"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
TFC2='{"threat_type":"port_scan","source_ip":"10.0.0.11","first_seen":"2024-01-15T09:10:00Z","last_seen":"2024-01-15T09:15:00Z","risk_score":30.0,"enriched_risk_score":100.0,"threat_actors":["Omega"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'
TFC3='{"threat_type":"lateral_movement","source_ip":"10.0.0.12","first_seen":"2024-01-15T09:20:00Z","last_seen":"2024-01-15T09:25:00Z","risk_score":60.0,"enriched_risk_score":100.0,"threat_actors":["Omega"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'

TCH1='{"threat_type":"data_exfiltration","source_ip":"10.0.0.20","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50.0,"enriched_risk_score":100.0,"threat_actors":["Alpha"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
TCH2='{"threat_type":"privilege_escalation","source_ip":"10.0.0.21","user":"admin","timestamp":"2024-01-15T08:10:00Z","risk_score":40.0,"enriched_risk_score":100.0,"threat_actors":["Alpha","Beta"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'
TCH3='{"threat_type":"brute_force","source_ip":"10.0.0.22","first_seen":"2024-01-15T08:20:00Z","last_seen":"2024-01-15T08:25:00Z","risk_score":60.0,"enriched_risk_score":100.0,"threat_actors":["Beta"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'

RESULT=$(printf '%s\n%s\n%s\n%s\n%s\n%s\n' "$TCH1" "$TCH2" "$TCH3" "$TFC1" "$TFC2" "$TFC3" | ./secsentinel correlate --time-window 60)
# Chain campaign (TCH1-TCH2-TCH3): earliest=08:00 -> CAMP-001
#   TCH1-TCH2: share Alpha, |08:10-08:00|=10<=60 -> linked
#   TCH2-TCH3: share Beta, |08:20-08:10|=10<=60 -> linked
#   TCH1-TCH3: {Alpha} ∩ {Beta} = {} -> NOT linked
#   direct_link_count=2, cohesion=2/3
# Fully connected (TFC1-TFC2-TFC3): earliest=09:00 -> CAMP-002
#   All 3 pairs share Omega and within 20 min -> all linked
#   direct_link_count=3, cohesion=1.0
# Both combined_risk=300. Sort: combined desc (tied), cohesion desc -> CAMP-002 first

check "corr cohesion output count" "2" "$(echo "$RESULT" | wc -l | tr -d ' ')"
FIRST=$(echo "$RESULT" | head -1)
SECOND=$(echo "$RESULT" | tail -1)
check "corr cohesion first id" '"CAMP-002"' "$(echo "$FIRST" | jq '.campaign_id')"
check_float "corr cohesion first cohesion" "1.0" "$(echo "$FIRST" | jq '.cohesion')"
check "corr cohesion first links" "3" "$(echo "$FIRST" | jq '.direct_link_count')"
check_float "corr cohesion first propagation" "30.0" "$(echo "$FIRST" | jq '.propagation_score')"
check "corr cohesion second id" '"CAMP-001"' "$(echo "$SECOND" | jq '.campaign_id')"
check_float "corr cohesion second cohesion" "0.6667" "$(echo "$SECOND" | jq '.cohesion')" "0.001"
check "corr cohesion second links" "2" "$(echo "$SECOND" | jq '.direct_link_count')"
check_float "corr cohesion second propagation" "20.0" "$(echo "$SECOND" | jq '.propagation_score')"

echo ""
echo "=== Test 19: Enrich Shadow - Min-Confidence Filter Blocks Shadow ==="
# Exact IPv4 IOC has low confidence -> fails --min-confidence -> no shadow -> CIDR matches
cat > /tmp/ioc_minconf_shadow.json << 'IOCEOF'
[
  {"id":"IOC-LOWCONF","indicator":"10.0.0.50","indicator_type":"ipv4","threat_actor":"LowGroup","confidence":0.20,"tags":["scanner"],"severity":"low","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24},
  {"id":"IOC-CIDR-OK","indicator":"10.0.0.0/24","indicator_type":"ipv4_cidr","threat_actor":"HighGroup","confidence":0.90,"tags":["apt"],"severity":"critical","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24}
]
IOCEOF

E_MINCONF='{"threat_type":"brute_force","source_ip":"10.0.0.50","target_users":["root"],"first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:05:00Z","risk_score":50.0,"count":6}'

RESULT=$(echo "$E_MINCONF" | ./secsentinel enrich --ioc /tmp/ioc_minconf_shadow.json --reference-time "2024-01-15T10:00:00Z" --min-confidence 0.50)
# IOC-LOWCONF: ff=1.0, bec=0.20*1.0=0.20 < 0.50 -> FILTERED (no shadow)
# IOC-CIDR-OK: ff=1.0, bec=0.90*1.0=0.90 >= 0.50 -> passes
# No shadow -> CIDR matches source_ip
# adj = 0.90*1.0=0.90
# tag_bonus = apt*1.0=100; severity=40; 1 actor=0; 1 type=0
# enriched = 50*(1+0.90)+100+0+40+0 = 95+100+40 = 235

check_float "minconf shadow enriched" "235.0" "$(echo "$RESULT" | jq '.enriched_risk_score')"
check "minconf shadow ioc count" "1" "$(echo "$RESULT" | jq '.ioc_matches | length')"
check "minconf shadow winner" '"IOC-CIDR-OK"' "$(echo "$RESULT" | jq '.ioc_matches[0].ioc_id')"
check "minconf shadow severity" '"critical"' "$(echo "$RESULT" | jq '.ioc_severity')"

echo ""
echo "=== Test 20: Correlate - Four-Threat Chain Cohesion ==="
# 4 threats: A-B, B-C, C-D (chain). direct_link_count=3, cohesion=3/6=0.5

T4C1='{"threat_type":"port_scan","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":30.0,"enriched_risk_score":100.0,"threat_actors":["X1"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'
T4C2='{"threat_type":"brute_force","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":50.0,"enriched_risk_score":200.0,"threat_actors":["X1","X2"],"ioc_severity":"medium","max_ioc_confidence":0.6,"ioc_matches":[]}'
T4C3='{"threat_type":"lateral_movement","source_ip":"10.0.0.3","first_seen":"2024-01-15T08:20:00Z","last_seen":"2024-01-15T08:25:00Z","risk_score":80.0,"enriched_risk_score":300.0,"threat_actors":["X2","X3"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
T4C4='{"threat_type":"data_exfiltration","source_ip":"10.0.0.4","first_seen":"2024-01-15T08:30:00Z","last_seen":"2024-01-15T08:40:00Z","risk_score":100.0,"enriched_risk_score":400.0,"threat_actors":["X3"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'

RESULT=$(printf '%s\n%s\n%s\n%s\n' "$T4C1" "$T4C2" "$T4C3" "$T4C4" | ./secsentinel correlate --time-window 60)
CAMP=$(echo "$RESULT" | head -1)
# T4C1-T4C2: share X1, 10min -> linked
# T4C2-T4C3: share X2, 10min -> linked
# T4C3-T4C4: share X3, 10min -> linked
# T4C1-T4C3: {X1} ∩ {X2,X3} = {} -> NOT linked
# T4C1-T4C4: {X1} ∩ {X3} = {} -> NOT linked
# T4C2-T4C4: {X1,X2} ∩ {X3} = {} -> NOT linked
# direct_link_count=3, max_possible=6, cohesion=0.5

check "corr chain4 threat_count" "4" "$(echo "$CAMP" | jq '.threat_count')"
check "corr chain4 direct_link_count" "3" "$(echo "$CAMP" | jq '.direct_link_count')"
check_float "corr chain4 cohesion" "0.5" "$(echo "$CAMP" | jq '.cohesion')"
check_float "corr chain4 propagation" "75.0" "$(echo "$CAMP" | jq '.propagation_score')"
check_float "corr chain4 combined_risk" "1000.0" "$(echo "$CAMP" | jq '.combined_risk')"
# shared_actors = intersection of {X1} ∩ {X1,X2} ∩ {X2,X3} ∩ {X3} = {} (empty)
check "corr chain4 shared_actors" '[]' "$(echo "$CAMP" | jq -c '.shared_actors')"
check "corr chain4 all_actors" '["X1","X2","X3"]' "$(echo "$CAMP" | jq -c '.all_actors')"

echo ""
echo "=== Test 21: Correlate - Multi-Actor Propagation Score ==="
# Two threats share 2 actors -> multiplier 0.1 (not 0.05)
# Third threat shares 1 actor with second -> multiplier 0.05

T21A='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50.0,"enriched_risk_score":200.0,"threat_actors":["Alpha","Beta","Charlie"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
T21B='{"threat_type":"lateral_movement","source_ip":"10.0.0.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:20:00Z","risk_score":80.0,"enriched_risk_score":300.0,"threat_actors":["Alpha","Beta","Delta"],"ioc_severity":"critical","max_ioc_confidence":0.9,"ioc_matches":[]}'
T21C='{"threat_type":"data_exfiltration","source_ip":"10.0.0.3","first_seen":"2024-01-15T08:20:00Z","last_seen":"2024-01-15T08:30:00Z","risk_score":60.0,"enriched_risk_score":150.0,"threat_actors":["Delta","Echo"],"ioc_severity":"medium","max_ioc_confidence":0.7,"ioc_matches":[]}'

RESULT=$(printf '%s\n%s\n%s\n' "$T21A" "$T21B" "$T21C" | ./secsentinel correlate --time-window 60)
CAMP=$(echo "$RESULT" | head -1)
# T21A-T21B: shared={Alpha,Beta}, count=2 -> mult=0.1, contrib=(200+300)*0.1=50.0
# T21B-T21C: shared={Delta}, count=1 -> mult=0.05, contrib=(300+150)*0.05=22.5
# T21A-T21C: shared={} -> not linked
# direct_link_count=2, propagation_score=72.5
# shared_actors = intersection({A,B,C} ∩ {A,B,D} ∩ {D,E}) = {} (empty!)

check "corr multi-actor threat_count" "3" "$(echo "$CAMP" | jq '.threat_count')"
check "corr multi-actor direct_links" "2" "$(echo "$CAMP" | jq '.direct_link_count')"
check_float "corr multi-actor propagation" "72.5" "$(echo "$CAMP" | jq '.propagation_score')"
check_float "corr multi-actor cohesion" "0.6667" "$(echo "$CAMP" | jq '.cohesion')" "0.001"
check "corr multi-actor shared_actors" '[]' "$(echo "$CAMP" | jq -c '.shared_actors')"
check "corr multi-actor all_actors" '["Alpha","Beta","Charlie","Delta","Echo"]' "$(echo "$CAMP" | jq -c '.all_actors')"

echo ""
echo "=== Test 22: Correlate - Output Tie-Break by campaign_id ==="
# Same combined_risk and same cohesion -> sort by campaign_id ascending
# Campaign A gets CAMP-001 by earlier earliest timestamp, Campaign B gets CAMP-002
# Both have combined_risk=300 and cohesion=1.0

OID1='{"threat_type":"brute_force","source_ip":"10.0.1.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":10.0,"enriched_risk_score":150.0,"threat_actors":["Actor-A"],"ioc_severity":"medium","max_ioc_confidence":0.6,"ioc_matches":[]}'
OID2='{"threat_type":"port_scan","source_ip":"10.0.1.2","first_seen":"2024-01-15T08:10:00Z","last_seen":"2024-01-15T08:15:00Z","risk_score":20.0,"enriched_risk_score":150.0,"threat_actors":["Actor-A"],"ioc_severity":"high","max_ioc_confidence":0.7,"ioc_matches":[]}'
OID3='{"threat_type":"lateral_movement","source_ip":"10.0.2.1","first_seen":"2024-01-15T09:00:00Z","last_seen":"2024-01-15T09:05:00Z","risk_score":30.0,"enriched_risk_score":200.0,"threat_actors":["Actor-B"],"ioc_severity":"critical","max_ioc_confidence":0.8,"ioc_matches":[]}'
OID4='{"threat_type":"data_exfiltration","source_ip":"10.0.2.2","first_seen":"2024-01-15T09:10:00Z","last_seen":"2024-01-15T09:20:00Z","risk_score":40.0,"enriched_risk_score":100.0,"threat_actors":["Actor-B"],"ioc_severity":"low","max_ioc_confidence":0.5,"ioc_matches":[]}'

RESULT=$(printf '%s\n%s\n%s\n%s\n' "$OID1" "$OID2" "$OID3" "$OID4" | ./secsentinel correlate --time-window 60)
FIRST=$(echo "$RESULT" | head -1)
SECOND=$(echo "$RESULT" | tail -1)
check "corr output id tiebreak first" '"CAMP-001"' "$(echo "$FIRST" | jq '.campaign_id')"
check "corr output id tiebreak second" '"CAMP-002"' "$(echo "$SECOND" | jq '.campaign_id')"
check_float "corr output id tiebreak first risk" "300.0" "$(echo "$FIRST" | jq '.combined_risk')"
check_float "corr output id tiebreak second risk" "300.0" "$(echo "$SECOND" | jq '.combined_risk')"
check_float "corr output id tiebreak first cohesion" "1.0" "$(echo "$FIRST" | jq '.cohesion')"
check_float "corr output id tiebreak second cohesion" "1.0" "$(echo "$SECOND" | jq '.cohesion')"

echo ""
echo "=== Test 23: Correlate - threats Array Tie-Break Uses Reference Time Then threat_type ==="
# Same enriched_risk_score for all three threats.
# Two non-PE threats share same reference timestamp 08:00 and are ordered by threat_type.
# PE threat has timestamp 08:30 and should sort after them.

TTA='{"threat_type":"port_scan","source_ip":"10.0.3.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:05:00Z","risk_score":30.0,"enriched_risk_score":200.0,"threat_actors":["TieActor"],"ioc_severity":"medium","max_ioc_confidence":0.6,"ioc_matches":[]}'
TTB='{"threat_type":"brute_force","source_ip":"10.0.3.2","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:04:00Z","risk_score":40.0,"enriched_risk_score":200.0,"threat_actors":["TieActor"],"ioc_severity":"high","max_ioc_confidence":0.7,"ioc_matches":[]}'
TTC='{"threat_type":"privilege_escalation","source_ip":"10.0.3.3","user":"admin","timestamp":"2024-01-15T08:30:00Z","risk_score":50.0,"enriched_risk_score":200.0,"threat_actors":["TieActor"],"ioc_severity":"critical","max_ioc_confidence":0.8,"ioc_matches":[]}'

RESULT=$(printf '%s\n%s\n%s\n' "$TTA" "$TTB" "$TTC" | ./secsentinel correlate --time-window 60)
CAMP=$(echo "$RESULT" | head -1)
check "corr threats tie first" '"brute_force"' "$(echo "$CAMP" | jq '.threats[0].threat_type')"
check "corr threats tie second" '"port_scan"' "$(echo "$CAMP" | jq '.threats[1].threat_type')"
check "corr threats tie third" '"privilege_escalation"' "$(echo "$CAMP" | jq '.threats[2].threat_type')"
check "corr threats tie uses PE timestamp" '"2024-01-15T08:30:00Z"' "$(echo "$CAMP" | jq '.threats[2].timestamp')"

echo ""
echo "=== RESULTS ==="
echo "Passed: $PASS / $TOTAL"
echo "Failed: $FAIL / $TOTAL"

mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then
    echo "1.0" > /logs/verifier/reward.txt
else
    echo "0.0" > /logs/verifier/reward.txt
fi
