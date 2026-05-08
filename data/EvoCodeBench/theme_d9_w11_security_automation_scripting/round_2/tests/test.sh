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

./secsentinel nope >/tmp/badcmd.out 2>/tmp/badcmd.err
check "Invalid subcommand exit code" "1" "$?"

cat > /tmp/base.log <<'LOGEOF'
{"timestamp":"2024-01-15T08:00:00Z","source_ip":"10.0.0.1","dest_ip":"172.16.0.1","dest_port":443,"protocol":"TCP","action":"ALLOW","event_type":"connection","user":"","severity":"high","payload_size":100,"metadata":{"env":"prod"}}
{"timestamp":"2024-01-15T08:10:00Z","source_ip":"10.0.0.1","dest_ip":"172.16.0.2","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"alice","severity":"low","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T08:20:00Z","source_ip":"10.0.0.2","dest_ip":"172.16.0.3","dest_port":22,"protocol":"TCP","action":"DROP","event_type":"port_scan","user":"","severity":"critical","payload_size":20,"metadata":{"ticket":"INC-1"}}
{"timestamp":"2024-01-15T09:30:00Z","source_ip":"10.0.0.3","dest_ip":"172.16.0.4","dest_port":53,"protocol":"UDP","action":"ALLOW","event_type":"dns_query","user":"","severity":"medium","payload_size":900,"metadata":{}}
LOGEOF
SUM=$(./secsentinel summarize < /tmp/base.log)
check "summarize exit code" "0" "$?"
check "summarize total_events" "4" "$(echo "$SUM" | jq '.total_events')"
check "summarize time_range.start" '"2024-01-15T08:00:00Z"' "$(echo "$SUM" | jq '.time_range.start')"
check "summarize time_range.end" '"2024-01-15T09:30:00Z"' "$(echo "$SUM" | jq '.time_range.end')"
check "summarize by_severity.high" "1" "$(echo "$SUM" | jq '.by_severity.high')"
check "summarize by_severity.low" "1" "$(echo "$SUM" | jq '.by_severity.low')"
check "summarize unique_source_ips" "3" "$(echo "$SUM" | jq '.unique_source_ips')"
check "summarize unique_dest_ips" "4" "$(echo "$SUM" | jq '.unique_dest_ips')"
check "summarize top_source_ips[0]" '"10.0.0.1"' "$(echo "$SUM" | jq '.top_source_ips[0].ip')"
check_float "summarize top_source_ips[0].threat_score" "4.0" "$(echo "$SUM" | jq '.top_source_ips[0].threat_score')"
check "summarize top_dest_ports[0].port" "22" "$(echo "$SUM" | jq '.top_dest_ports[0].port')"
check "summarize severity_trend has entries" "true" "$(echo "$SUM" | jq '(.severity_trend | length) >= 2')"
TEXT=$(./secsentinel summarize --format text < /tmp/base.log)
check "summarize text has header" "yes" "$(echo "$TEXT" | grep -q 'Security Log Summary' && echo yes || echo no)"
check "summarize text has total" "yes" "$(echo "$TEXT" | grep -q 'Total Events: 4' && echo yes || echo no)"
check "summarize text has severity" "yes" "$(echo "$TEXT" | grep -q 'critical:' && echo yes || echo no)"
check "summarize text has action" "yes" "$(echo "$TEXT" | grep -q 'ALLOW:' && echo yes || echo no)"
check "filter --severity high returns 2" "2" "$(./secsentinel filter --severity high < /tmp/base.log | wc -l | tr -d ' ')"
check "filter --severity medium returns 3" "3" "$(./secsentinel filter --severity medium < /tmp/base.log | wc -l | tr -d ' ')"
check "filter combined severity+action" "1" "$(./secsentinel filter --severity high --action ALLOW < /tmp/base.log | wc -l | tr -d ' ')"
check "filter source-ip" "2" "$(./secsentinel filter --severity low --source-ip 10.0.0.1 < /tmp/base.log | wc -l | tr -d ' ')"
check "filter time range" "2" "$(./secsentinel filter --severity low --since 2024-01-15T08:05:00Z --until 2024-01-15T08:25:00Z < /tmp/base.log | wc -l | tr -d ' ')"
check "filter --has-metadata" "1" "$(./secsentinel filter --severity low --has-metadata ticket < /tmp/base.log | wc -l | tr -d ' ')"
check "filter --port" "2" "$(./secsentinel filter --severity low --port 22 < /tmp/base.log | wc -l | tr -d ' ')"
check "filter --dest-ip" "1" "$(./secsentinel filter --severity low --dest-ip 172.16.0.3 < /tmp/base.log | wc -l | tr -d ' ')"
check "filter --user" "1" "$(./secsentinel filter --severity low --user alice < /tmp/base.log | wc -l | tr -d ' ')"
./secsentinel filter < /tmp/base.log >/tmp/filter_missing.out 2>/tmp/filter_missing.err
check "filter missing --severity" "1" "$?"

cat > /tmp/basic_bf.log <<'LOGEOF'
{"timestamp":"2024-01-15T10:00:00Z","source_ip":"10.0.0.5","dest_ip":"172.16.0.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"root","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:00:10Z","source_ip":"10.0.0.5","dest_ip":"172.16.0.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"alice","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:00:20Z","source_ip":"10.0.0.5","dest_ip":"172.16.0.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"bob","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:00:30Z","source_ip":"10.0.0.5","dest_ip":"172.16.0.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"carol","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T10:00:40Z","source_ip":"10.0.0.5","dest_ip":"172.16.0.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"dave","severity":"medium","payload_size":10,"metadata":{}}
LOGEOF
BF=$(./secsentinel analyze < /tmp/basic_bf.log)
check "brute_force detected" '"brute_force"' "$(echo "$BF" | jq '.threat_type')"
check "brute_force source_ip" '"10.0.0.5"' "$(echo "$BF" | jq '.source_ip')"
check "brute_force count >= 5" "true" "$(echo "$BF" | jq '.count >= 5')"
check_float "brute_force risk_score (>3 users)" "50" "$(echo "$BF" | jq '.risk_score')"

cat > /tmp/bf_low.log <<'LOGEOF'
{"timestamp":"2024-01-15T11:00:00Z","source_ip":"10.9.0.1","dest_ip":"172.16.9.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"alice","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T11:00:10Z","source_ip":"10.9.0.1","dest_ip":"172.16.9.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"bob","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T11:00:20Z","source_ip":"10.9.0.1","dest_ip":"172.16.9.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"alice","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T11:00:30Z","source_ip":"10.9.0.1","dest_ip":"172.16.9.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"bob","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T11:00:40Z","source_ip":"10.9.0.1","dest_ip":"172.16.9.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"alice","severity":"medium","payload_size":10,"metadata":{}}
LOGEOF
check_float "brute_force risk_score (<=3 users)" "25" "$(./secsentinel analyze < /tmp/bf_low.log | jq '.risk_score')"

cat > /tmp/response.tpl <<'TPL'
brute_force: iptables -A INPUT -s {source_ip} -j DROP
TPL
RESP=$(echo "$BF" | ./secsentinel respond --template /tmp/response.tpl)
check "respond exit code" "0" "$?"
check "respond has brute_force response" "yes" "$(echo "$RESP" | grep -q 'iptables -A INPUT -s 10.0.0.5 -j DROP' && echo yes || echo no)"
./secsentinel respond --template /tmp/no_such_template < /tmp/basic_bf.log >/tmp/respond_missing.out 2>/tmp/respond_missing.err
check "respond missing template exit 1" "1" "$?"

printf '%s\n%s\n' "$(head -1 /tmp/basic_bf.log)" 'not-json' | ./secsentinel analyze >/tmp/malformed_analyze.out 2>/tmp/malformed_analyze.err
check "malformed input exit code 2" "2" "$?"
head -4 /tmp/basic_bf.log | ./secsentinel analyze >/tmp/no_bf.out
check "brute_force not triggered with 4 failures" "0" "$(wc -l < /tmp/no_bf.out | tr -d ' ')"

cat > /tmp/analyze_more.log <<'LOGEOF'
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
{"timestamp":"2024-01-15T10:02:00Z","source_ip":"10.0.0.30","dest_ip":"203.0.113.10","dest_port":443,"protocol":"TCP","action":"ALLOW","event_type":"connection","user":"","severity":"critical","payload_size":62914560,"metadata":{}}
{"timestamp":"2024-01-15T10:10:00Z","source_ip":"10.0.0.30","dest_ip":"203.0.113.11","dest_port":443,"protocol":"TCP","action":"ALLOW","event_type":"connection","user":"","severity":"critical","payload_size":62914560,"metadata":{}}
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
    printf '{"timestamp":"2024-01-15T10:09:%02dZ","source_ip":"10.0.0.60","dest_ip":"8.8.8.8","dest_port":53,"protocol":"UDP","action":"ALLOW","event_type":"dns_query","user":"","severity":"medium","payload_size":600,"metadata":{}}\n' "$i" >> /tmp/analyze_more.log
done
MORE=$(./secsentinel analyze < /tmp/analyze_more.log)
check "port_scan detected" "1" "$(echo "$MORE" | jq -s '[.[] | select(.threat_type=="port_scan")] | length')"
check "port_scan source_ip" '"10.0.0.10"' "$(echo "$MORE" | jq -s '[.[] | select(.threat_type=="port_scan")][0].source_ip')"
check_float "port_scan risk_score (sensitive ports)" "50" "$(echo "$MORE" | jq -s '[.[] | select(.threat_type=="port_scan")][0].risk_score')"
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
head -9 /tmp/ps_plain.log | ./secsentinel analyze >/tmp/no_ps.out
check "port_scan not triggered with 9 ports" "0" "$(wc -l < /tmp/no_ps.out | tr -d ' ')"
check "data_exfiltration detected" "1" "$(echo "$MORE" | jq -s '[.[] | select(.threat_type=="data_exfiltration")] | length')"
check_float "data_exfiltration risk_score" "60" "$(echo "$MORE" | jq -s '[.[] | select(.threat_type=="data_exfiltration")][0].risk_score')"
check "privilege_escalation detected" "1" "$(echo "$MORE" | jq -s '[.[] | select(.threat_type=="privilege_escalation")] | length')"
check "privilege_escalation user" '"root"' "$(echo "$MORE" | jq -s '[.[] | select(.threat_type=="privilege_escalation")][0].user')"
check_float "privilege_escalation risk_score" "50" "$(echo "$MORE" | jq -s '[.[] | select(.threat_type=="privilege_escalation")][0].risk_score')"
check "lateral_movement detected" "1" "$(echo "$MORE" | jq -s '[.[] | select(.threat_type=="lateral_movement")] | length')"
check "lateral_movement source_ip" '"10.0.0.50"' "$(echo "$MORE" | jq -s '[.[] | select(.threat_type=="lateral_movement")][0].source_ip')"
check_float "lateral_movement risk_score >= 120" "120" "$(echo "$MORE" | jq -s '[.[] | select(.threat_type=="lateral_movement")][0].risk_score')"
check "dns_tunneling detected" "1" "$(echo "$MORE" | jq -s '[.[] | select(.threat_type=="dns_tunneling")] | length')"
check_float "dns_tunneling avg_payload" "600" "$(echo "$MORE" | jq -s '[.[] | select(.threat_type=="dns_tunneling")][0].avg_payload')"
check "threat ordering: priv_esc before brute_force" "true" "$(printf '%s\n%s\n' '{"threat_type":"privilege_escalation","source_ip":"1.1.1.1","user":"root","timestamp":"2024-01-15T10:00:00Z","risk_score":50}' '{"threat_type":"brute_force","source_ip":"2.2.2.2","first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:01:00Z","risk_score":25}' | jq -s 'sort_by(-.risk_score)[0].threat_type=="privilege_escalation"')"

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
check "chain detected" "1" "$(echo "$CHAIN" | jq -s '[.[] | select(.chain_type=="recon_exploit_exfil")] | length')"
check "chain type is recon_exploit_exfil" '"recon_exploit_exfil"' "$(echo "$CHAIN" | jq -s '[.[] | select(.chain_type=="recon_exploit_exfil")][0].chain_type')"
check "chain source_ip" '"10.7.0.1"' "$(echo "$CHAIN" | jq -s '[.[] | select(.chain_type=="recon_exploit_exfil")][0].source_ip')"
check "chain has 3 stages" "true" "$(echo "$CHAIN" | jq -s '[.[] | select(.chain_type=="recon_exploit_exfil")][0].stages | length == 3')"
cat > /tmp/chain_credential.log <<'LOGEOF'
{"timestamp":"2024-01-15T12:00:00Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"a","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:00:10Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"b","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:00:20Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"c","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:00:30Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"d","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:00:40Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.1","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"e","severity":"medium","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:02:00Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.2","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"svc","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:02:20Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.2","dest_port":22,"protocol":"TCP","action":"ALLOW","event_type":"auth_success","user":"svc","severity":"critical","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:03:00Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.3","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"svc","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:03:20Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.3","dest_port":22,"protocol":"TCP","action":"ALLOW","event_type":"auth_success","user":"svc","severity":"critical","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:04:00Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.4","dest_port":22,"protocol":"TCP","action":"DENY","event_type":"auth_failure","user":"svc","severity":"high","payload_size":10,"metadata":{}}
{"timestamp":"2024-01-15T12:04:20Z","source_ip":"10.8.0.1","dest_ip":"172.16.8.4","dest_port":22,"protocol":"TCP","action":"ALLOW","event_type":"auth_success","user":"svc","severity":"critical","payload_size":10,"metadata":{}}
LOGEOF
CRED=$(./secsentinel analyze --chain < /tmp/chain_credential.log)
check "credential_lateral chain detected" "1" "$(echo "$CRED" | jq -s '[.[] | select(.chain_type=="credential_lateral")] | length')"
check "credential_lateral has 2 stages" "true" "$(echo "$CRED" | jq -s '[.[] | select(.chain_type=="credential_lateral")][0].stages | length == 2')"

cat > /tmp/port_response.tpl <<'TPL'
port_scan: iptables -A INPUT -s {source_ip} -d {dest_ip} -j DROP
TPL
check "respond has port_scan response" "yes" "$(echo "$MORE" | ./secsentinel respond --template /tmp/port_response.tpl | grep -q 'iptables -A INPUT -s 10.0.0.10 -d 172.16.1.5 -j DROP' && echo yes || echo no)"

echo ""
echo "=== Enrich Test 1: Basic IPv4 and user match ==="
cat > /tmp/ioc_basic.json <<'IOCEOF'
[
  {"id":"IOC-001","indicator":"10.0.0.5","indicator_type":"ipv4","threat_actor":"APT-29","confidence":0.90,"tags":["apt"],"severity":"critical","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24},
  {"id":"IOC-004","indicator":"root","indicator_type":"user","threat_actor":"CredentialCrew","confidence":0.80,"tags":["phishing"],"severity":"high","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24}
]
IOCEOF
RESULT=$(echo "$BF" | ./secsentinel enrich --ioc /tmp/ioc_basic.json --reference-time "2024-01-15T10:00:00Z")
check_float "enrich BF enriched_risk_score" "325.0" "$(echo "$RESULT" | jq '.enriched_risk_score')"
check_float "enrich BF max_ioc_confidence" "0.90" "$(echo "$RESULT" | jq '.max_ioc_confidence')"
check "enrich BF ioc_severity" '"critical"' "$(echo "$RESULT" | jq '.ioc_severity')"
check "enrich BF threat_actors" '["APT-29","CredentialCrew"]' "$(echo "$RESULT" | jq -c '.threat_actors')"
check "enrich BF ioc_matches count" "2" "$(echo "$RESULT" | jq '.ioc_matches | length')"
check "enrich BF first match IOC-001" '"IOC-001"' "$(echo "$RESULT" | jq '.ioc_matches[0].ioc_id')"
check "enrich BF IOC-001 matched_fields" '["source_ip"]' "$(echo "$RESULT" | jq -c '[.ioc_matches[] | select(.ioc_id=="IOC-001")] | .[0].matched_fields')"
check "enrich BF IOC-004 matched_fields" '["target_users"]' "$(echo "$RESULT" | jq -c '[.ioc_matches[] | select(.ioc_id=="IOC-004")] | .[0].matched_fields')"
check_float "enrich BF original risk_score" "50.0" "$(echo "$RESULT" | jq '.risk_score')"

echo ""
echo "=== Enrich Test 2: CIDR match + port match ==="
PS='{"threat_type":"port_scan","source_ip":"10.0.0.44","dest_ip":"203.0.113.9","ports_scanned":[22,80],"first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:04:00Z","risk_score":30.0}'
cat > /tmp/ioc_ps.json <<'IOCEOF'
[
  {"id":"IOC-002","indicator":"10.0.0.0/24","indicator_type":"ipv4_cidr","threat_actor":"NetGroup","confidence":0.70,"tags":["ransomware"],"severity":"high","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24},
  {"id":"IOC-003","indicator":"22","indicator_type":"port","threat_actor":"ScannerGroup","confidence":0.60,"tags":["scanner"],"severity":"medium","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24}
]
IOCEOF
RESULT=$(echo "$PS" | ./secsentinel enrich --ioc /tmp/ioc_ps.json --reference-time "2024-01-15T10:00:00Z")
check_float "enrich PS enriched_risk_score" "221.0" "$(echo "$RESULT" | jq '.enriched_risk_score')"
check "enrich PS ioc_matches count" "2" "$(echo "$RESULT" | jq '.ioc_matches | length')"
check "enrich PS IOC-002 dedup fields" '["source_ip"]' "$(echo "$RESULT" | jq -c '[.ioc_matches[] | select(.ioc_id=="IOC-002")] | .[0].matched_fields')"
check "enrich PS threat_actors" '["NetGroup","ScannerGroup"]' "$(echo "$RESULT" | jq -c '.threat_actors')"

echo ""
echo "=== Enrich Test 3: No matches ==="
NM='{"threat_type":"brute_force","source_ip":"192.0.2.100","target_users":["nobody"],"first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:01:00Z","risk_score":25.0}'
RESULT=$(echo "$NM" | ./secsentinel enrich --ioc /tmp/ioc_basic.json --reference-time "2024-01-15T10:00:00Z")
check_float "enrich NM enriched_risk_score" "25.0" "$(echo "$RESULT" | jq '.enriched_risk_score')"
check_float "enrich NM max_ioc_confidence" "0.0" "$(echo "$RESULT" | jq '.max_ioc_confidence')"
check "enrich NM ioc_severity" '"none"' "$(echo "$RESULT" | jq '.ioc_severity')"
check "enrich NM ioc_matches empty" "0" "$(echo "$RESULT" | jq '.ioc_matches | length')"

echo ""
echo "=== Enrich Test 4: TTL expiry ==="
cat > /tmp/ioc_expired.json <<'IOCEOF'
[
  {"id":"IOC-OLD","indicator":"10.0.0.5","indicator_type":"ipv4","threat_actor":"OldGroup","confidence":0.99,"tags":["apt"],"severity":"critical","last_updated":"2024-01-14T00:00:00Z","ttl_hours":1}
]
IOCEOF
RESULT=$(echo "$BF" | ./secsentinel enrich --ioc /tmp/ioc_expired.json --reference-time "2024-01-15T10:00:00Z")
check_float "enrich TTL expired" "50.0" "$(echo "$RESULT" | jq '.enriched_risk_score')"
check "enrich TTL no matches" "0" "$(echo "$RESULT" | jq '.ioc_matches | length')"

echo ""
echo "=== Enrich Test 5: Confidence filter ==="
cat > /tmp/ioc_minconf.json <<'IOCEOF'
[
  {"id":"IOC-LOW","indicator":"10.0.0.5","indicator_type":"ipv4","threat_actor":"LowGroup","confidence":0.40,"tags":["scanner"],"severity":"low","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24},
  {"id":"IOC-001","indicator":"root","indicator_type":"user","threat_actor":"HighGroup","confidence":0.90,"tags":["apt"],"severity":"critical","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24}
]
IOCEOF
RESULT=$(echo "$BF" | ./secsentinel enrich --ioc /tmp/ioc_minconf.json --reference-time "2024-01-15T10:00:00Z" --min-confidence 0.50)
check "enrich minconf count" "1" "$(echo "$RESULT" | jq '.ioc_matches | length')"
check "enrich minconf only IOC-001" '"IOC-001"' "$(echo "$RESULT" | jq '.ioc_matches[0].ioc_id')"
check_float "enrich minconf score" "226.0" "$(echo "$RESULT" | jq '.enriched_risk_score')"

echo ""
echo "=== Enrich Test 6: IOC dedup (multiple field match) ==="
LM='{"threat_type":"lateral_movement","source_ip":"10.0.0.5","compromised_hosts":["10.0.0.6","10.0.0.7"],"first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:05:00Z","risk_score":120.0}'
cat > /tmp/ioc_dedup.json <<'IOCEOF'
[
  {"id":"IOC-NET","indicator":"10.0.0.0/24","indicator_type":"ipv4_cidr","threat_actor":"NetGroup","confidence":0.80,"tags":["botnet"],"severity":"high","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24}
]
IOCEOF
RESULT=$(echo "$LM" | ./secsentinel enrich --ioc /tmp/ioc_dedup.json --reference-time "2024-01-15T10:00:00Z")
check "enrich dedup count" "1" "$(echo "$RESULT" | jq '.ioc_matches | length')"
check "enrich dedup fields count" "2" "$(echo "$RESULT" | jq '.ioc_matches[0].matched_fields | length')"
check "enrich dedup has source_ip" "true" "$(echo "$RESULT" | jq '.ioc_matches[0].matched_fields | index("source_ip") != null')"
check "enrich dedup has compromised_hosts" "true" "$(echo "$RESULT" | jq '.ioc_matches[0].matched_fields | index("compromised_hosts") != null')"
check_float "enrich dedup score" "286.0" "$(echo "$RESULT" | jq '.enriched_risk_score')"

echo ""
echo "=== Enrich Test 7: Output ordering ==="
ORDER_INPUT=$(printf '%s\n%s\n' "$NM" "$BF")
RESULT=$(echo "$ORDER_INPUT" | ./secsentinel enrich --ioc /tmp/ioc_basic.json --reference-time "2024-01-15T10:00:00Z")
check "enrich order first is highest score" '"10.0.0.5"' "$(echo "$RESULT" | head -1 | jq '.source_ip')"

echo ""
echo "=== Enrich Test 8: --reference-time ==="
cat > /tmp/ioc_reftime.json <<'IOCEOF'
[
  {"id":"IOC-RT","indicator":"10.0.0.5","indicator_type":"ipv4","threat_actor":"RefGroup","confidence":0.80,"tags":["apt"],"severity":"critical","last_updated":"2024-01-15T09:30:00Z","ttl_hours":1}
]
IOCEOF
RESULT=$(echo "$BF" | ./secsentinel enrich --ioc /tmp/ioc_reftime.json --reference-time "2024-01-15T10:00:00Z")
check "enrich reftime IOC active" "1" "$(echo "$RESULT" | jq '.ioc_matches | length')"
check_float "enrich reftime score" "188.0" "$(echo "$RESULT" | jq '.enriched_risk_score')"

echo ""
echo "=== Enrich Test 9: privilege_escalation uses timestamp ==="
PE='{"threat_type":"privilege_escalation","source_ip":"203.0.113.10","user":"admin","timestamp":"2024-01-15T10:00:00Z","prior_failures":3,"risk_score":75.0}'
cat > /tmp/ioc_pe.json <<'IOCEOF'
[
  {"id":"IOC-USER","indicator":"admin","indicator_type":"user","threat_actor":"AdminGroup","confidence":0.75,"tags":["phishing"],"severity":"medium","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24}
]
IOCEOF
RESULT=$(echo "$PE" | ./secsentinel enrich --ioc /tmp/ioc_pe.json)
check "enrich PE user match" "1" "$(echo "$RESULT" | jq '.ioc_matches | length')"
check_float "enrich PE score" "171.25" "$(echo "$RESULT" | jq '.enriched_risk_score')"

echo ""
echo "=== Enrich Test 10: Error handling ==="
echo "$BF" | ./secsentinel enrich --ioc /tmp/no_such_ioc.json >/tmp/enrich_missing_file.out 2>/tmp/enrich_missing_file.err
check "enrich missing IOC file exit 1" "1" "$?"
printf '%s\n' 'not-json' | ./secsentinel enrich --ioc /tmp/ioc_basic.json >/tmp/enrich_bad_threat.out 2>/tmp/enrich_bad_threat.err
check "enrich malformed threat exit 2" "2" "$?"
echo "$BF" | ./secsentinel enrich >/tmp/enrich_missing_flag.out 2>/tmp/enrich_missing_flag.err
check "enrich missing --ioc flag exit 1" "1" "$?"
echo 'not-json' > /tmp/ioc_invalid.json
echo "$BF" | ./secsentinel enrich --ioc /tmp/ioc_invalid.json >/tmp/enrich_bad_ioc.out 2>/tmp/enrich_bad_ioc.err
check "enrich invalid IOC JSON exit 2" "2" "$?"

echo ""
echo "=== Enrich Test 11: dest_ips CIDR match ==="
DE='{"threat_type":"data_exfiltration","source_ip":"192.0.2.1","dest_ips":["10.1.0.10"],"first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T11:00:00Z","risk_score":80.0}'
cat > /tmp/ioc_dest.json <<'IOCEOF'
[
  {"id":"IOC-001","indicator":"192.0.2.1","indicator_type":"ipv4","threat_actor":"SourceGroup","confidence":0.70,"tags":["scanner"],"severity":"medium","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24},
  {"id":"IOC-002","indicator":"10.1.0.0/24","indicator_type":"ipv4_cidr","threat_actor":"DestGroup","confidence":0.80,"tags":["apt"],"severity":"critical","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24}
]
IOCEOF
RESULT=$(echo "$DE" | ./secsentinel enrich --ioc /tmp/ioc_dest.json --reference-time "2024-01-15T10:00:00Z")
check "enrich DE IOC-002 matches" "1" "$(echo "$RESULT" | jq '[.ioc_matches[] | select(.ioc_id=="IOC-002")] | length')"
check "enrich DE IOC-002 via dest_ips" '["dest_ips"]' "$(echo "$RESULT" | jq -c '[.ioc_matches[] | select(.ioc_id=="IOC-002")] | .[0].matched_fields')"
check "enrich DE IOC-001 matches" "1" "$(echo "$RESULT" | jq '[.ioc_matches[] | select(.ioc_id=="IOC-001")] | length')"
check_float "enrich DE score" "351.0" "$(echo "$RESULT" | jq '.enriched_risk_score')"

echo ""
echo "=== Enrich Test 12: CIDR specificity resolution ==="
cat > /tmp/ioc_cidr.json <<'IOCEOF'
[
  {"id":"IOC-WIDE","indicator":"10.0.0.0/8","indicator_type":"ipv4_cidr","threat_actor":"WideGroup","confidence":0.95,"tags":["ransomware"],"severity":"high","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24},
  {"id":"IOC-NARROW","indicator":"10.0.0.0/24","indicator_type":"ipv4_cidr","threat_actor":"NarrowGroup","confidence":0.80,"tags":["apt"],"severity":"critical","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24}
]
IOCEOF
RESULT=$(echo "$BF" | ./secsentinel enrich --ioc /tmp/ioc_cidr.json --reference-time "2024-01-15T10:00:00Z")
check "enrich CIDR spec simple count" "1" "$(echo "$RESULT" | jq '.ioc_matches | length')"
check "enrich CIDR spec winner" '"IOC-NARROW"' "$(echo "$RESULT" | jq '.ioc_matches[0].ioc_id')"
check_float "enrich CIDR spec simple score" "230.0" "$(echo "$RESULT" | jq '.enriched_risk_score')"

LM_COMPLEX='{"threat_type":"lateral_movement","source_ip":"10.0.0.50","compromised_hosts":["10.1.0.1","10.0.0.99"],"first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:05:00Z","risk_score":120.0}'
cat > /tmp/ioc_cidr_complex.json <<'IOCEOF'
[
  {"id":"IOC-WIDE","indicator":"10.0.0.0/8","indicator_type":"ipv4_cidr","threat_actor":"WideGroup","confidence":0.70,"tags":["botnet"],"severity":"medium","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24},
  {"id":"IOC-MID","indicator":"10.0.0.0/16","indicator_type":"ipv4_cidr","threat_actor":"MidGroup","confidence":0.90,"tags":["scanner"],"severity":"high","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24},
  {"id":"IOC-NARROW","indicator":"10.0.0.0/24","indicator_type":"ipv4_cidr","threat_actor":"NarrowGroup","confidence":0.80,"tags":["apt"],"severity":"critical","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24}
]
IOCEOF
RESULT=$(echo "$LM_COMPLEX" | ./secsentinel enrich --ioc /tmp/ioc_cidr_complex.json --reference-time "2024-01-15T10:00:00Z")
check "enrich CIDR spec complex count" "2" "$(echo "$RESULT" | jq '.ioc_matches | length')"
check "enrich CIDR spec no IOC-MID" "0" "$(echo "$RESULT" | jq '[.ioc_matches[] | select(.ioc_id=="IOC-MID")] | length')"
check "enrich CIDR spec IOC-WIDE fields" '["compromised_hosts"]' "$(echo "$RESULT" | jq -c '[.ioc_matches[] | select(.ioc_id=="IOC-WIDE")] | .[0].matched_fields')"
check "enrich CIDR spec IOC-NARROW fields" '["compromised_hosts","source_ip"]' "$(echo "$RESULT" | jq -c '[.ioc_matches[] | select(.ioc_id=="IOC-NARROW")] | .[0].matched_fields')"
check_float "enrich CIDR spec complex score" "431.0" "$(echo "$RESULT" | jq '.enriched_risk_score')"

echo ""
echo "=== Enrich Test 13: Freshness tiers ==="
TUSER='{"threat_type":"brute_force","source_ip":"192.0.2.10","target_users":["freshuser"],"first_seen":"2024-01-15T10:00:00Z","last_seen":"2024-01-15T10:01:00Z","risk_score":10.0}'
cat > /tmp/ioc_fresh.json <<'IOCEOF'
[
  {"id":"IOC-F1","indicator":"freshuser","indicator_type":"user","threat_actor":"F1","confidence":0.50,"tags":[],"severity":"low","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24},
  {"id":"IOC-F2","indicator":"freshuser","indicator_type":"user","threat_actor":"F2","confidence":0.80,"tags":[],"severity":"low","last_updated":"2024-01-15T02:00:00Z","ttl_hours":24},
  {"id":"IOC-F3","indicator":"freshuser","indicator_type":"user","threat_actor":"F3","confidence":0.90,"tags":[],"severity":"low","last_updated":"2024-01-14T20:00:00Z","ttl_hours":24},
  {"id":"IOC-F4","indicator":"freshuser","indicator_type":"user","threat_actor":"F4","confidence":1.00,"tags":[],"severity":"low","last_updated":"2024-01-14T14:00:00Z","ttl_hours":24},
  {"id":"IOC-F5","indicator":"freshuser","indicator_type":"user","threat_actor":"F5","confidence":1.00,"tags":[],"severity":"low","last_updated":"2024-01-14T09:00:00Z","ttl_hours":24}
]
IOCEOF
RESULT=$(echo "$TUSER" | ./secsentinel enrich --ioc /tmp/ioc_fresh.json --reference-time "2024-01-15T10:00:00Z")
check "enrich freshness count" "4" "$(echo "$RESULT" | jq '.ioc_matches | length')"
check_float "enrich freshness score" "65.76" "$(echo "$RESULT" | jq '.enriched_risk_score')"
check "enrich freshness first match" '"IOC-F2"' "$(echo "$RESULT" | jq '.ioc_matches[0].ioc_id')"
check "enrich freshness last match" '"IOC-F4"' "$(echo "$RESULT" | jq '.ioc_matches[-1].ioc_id')"

RESULT=$(echo "$TUSER" | ./secsentinel enrich --ioc /tmp/ioc_fresh.json --reference-time "2024-01-15T10:00:00Z" --min-confidence 0.65)
check "enrich freshness minconf count" "1" "$(echo "$RESULT" | jq '.ioc_matches | length')"
check_float "enrich freshness minconf score" "20.76" "$(echo "$RESULT" | jq '.enriched_risk_score')"
check "enrich freshness minconf no F3" "0" "$(echo "$RESULT" | jq '[.ioc_matches[] | select(.ioc_id=="IOC-F3")] | length')"

echo ""
echo "=== Enrich Test 14: Field confidence adjustment ==="
cat > /tmp/ioc_fieldadj.json <<'IOCEOF'
[
  {"id":"IOC-S1","indicator":"10.0.0.5","indicator_type":"ipv4","threat_actor":"SourceActor","confidence":0.70,"tags":[],"severity":"low","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24},
  {"id":"IOC-U1","indicator":"root","indicator_type":"user","threat_actor":"UserActor","confidence":0.80,"tags":[],"severity":"low","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24}
]
IOCEOF
RESULT=$(echo "$BF" | ./secsentinel enrich --ioc /tmp/ioc_fieldadj.json --reference-time "2024-01-15T10:00:00Z")
check "enrich fieldadj count" "2" "$(echo "$RESULT" | jq '.ioc_matches | length')"
check "enrich fieldadj first is IOC-S1" '"IOC-S1"' "$(echo "$RESULT" | jq '.ioc_matches[0].ioc_id')"
check_float "enrich fieldadj max_conf" "0.70" "$(echo "$RESULT" | jq '.max_ioc_confidence')"
check_float "enrich fieldadj raw conf preserved" "0.80" "$(echo "$RESULT" | jq '.ioc_matches[] | select(.ioc_id=="IOC-U1") | .confidence')"
check_float "enrich fieldadj score" "135.0" "$(echo "$RESULT" | jq '.enriched_risk_score')"

echo ""
echo "=== Enrich Test 15: Recency-weighted tag bonus ==="
cat > /tmp/ioc_tags.json <<'IOCEOF'
[
  {"id":"IOC-T1","indicator":"10.0.0.5","indicator_type":"ipv4","threat_actor":"TagA","confidence":0.50,"tags":["apt"],"severity":"low","last_updated":"2024-01-15T09:00:00Z","ttl_hours":24},
  {"id":"IOC-T2","indicator":"root","indicator_type":"user","threat_actor":"TagB","confidence":0.50,"tags":["apt","botnet"],"severity":"low","last_updated":"2024-01-14T20:00:00Z","ttl_hours":24}
]
IOCEOF
RESULT=$(echo "$BF" | ./secsentinel enrich --ioc /tmp/ioc_tags.json --reference-time "2024-01-15T10:00:00Z")
check "enrich recency tags count" "2" "$(echo "$RESULT" | jq '.ioc_matches | length')"
check_float "enrich recency tags score" "260.0" "$(echo "$RESULT" | jq '.enriched_risk_score')"
check "enrich recency tags actors" '["TagA","TagB"]' "$(echo "$RESULT" | jq -c '.threat_actors')"

finish
