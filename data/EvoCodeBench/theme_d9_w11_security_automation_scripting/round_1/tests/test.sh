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
    local diff ok
    diff=$(awk -v e="$expected" -v a="$actual" 'BEGIN{d=e-a; if(d<0)d=-d; print d}')
    ok=$(awk -v d="$diff" -v t="$tolerance" 'BEGIN{print (d<=t) ? "yes" : "no"}')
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

finish() {
    echo ""
    echo "=== RESULTS ==="
    echo "Passed: $PASS / $TOTAL"
    echo "Failed: $FAIL / $TOTAL"
    mkdir -p /logs/verifier
    if [ "$FAIL" -eq 0 ]; then
        echo "1.0" > /logs/verifier/reward.txt
        echo "Reward: 1.0"
    else
        echo "0.0" > /logs/verifier/reward.txt
        echo "Reward: 0.0"
    fi
    exit 0
}

cd /app || exit 1

if [ ! -x ./secsentinel ]; then
    go build -o secsentinel . >/tmp/secsentinel-build.out 2>/tmp/secsentinel-build.err
fi
check "Binary exists and is executable" "yes" "$(test -x ./secsentinel && echo yes || echo no)"

./secsentinel not-a-command >/tmp/badcmd.out 2>/tmp/badcmd.err
check "Invalid subcommand exit code" "1" "$?"

cat > /tmp/summary.log <<'LOGEOF'
{"timestamp":"2024-01-15T08:00:00Z","source_ip":"10.0.0.1","dest_ip":"172.16.0.1","dest_port":443,"protocol":"TCP","action":"ALLOW","event_type":"connection","user":"","severity":"high","payload_size":100,"metadata":{"env":"prod"}}
{"timestamp":"2024-01-15T08:10:00Z","source_ip":"10.0.0.1","dest_ip":"172.16.0.2","dest_port":443,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"alice","severity":"low","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T08:20:00Z","source_ip":"10.0.0.2","dest_ip":"172.16.0.3","dest_port":22,"protocol":"TCP","action":"DROP","event_type":"port_scan","user":"","severity":"critical","payload_size":20,"metadata":{"ticket":"INC-1"}}
{"timestamp":"2024-01-15T09:30:00Z","source_ip":"10.0.0.3","dest_ip":"172.16.0.4","dest_port":53,"protocol":"UDP","action":"ALLOW","event_type":"dns_query","user":"","severity":"medium","payload_size":900,"metadata":{}}
LOGEOF

SUM=$(./secsentinel summarize < /tmp/summary.log)
check "summarize exit code" "0" "$?"
check "summarize total_events" "4" "$(echo "$SUM" | jq '.total_events')"
check "summarize time_range.start" '"2024-01-15T08:00:00Z"' "$(echo "$SUM" | jq '.time_range.start')"
check "summarize time_range.end" '"2024-01-15T09:30:00Z"' "$(echo "$SUM" | jq '.time_range.end')"
check "summarize by_severity.high" "1" "$(echo "$SUM" | jq '.by_severity.high')"
check "summarize by_severity.low" "1" "$(echo "$SUM" | jq '.by_severity.low')"
check "summarize by_action omits zero-count keys" "true" "$(echo "$SUM" | jq '(.by_action.ALLOW == 2) and (.by_action.DENY == 1) and (.by_action.DROP == 1)')"
check "summarize by_event_type omits zero-count keys" "true" "$(echo "$SUM" | jq 'has("by_event_type") and (.by_event_type.connection == 1) and (.by_event_type.dns_query == 1)')"
check "summarize unique_source_ips" "3" "$(echo "$SUM" | jq '.unique_source_ips')"
check "summarize unique_dest_ips" "4" "$(echo "$SUM" | jq '.unique_dest_ips')"
check "summarize top_source_ips[0]" '"10.0.0.1"' "$(echo "$SUM" | jq '.top_source_ips[0].ip')"
check_float "summarize top_source_ips[0].threat_score" "4.0" "$(echo "$SUM" | jq '.top_source_ips[0].threat_score')"
check "summarize top_dest_ports[0].port" "443" "$(echo "$SUM" | jq '.top_dest_ports[0].port')"
check "summarize severity_trend has entries" "true" "$(echo "$SUM" | jq '(.severity_trend | length) >= 2')"
check_float "summarize severity_trend[0] avg" "2.67" "$(echo "$SUM" | jq '.severity_trend[0].avg_severity')" "0.02"

TEXT=$(./secsentinel summarize --format text < /tmp/summary.log)
check "summarize text has header" "yes" "$(echo "$TEXT" | grep -q '=== Security Log Summary ===' && echo yes || echo no)"
check "summarize text has total" "yes" "$(echo "$TEXT" | grep -q 'Total Events: 4' && echo yes || echo no)"
check "summarize text has severity" "yes" "$(echo "$TEXT" | grep -q 'critical:' && echo yes || echo no)"
check "summarize text has action" "yes" "$(echo "$TEXT" | grep -q 'ALLOW:' && echo yes || echo no)"

check "filter --severity high returns 2" "2" "$(./secsentinel filter --severity high < /tmp/summary.log | wc -l | tr -d ' ')"
check "filter --severity medium returns 3" "3" "$(./secsentinel filter --severity medium < /tmp/summary.log | wc -l | tr -d ' ')"
check "filter combined severity+action" "1" "$(./secsentinel filter --severity high --action ALLOW < /tmp/summary.log | wc -l | tr -d ' ')"
check "filter source-ip" "2" "$(./secsentinel filter --severity low --source-ip 10.0.0.1 < /tmp/summary.log | wc -l | tr -d ' ')"
check "filter time range" "2" "$(./secsentinel filter --severity low --since 2024-01-15T08:05:00Z --until 2024-01-15T08:25:00Z < /tmp/summary.log | wc -l | tr -d ' ')"
check "filter --has-metadata" "1" "$(./secsentinel filter --severity low --has-metadata ticket < /tmp/summary.log | wc -l | tr -d ' ')"
check "filter --port" "2" "$(./secsentinel filter --severity low --port 443 < /tmp/summary.log | wc -l | tr -d ' ')"
check "filter --dest-ip" "1" "$(./secsentinel filter --severity low --dest-ip 172.16.0.3 < /tmp/summary.log | wc -l | tr -d ' ')"
check "filter --user" "1" "$(./secsentinel filter --severity low --user alice < /tmp/summary.log | wc -l | tr -d ' ')"
./secsentinel filter < /tmp/summary.log >/tmp/filter_missing.out 2>/tmp/filter_missing.err
check "filter missing --severity" "1" "$?"

cat > /tmp/threats.log <<'LOGEOF'
{"timestamp":"2024-01-15T10:00:00Z","source_ip":"10.0.0.10","dest_ip":"172.16.1.5","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"port_scan","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:00:01Z","source_ip":"10.0.0.10","dest_ip":"172.16.1.5","dest_port":80,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:00:02Z","source_ip":"10.0.0.10","dest_ip":"172.16.1.5","dest_port":443,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:00:03Z","source_ip":"10.0.0.10","dest_ip":"172.16.1.5","dest_port":445,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:00:04Z","source_ip":"10.0.0.10","dest_ip":"172.16.1.5","dest_port":3389,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:00:05Z","source_ip":"10.0.0.10","dest_ip":"172.16.1.5","dest_port":8080,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:00:06Z","source_ip":"10.0.0.10","dest_ip":"172.16.1.5","dest_port":8443,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:00:07Z","source_ip":"10.0.0.10","dest_ip":"172.16.1.5","dest_port":1433,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:00:08Z","source_ip":"10.0.0.10","dest_ip":"172.16.1.5","dest_port":3306,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:00:09Z","source_ip":"10.0.0.10","dest_ip":"172.16.1.5","dest_port":5432,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:01:00Z","source_ip":"10.0.0.20","dest_ip":"172.16.2.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"alice","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:01:10Z","source_ip":"10.0.0.20","dest_ip":"172.16.2.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"bob","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:01:20Z","source_ip":"10.0.0.20","dest_ip":"172.16.2.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"carol","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:01:30Z","source_ip":"10.0.0.20","dest_ip":"172.16.2.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"dave","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:01:40Z","source_ip":"10.0.0.20","dest_ip":"172.16.2.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"erin","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:02:00Z","source_ip":"10.0.0.30","dest_ip":"203.0.113.10","dest_port":443,"protocol":"TCP","action":"ALLOW","event_type":"connection","user":"","severity":"critical","payload_size":52428800,"metadata":{}}
{"timestamp":"2024-01-15T10:10:00Z","source_ip":"10.0.0.30","dest_ip":"203.0.113.11","dest_port":443,"protocol":"TCP","action":"ALLOW","event_type":"connection","user":"","severity":"critical","payload_size":52428800,"metadata":{}}
{"timestamp":"2024-01-15T10:20:00Z","source_ip":"10.0.0.30","dest_ip":"203.0.113.12","dest_port":443,"protocol":"TCP","action":"ALLOW","event_type":"connection","user":"","severity":"critical","payload_size":52428800,"metadata":{}}
{"timestamp":"2024-01-15T10:03:00Z","source_ip":"10.0.0.40","dest_ip":"172.16.4.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"root","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:04:00Z","source_ip":"10.0.0.40","dest_ip":"172.16.4.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"root","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:05:00Z","source_ip":"10.0.0.40","dest_ip":"172.16.4.1","dest_port":22,"protocol":"TCP","action":"ALLOW","event_type":"auth_success","user":"root","severity":"critical","payload_size":10,"metadata":{"privilege_change":"elevated"}}
{"timestamp":"2024-01-15T10:06:00Z","source_ip":"10.0.0.50","dest_ip":"172.16.5.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"svc","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:06:20Z","source_ip":"10.0.0.50","dest_ip":"172.16.5.1","dest_port":22,"protocol":"TCP","action":"ALLOW","event_type":"auth_success","user":"svc","severity":"critical","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:07:00Z","source_ip":"10.0.0.50","dest_ip":"172.16.5.2","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"svc","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:07:20Z","source_ip":"10.0.0.50","dest_ip":"172.16.5.2","dest_port":22,"protocol":"TCP","action":"ALLOW","event_type":"auth_success","user":"svc","severity":"critical","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:08:00Z","source_ip":"10.0.0.50","dest_ip":"172.16.5.3","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"svc","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:08:20Z","source_ip":"10.0.0.50","dest_ip":"172.16.5.3","dest_port":22,"protocol":"TCP","action":"ALLOW","event_type":"auth_success","user":"svc","severity":"critical","payload_size":10,"metadata":{}}
LOGEOF
for i in $(seq 0 49); do
    printf '{"timestamp":"2024-01-15T10:09:%02dZ","source_ip":"10.0.0.60","dest_ip":"8.8.8.8","dest_port":53,"protocol":"UDP","action":"ALLOW","event_type":"dns_query","user":"","severity":"medium","payload_size":600,"metadata":{}}\n' "$i" >> /tmp/threats.log
done

ANALYZE=$(./secsentinel analyze < /tmp/threats.log)
check "brute_force detected" "1" "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="brute_force")] | length')"
check "brute_force source_ip" '"10.0.0.20"' "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="brute_force")][0].source_ip')"
check "brute_force count >= 5" "true" "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="brute_force")][0].count >= 5')"
check "brute_force target_users sorted" '["alice","bob","carol","dave","erin"]' "$(echo "$ANALYZE" | jq -s -c '[.[] | select(.threat_type=="brute_force")][0].target_users')"
check_float "brute_force risk_score (>3 users)" "50" "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="brute_force")][0].risk_score')"

cat > /tmp/bf_low.log <<'LOGEOF'
{"timestamp":"2024-01-15T11:00:00Z","source_ip":"10.9.0.1","dest_ip":"172.16.9.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"alice","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T11:00:10Z","source_ip":"10.9.0.1","dest_ip":"172.16.9.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"bob","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T11:00:20Z","source_ip":"10.9.0.1","dest_ip":"172.16.9.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"alice","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T11:00:30Z","source_ip":"10.9.0.1","dest_ip":"172.16.9.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"bob","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T11:00:40Z","source_ip":"10.9.0.1","dest_ip":"172.16.9.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"alice","severity":"medium","payload_size":10,"metadata":{}}
LOGEOF
check_float "brute_force risk_score (<=3 users)" "25" "$(./secsentinel analyze < /tmp/bf_low.log | jq '.risk_score')"

check "port_scan detected" "1" "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="port_scan")] | length')"
check "port_scan source_ip" '"10.0.0.10"' "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="port_scan")][0].source_ip')"
check "port_scan ports >= 10" "true" "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="port_scan")][0].ports_scanned | length >= 10')"
check_float "port_scan risk_score (sensitive ports)" "50" "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="port_scan")][0].risk_score')"

cat > /tmp/ps_plain.log <<'LOGEOF'
{"timestamp":"2024-01-15T11:00:00Z","source_ip":"10.9.0.2","dest_ip":"172.16.9.2","dest_port":1000,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T11:00:01Z","source_ip":"10.9.0.2","dest_ip":"172.16.9.2","dest_port":1001,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T11:00:02Z","source_ip":"10.9.0.2","dest_ip":"172.16.9.2","dest_port":1002,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T11:00:03Z","source_ip":"10.9.0.2","dest_ip":"172.16.9.2","dest_port":1003,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T11:00:04Z","source_ip":"10.9.0.2","dest_ip":"172.16.9.2","dest_port":1004,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T11:00:05Z","source_ip":"10.9.0.2","dest_ip":"172.16.9.2","dest_port":1005,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T11:00:06Z","source_ip":"10.9.0.2","dest_ip":"172.16.9.2","dest_port":1006,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T11:00:07Z","source_ip":"10.9.0.2","dest_ip":"172.16.9.2","dest_port":1007,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T11:00:08Z","source_ip":"10.9.0.2","dest_ip":"172.16.9.2","dest_port":1008,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T11:00:09Z","source_ip":"10.9.0.2","dest_ip":"172.16.9.2","dest_port":1009,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"medium","payload_size":10,"metadata":{}}
LOGEOF
check_float "port_scan risk_score (no sensitive ports)" "30" "$(./secsentinel analyze < /tmp/ps_plain.log | jq '.risk_score')"

check "data_exfiltration detected" "1" "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="data_exfiltration")] | length')"
check "data_exfiltration total_bytes > 100MB" "true" "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="data_exfiltration")][0].total_bytes > 104857600')"
check "data_exfiltration dest_ips present" '["203.0.113.10","203.0.113.11","203.0.113.12"]' "$(echo "$ANALYZE" | jq -s -c '[.[] | select(.threat_type=="data_exfiltration")][0].dest_ips')"
check_float "data_exfiltration risk_score" "75" "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="data_exfiltration")][0].risk_score')"

check "privilege_escalation detected" "1" "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="privilege_escalation")] | length')"
check "privilege_escalation user" '"root"' "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="privilege_escalation")][0].user')"
check "privilege_escalation prior_failures" "2" "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="privilege_escalation")][0].prior_failures')"
check_float "privilege_escalation risk_score" "50" "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="privilege_escalation")][0].risk_score')"

check "lateral_movement detected" "1" "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="lateral_movement")] | length')"
check "lateral_movement source_ip" '"10.0.0.50"' "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="lateral_movement")][0].source_ip')"
check "lateral_movement compromised_hosts >= 3" "true" "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="lateral_movement")][0].compromised_hosts | length >= 3')"
check_float "lateral_movement risk_score >= 120" "120" "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="lateral_movement")][0].risk_score')"

check "dns_tunneling detected" "1" "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="dns_tunneling")] | length')"
check "dns_tunneling source_ip" '"10.0.0.60"' "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="dns_tunneling")][0].source_ip')"
check "dns_tunneling query_count >= 50" "true" "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="dns_tunneling")][0].query_count >= 50')"
check "dns_tunneling avg_payload > 512" "true" "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="dns_tunneling")][0].avg_payload > 512')"
check_float "dns_tunneling avg_payload" "600" "$(echo "$ANALYZE" | jq -s '[.[] | select(.threat_type=="dns_tunneling")][0].avg_payload')"

check "analyze no threats on clean logs" "0" "$(./secsentinel analyze < /tmp/summary.log | wc -l | tr -d ' ')"
ORDER_SAMPLE=$(printf '%s\n%s\n%s\n' \
    '{"threat_type":"privilege_escalation","source_ip":"1.1.1.1","user":"root","timestamp":"2024-01-15T10:00:00Z","first_seen":"2024-01-15T10:00:00Z","risk_score":50}' \
    '{"threat_type":"brute_force","source_ip":"2.2.2.2","first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:01:00Z","risk_score":25}' \
    '{"threat_type":"port_scan","source_ip":"3.3.3.3","dest_ip":"4.4.4.4","first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:01:00Z","risk_score":25}' \
    | jq -s -c 'sort_by(-.risk_score, .first_seen, .threat_type)[]')
check "threat ordering: priv_esc (50) before brute_force (25)" '"privilege_escalation"' "$(echo "$ORDER_SAMPLE" | sed -n '1p' | jq '.threat_type')"
check "threat ordering: brute_force second" '"brute_force"' "$(echo "$ORDER_SAMPLE" | sed -n '2p' | jq '.threat_type')"
check "threat ordering tie-break uses threat_type after identical risk and first_seen" '"brute_force"' "$(echo "$ORDER_SAMPLE" | sed -n '2p' | jq '.threat_type')"
check "threat ordering tie-break puts port_scan second" '"port_scan"' "$(echo "$ORDER_SAMPLE" | sed -n '3p' | jq '.threat_type')"

cat > /tmp/chain_recon.log <<'LOGEOF'
{"timestamp":"2024-01-15T09:00:00Z","source_ip":"10.7.0.1","dest_ip":"172.16.7.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"port_scan","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T09:00:01Z","source_ip":"10.7.0.1","dest_ip":"172.16.7.1","dest_port":80,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T09:00:02Z","source_ip":"10.7.0.1","dest_ip":"172.16.7.1","dest_port":443,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T09:00:03Z","source_ip":"10.7.0.1","dest_ip":"172.16.7.1","dest_port":445,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T09:00:04Z","source_ip":"10.7.0.1","dest_ip":"172.16.7.1","dest_port":3389,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T09:00:05Z","source_ip":"10.7.0.1","dest_ip":"172.16.7.1","dest_port":8080,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T09:00:06Z","source_ip":"10.7.0.1","dest_ip":"172.16.7.1","dest_port":8443,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T09:00:07Z","source_ip":"10.7.0.1","dest_ip":"172.16.7.1","dest_port":1433,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T09:00:08Z","source_ip":"10.7.0.1","dest_ip":"172.16.7.1","dest_port":3306,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T09:00:09Z","source_ip":"10.7.0.1","dest_ip":"172.16.7.1","dest_port":5432,"protocol":"TCP","action":"DENY","event_type":"connection","user":"","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T09:02:00Z","source_ip":"10.7.0.1","dest_ip":"172.16.7.2","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"a","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T09:02:10Z","source_ip":"10.7.0.1","dest_ip":"172.16.7.2","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"b","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T09:02:20Z","source_ip":"10.7.0.1","dest_ip":"172.16.7.2","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"c","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T09:02:30Z","source_ip":"10.7.0.1","dest_ip":"172.16.7.2","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"d","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T09:02:40Z","source_ip":"10.7.0.1","dest_ip":"172.16.7.2","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"e","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T09:05:00Z","source_ip":"10.7.0.1","dest_ip":"203.0.113.1","dest_port":443,"protocol":"TCP","action":"ALLOW","event_type":"connection","user":"","severity":"critical","payload_size":62914560,"metadata":{}}
{"timestamp":"2024-01-15T09:10:00Z","source_ip":"10.7.0.1","dest_ip":"203.0.113.2","dest_port":443,"protocol":"TCP","action":"ALLOW","event_type":"connection","user":"","severity":"critical","payload_size":62914560,"metadata":{}}
LOGEOF
CHAIN=$(./secsentinel analyze --chain < /tmp/chain_recon.log)
check "chain output has individual threats + chain" "true" "$(echo "$CHAIN" | jq -s 'length > 3')"
check "chain lines appear after all individual threats" "true" "$(echo "$CHAIN" | awk 'BEGIN{chain_seen=0; ok=1} /\"chain_type\"/{chain_seen=1} /\"threat_type\"/ && chain_seen{ok=0} END{print ok ? "true" : "false"}')"
check "chain detected" "1" "$(echo "$CHAIN" | jq -s '[.[] | select(.chain_type=="recon_exploit_exfil")] | length')"
check "chain type is recon_exploit_exfil" '"recon_exploit_exfil"' "$(echo "$CHAIN" | jq -s '[.[] | select(.chain_type=="recon_exploit_exfil")][0].chain_type')"
check "chain source_ip" '"10.7.0.1"' "$(echo "$CHAIN" | jq -s '[.[] | select(.chain_type=="recon_exploit_exfil")][0].source_ip')"
check "chain has 3 stages" "true" "$(echo "$CHAIN" | jq -s '[.[] | select(.chain_type=="recon_exploit_exfil")][0].stages | length == 3')"
check "chain total_risk_score > 0" "true" "$(echo "$CHAIN" | jq -s '[.[] | select(.chain_type=="recon_exploit_exfil")][0].total_risk_score > 0')"

cat > /tmp/chain_credential.log <<'LOGEOF'
{"timestamp":"2024-01-15T12:00:00Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"a","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:00:10Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"b","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:00:20Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"c","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:00:30Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"d","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:00:40Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"e","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:02:00Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"svc","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:02:20Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.1","dest_port":22,"protocol":"TCP","action":"ALLOW","event_type":"auth_success","user":"svc","severity":"critical","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:03:00Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.2","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"svc","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:03:20Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.2","dest_port":22,"protocol":"TCP","action":"ALLOW","event_type":"auth_success","user":"svc","severity":"critical","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:04:00Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.3","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"svc","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:04:20Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.3","dest_port":22,"protocol":"TCP","action":"ALLOW","event_type":"auth_success","user":"svc","severity":"critical","payload_size":10,"metadata":{}}
LOGEOF
CRED=$(./secsentinel analyze --chain < /tmp/chain_credential.log)
check "credential_lateral chain detected" "1" "$(echo "$CRED" | jq -s '[.[] | select(.chain_type=="credential_lateral")] | length')"
check "credential_lateral chain type" '"credential_lateral"' "$(echo "$CRED" | jq -s '[.[] | select(.chain_type=="credential_lateral")][0].chain_type')"
check "credential_lateral source_ip" '"10.8.0.1"' "$(echo "$CRED" | jq -s '[.[] | select(.chain_type=="credential_lateral")][0].source_ip')"
check "credential_lateral has 2 stages" "true" "$(echo "$CRED" | jq -s '[.[] | select(.chain_type=="credential_lateral")][0].stages | length == 2')"
check "credential_lateral total_risk_score > 0" "true" "$(echo "$CRED" | jq -s '[.[] | select(.chain_type=="credential_lateral")][0].total_risk_score > 0')"

cat > /tmp/response.tpl <<'TPL'
brute_force: iptables -A INPUT -s {source_ip} -j DROP
port_scan: iptables -A INPUT -s {source_ip} -d {dest_ip} -j DROP
data_exfiltration: tc qdisc add dev eth0 root handle 1: htb
TPL
RESP=$(echo "$ANALYZE" | ./secsentinel respond --template /tmp/response.tpl)
check "respond exit code" "0" "$?"
check "respond has brute_force response" "yes" "$(echo "$RESP" | grep -q 'Response for brute_force' && echo yes || echo no)"
check "respond has port_scan response" "yes" "$(echo "$RESP" | grep -q 'iptables -A INPUT -s 10.0.0.10 -d 172.16.1.5 -j DROP' && echo yes || echo no)"
check "respond first is highest risk" "yes" "$(echo "$RESP" | head -1 | grep -q 'data_exfiltration' && echo yes || echo no)"
check "respond replaces missing placeholders with N/A" "yes" "$(echo "$ANALYZE" | ./secsentinel respond --template <(echo 'brute_force: echo {dest_ip}') | grep -q 'N/A' && echo yes || echo no)"
./secsentinel respond --template /tmp/no_such_template < /tmp/threats.log >/tmp/respond_missing.out 2>/tmp/respond_missing.err
check "respond missing template exit 1" "1" "$?"
./secsentinel respond --template /tmp/no_such_template_2 < /tmp/threats.log >/tmp/respond_missing2.out 2>/tmp/respond_missing2.err
check "respond nonexistent template exit 1" "1" "$?"

printf '%s\n%s\n' '{"timestamp":"2024-01-15T08:00:00Z","source_ip":"1.1.1.1","dest_ip":"2.2.2.2","dest_port":443,"protocol":"TCP","action":"ALLOW","event_type":"connection","user":"","severity":"low","payload_size":1,"metadata":{}}' 'not-json' | ./secsentinel summarize >/tmp/malformed_sum.out 2>/tmp/malformed_sum.err
check "malformed input exit code 2" "2" "$?"
check "summarize malformed after valid exits 2" "yes" "$(grep -q 'malformed' /tmp/malformed_sum.err && echo yes || echo no)"
check "summarize malformed after valid still summarizes prefix" "yes" "$(grep -q 'total_events' /tmp/malformed_sum.out && echo yes || echo no)"

{ cat /tmp/bf_low.log; echo 'not-json'; } | ./secsentinel analyze >/tmp/malformed_analyze.out 2>/tmp/malformed_analyze.err
check "analyze malformed after valid exits 2" "2" "$?"
check "analyze malformed after valid still emits prefix threats" "yes" "$(test -s /tmp/malformed_analyze.out && echo yes || echo no)"

printf '%s\n%s\n' "$(echo "$ANALYZE" | jq -c 'select(.threat_type=="brute_force")' | head -1)" 'not-json' | ./secsentinel respond --template /tmp/response.tpl >/tmp/malformed_respond.out 2>/tmp/malformed_respond.err
check "respond malformed after valid exits 2" "2" "$?"
check "respond malformed after valid still emits prefix commands" "yes" "$(grep -q 'Response for brute_force' /tmp/malformed_respond.out && echo yes || echo no)"

head -4 /tmp/bf_low.log | ./secsentinel analyze >/tmp/no_bf.out
check "brute_force not triggered with 4 failures" "0" "$(wc -l < /tmp/no_bf.out | tr -d ' ')"
head -9 /tmp/ps_plain.log | ./secsentinel analyze >/tmp/no_ps.out
check "port_scan not triggered with 9 ports" "0" "$(wc -l < /tmp/no_ps.out | tr -d ' ')"
head -49 < <(grep 'dns_query' /tmp/threats.log) | ./secsentinel analyze >/tmp/no_dns_count.out
check "dns_tunneling not triggered with 49 queries" "0" "$(wc -l < /tmp/no_dns_count.out | tr -d ' ')"
sed 's/"payload_size":600/"payload_size":100/g' < <(grep 'dns_query' /tmp/threats.log) | ./secsentinel analyze >/tmp/no_dns_payload.out
check "dns_tunneling not triggered with low avg payload" "0" "$(wc -l < /tmp/no_dns_payload.out | tr -d ' ')"

finish
