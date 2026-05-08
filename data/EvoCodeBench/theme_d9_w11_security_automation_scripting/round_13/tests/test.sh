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

echo "=== Test 1: Uniform Distribution ==="
# 5 events: enriched_risk_score=[50,150,250,350,450]
# Default buckets: 5, [0,500], width=100
# Buckets: [1,1,1,1,1], each 20%
# Stats: min=50, max=450, mean=250, median=250, p90=410, p95=430, stddev=141.4214
INPUT=$(printf '%s\n' \
  '{"enriched_risk_score":50.0}' \
  '{"enriched_risk_score":150.0}' \
  '{"enriched_risk_score":250.0}' \
  '{"enriched_risk_score":350.0}' \
  '{"enriched_risk_score":450.0}')
RESULT=$(echo "$INPUT" | ./secsentinel histogram)
check "t1 event_count" "5" "$(echo "$RESULT" | jq '.event_count')"
check_float "t1 bucket_width" "100.0" "$(echo "$RESULT" | jq '.bucket_width')" "0.001"
check "t1 bucket0_count" "1" "$(echo "$RESULT" | jq '.buckets[0].count')"
check "t1 bucket4_count" "1" "$(echo "$RESULT" | jq '.buckets[4].count')"
check_float "t1 bucket0_pct" "20.0" "$(echo "$RESULT" | jq '.buckets[0].percentage')" "0.001"
check_float "t1 bucket0_start" "0.0" "$(echo "$RESULT" | jq '.buckets[0].range_start')" "0.001"
check_float "t1 bucket0_end" "100.0" "$(echo "$RESULT" | jq '.buckets[0].range_end')" "0.001"
check_float "t1 bucket4_start" "400.0" "$(echo "$RESULT" | jq '.buckets[4].range_start')" "0.001"
check_float "t1 bucket4_end" "500.0" "$(echo "$RESULT" | jq '.buckets[4].range_end')" "0.001"
check_float "t1 min" "50.0" "$(echo "$RESULT" | jq '.statistics.min')" "0.001"
check_float "t1 max" "450.0" "$(echo "$RESULT" | jq '.statistics.max')" "0.001"
check_float "t1 mean" "250.0" "$(echo "$RESULT" | jq '.statistics.mean')" "0.001"
check_float "t1 median" "250.0" "$(echo "$RESULT" | jq '.statistics.median')" "0.001"
check_float "t1 p90" "410.0" "$(echo "$RESULT" | jq '.statistics.p90')" "0.001"
check_float "t1 p95" "430.0" "$(echo "$RESULT" | jq '.statistics.p95')" "0.001"
check_float "t1 stddev" "141.4214" "$(echo "$RESULT" | jq '.statistics.stddev')" "0.01"

echo ""
echo "=== Test 2: Boundary Values and Overflow ==="
# 5 events: [0, 100, 250, 500, 600]
# 0 -> bucket 0 [0,100), 100 -> bucket 1 [100,200), 250 -> bucket 2 [200,300)
# 500 -> last bucket [400,500], 600 -> last bucket (overflow)
# Buckets: [1,1,1,0,2]
INPUT=$(printf '%s\n' \
  '{"enriched_risk_score":0.0}' \
  '{"enriched_risk_score":100.0}' \
  '{"enriched_risk_score":250.0}' \
  '{"enriched_risk_score":500.0}' \
  '{"enriched_risk_score":600.0}')
RESULT=$(echo "$INPUT" | ./secsentinel histogram)
check "t2 bucket0_count" "1" "$(echo "$RESULT" | jq '.buckets[0].count')"
check "t2 bucket1_count" "1" "$(echo "$RESULT" | jq '.buckets[1].count')"
check "t2 bucket2_count" "1" "$(echo "$RESULT" | jq '.buckets[2].count')"
check "t2 bucket3_count" "0" "$(echo "$RESULT" | jq '.buckets[3].count')"
check "t2 bucket4_count" "2" "$(echo "$RESULT" | jq '.buckets[4].count')"
check_float "t2 bucket4_pct" "40.0" "$(echo "$RESULT" | jq '.buckets[4].percentage')" "0.001"
check_float "t2 min" "0.0" "$(echo "$RESULT" | jq '.statistics.min')" "0.001"
check_float "t2 max" "600.0" "$(echo "$RESULT" | jq '.statistics.max')" "0.001"
check_float "t2 mean" "290.0" "$(echo "$RESULT" | jq '.statistics.mean')" "0.001"
check_float "t2 median" "250.0" "$(echo "$RESULT" | jq '.statistics.median')" "0.001"
check_float "t2 p90" "560.0" "$(echo "$RESULT" | jq '.statistics.p90')" "0.01"
check_float "t2 p95" "580.0" "$(echo "$RESULT" | jq '.statistics.p95')" "0.01"

echo ""
echo "=== Test 3: Custom Parameters ==="
# 5 events: [10,30,50,70,90], --buckets 5 --min 0 --max 100, width=20
# Buckets: [1,1,1,1,1]
# Stats: min=10, max=90, mean=50, median=50, p90=82, p95=86, stddev=28.2843
INPUT=$(printf '%s\n' \
  '{"enriched_risk_score":10.0}' \
  '{"enriched_risk_score":30.0}' \
  '{"enriched_risk_score":50.0}' \
  '{"enriched_risk_score":70.0}' \
  '{"enriched_risk_score":90.0}')
RESULT=$(echo "$INPUT" | ./secsentinel histogram --buckets 5 --min 0 --max 100)
check_float "t3 bucket_width" "20.0" "$(echo "$RESULT" | jq '.bucket_width')" "0.001"
check "t3 bucket0_count" "1" "$(echo "$RESULT" | jq '.buckets[0].count')"
check "t3 bucket4_count" "1" "$(echo "$RESULT" | jq '.buckets[4].count')"
check_float "t3 bucket2_start" "40.0" "$(echo "$RESULT" | jq '.buckets[2].range_start')" "0.001"
check_float "t3 bucket2_end" "60.0" "$(echo "$RESULT" | jq '.buckets[2].range_end')" "0.001"
check_float "t3 mean" "50.0" "$(echo "$RESULT" | jq '.statistics.mean')" "0.001"
check_float "t3 median" "50.0" "$(echo "$RESULT" | jq '.statistics.median')" "0.001"
check_float "t3 p90" "82.0" "$(echo "$RESULT" | jq '.statistics.p90')" "0.001"
check_float "t3 p95" "86.0" "$(echo "$RESULT" | jq '.statistics.p95')" "0.001"
check_float "t3 stddev" "28.2843" "$(echo "$RESULT" | jq '.statistics.stddev')" "0.01"

echo ""
echo "=== Test 4: Single Event ==="
# 1 event: [300], all percentiles=300, stddev=0
INPUT='{"enriched_risk_score":300.0}'
RESULT=$(echo "$INPUT" | ./secsentinel histogram)
check "t4 event_count" "1" "$(echo "$RESULT" | jq '.event_count')"
check "t4 bucket3_count" "1" "$(echo "$RESULT" | jq '.buckets[3].count')"
check_float "t4 bucket3_pct" "100.0" "$(echo "$RESULT" | jq '.buckets[3].percentage')" "0.001"
check_float "t4 min" "300.0" "$(echo "$RESULT" | jq '.statistics.min')" "0.001"
check_float "t4 max" "300.0" "$(echo "$RESULT" | jq '.statistics.max')" "0.001"
check_float "t4 mean" "300.0" "$(echo "$RESULT" | jq '.statistics.mean')" "0.001"
check_float "t4 median" "300.0" "$(echo "$RESULT" | jq '.statistics.median')" "0.001"
check_float "t4 p90" "300.0" "$(echo "$RESULT" | jq '.statistics.p90')" "0.001"
check_float "t4 p95" "300.0" "$(echo "$RESULT" | jq '.statistics.p95')" "0.001"
check_float "t4 stddev" "0.0" "$(echo "$RESULT" | jq '.statistics.stddev')" "0.001"

echo ""
echo "=== Test 5: Concentrated Distribution ==="
# 4 events: [210,220,230,240] all in bucket 2 [200,300)
# median: rank=1.5, 220+0.5*10=225
# p90: rank=2.7, 230+0.7*10=237
# p95: rank=2.85, 230+0.85*10=238.5
# stddev: mean=225, sqrt(125)=11.1803
INPUT=$(printf '%s\n' \
  '{"enriched_risk_score":210.0}' \
  '{"enriched_risk_score":220.0}' \
  '{"enriched_risk_score":230.0}' \
  '{"enriched_risk_score":240.0}')
RESULT=$(echo "$INPUT" | ./secsentinel histogram)
check "t5 bucket2_count" "4" "$(echo "$RESULT" | jq '.buckets[2].count')"
check_float "t5 bucket2_pct" "100.0" "$(echo "$RESULT" | jq '.buckets[2].percentage')" "0.001"
check "t5 bucket0_count" "0" "$(echo "$RESULT" | jq '.buckets[0].count')"
check_float "t5 mean" "225.0" "$(echo "$RESULT" | jq '.statistics.mean')" "0.001"
check_float "t5 median" "225.0" "$(echo "$RESULT" | jq '.statistics.median')" "0.001"
check_float "t5 p90" "237.0" "$(echo "$RESULT" | jq '.statistics.p90')" "0.01"
check_float "t5 p95" "238.5" "$(echo "$RESULT" | jq '.statistics.p95')" "0.01"
check_float "t5 stddev" "11.1803" "$(echo "$RESULT" | jq '.statistics.stddev')" "0.01"

echo ""
echo "=== Test 5b: Underflow Goes To First Bucket ==="
# -50 is below min=0, so it must fall into bucket 0.
INPUT=$(printf '%s\n' \
  '{"enriched_risk_score":-50.0}' \
  '{"enriched_risk_score":50.0}' \
  '{"enriched_risk_score":150.0}')
RESULT=$(echo "$INPUT" | ./secsentinel histogram)
check "t5b bucket0_count" "2" "$(echo "$RESULT" | jq '.buckets[0].count')"
check "t5b bucket1_count" "1" "$(echo "$RESULT" | jq '.buckets[1].count')"
check_float "t5b min" "-50.0" "$(echo "$RESULT" | jq '.statistics.min')" "0.001"
check_float "t5b max" "150.0" "$(echo "$RESULT" | jq '.statistics.max')" "0.001"

echo ""
echo "=== Test 5c: Exact Internal Boundaries Go To Right Bucket ==="
# 200 should fall into [200,300), 300 should fall into [300,400)
INPUT=$(printf '%s\n' \
  '{"enriched_risk_score":200.0}' \
  '{"enriched_risk_score":300.0}' \
  '{"enriched_risk_score":400.0}')
RESULT=$(echo "$INPUT" | ./secsentinel histogram)
check "t5c bucket2_count" "1" "$(echo "$RESULT" | jq '.buckets[2].count')"
check "t5c bucket3_count" "1" "$(echo "$RESULT" | jq '.buckets[3].count')"
check "t5c bucket4_count" "1" "$(echo "$RESULT" | jq '.buckets[4].count')"

echo ""
echo "=== Test 5d: Only enriched_risk_score Field Matters ==="
INPUT=$(printf '%s\n' \
  '{"enriched_risk_score":100.0,"source_ip":"10.0.0.1","threat_type":"brute_force","nested":{"x":1}}' \
  '{"enriched_risk_score":300.0,"source_ip":"10.0.0.2","threat_type":"port_scan","extra":["a","b"]}')
RESULT=$(echo "$INPUT" | ./secsentinel histogram)
check "t5d event_count" "2" "$(echo "$RESULT" | jq '.event_count')"
check "t5d bucket1_count" "1" "$(echo "$RESULT" | jq '.buckets[1].count')"
check "t5d bucket3_count" "1" "$(echo "$RESULT" | jq '.buckets[3].count')"
check_float "t5d mean" "200.0" "$(echo "$RESULT" | jq '.statistics.mean')" "0.001"

echo ""
echo "=== Test 6: Error Handling ==="
# Empty input
printf '' | ./secsentinel histogram >/dev/null 2>&1
check "t6 empty" "1" "$?"
# Malformed JSON
echo 'not json' | ./secsentinel histogram >/dev/null 2>&1
check "t6 bad_json" "2" "$?"
# Buckets < 2
echo '{"enriched_risk_score":100}' | ./secsentinel histogram --buckets 1 >/dev/null 2>&1
check "t6 bad_buckets" "1" "$?"
# min >= max
echo '{"enriched_risk_score":100}' | ./secsentinel histogram --min 500 --max 100 >/dev/null 2>&1
check "t6 bad_range" "1" "$?"

echo ""
echo "=== Test 7: Regression - forecast still works ==="
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":200.0,"total_threats":5}' \
  '{"global_mean_risk":300.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel forecast --steps 1)
check_float "t7 slope" "100.0" "$(echo "$RESULT" | jq '.metrics.global_mean_risk.slope')" "0.001"
check "t7 alert" '"critical"' "$(echo "$RESULT" | jq '.alert_level')"

echo ""
echo "=== Test 8: Regression - anomaly still works ==="
INPUT=$(printf '%s\n' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":100.0,"total_threats":5}' \
  '{"global_mean_risk":500.0,"total_threats":5}')
RESULT=$(echo "$INPUT" | ./secsentinel anomaly)
check "t8 index" "3" "$(echo "$RESULT" | jq '.index')"
check "t8 severity" '"extreme"' "$(echo "$RESULT" | jq '.severity')"

echo ""
echo "=== Test 9: Regression - prioritize still works ==="
RP='{"threat_type":"brute_force","source_ip":"10.0.0.1","first_seen":"2024-01-15T08:00:00Z","last_seen":"2024-01-15T08:10:00Z","risk_score":50,"enriched_risk_score":200.0,"threat_actors":["APT-29"],"ioc_severity":"high","max_ioc_confidence":0.8,"ioc_matches":[]}'
RESULT=$(echo "$RP" | ./secsentinel prioritize --reference-time "2024-01-15T08:00:00Z")
check "t9 has_score" "true" "$(echo "$RESULT" | jq 'has("priority_score")')"

echo ""
echo "=== RESULTS ==="
echo "Passed: $PASS / $TOTAL"
echo "Failed: $FAIL / $TOTAL"
mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then echo "1.0" > /logs/verifier/reward.txt; else echo "0.0" > /logs/verifier/reward.txt; fi
