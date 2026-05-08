Build a security log analysis and automated threat-response CLI tool called `secsentinel` in Go. The tool processes structured security event logs and performs multi-layered threat detection with correlated attack chain analysis, configurable rule evaluation, alert management, and automated response script generation.

Each input log line is a JSON object with these fields:

- `timestamp`: ISO 8601 string (e.g. `"2024-01-15T08:30:00Z"`)
- `source_ip`: IPv4 address string
- `dest_ip`: IPv4 address string
- `dest_port`: integer
- `protocol`: string, one of `"TCP"`, `"UDP"`, `"ICMP"`
- `action`: string, one of `"ALLOW"`, `"DENY"`, `"DROP"`
- `event_type`: string, one of `"auth_failure"`, `"auth_success"`, `"port_scan"`, `"connection"`, `"dns_query"`, `"file_access"`
- `user`: string (may be empty `""` for non-auth events)
- `severity`: string, one of `"low"`, `"medium"`, `"high"`, `"critical"`
- `payload_size`: integer (bytes)
- `metadata`: JSON object with arbitrary key-value string pairs (always present, may be empty `{}`)

Severity ordering: low < medium < high < critical (numerically 1 < 2 < 3 < 4).

The tool must support the following subcommands:

---

### `secsentinel analyze`

Detect threats using these rules and output one JSON object per detected threat to stdout:

1. **Brute Force**: 5 or more `auth_failure` events from the same `source_ip` within any 60-second sliding window. Threat output: `{"threat_type": "brute_force", "source_ip": "<ip>", "count": <N>, "first_seen": "<ts>", "last_seen": "<ts>", "target_users": ["<user1>", ...], "risk_score": <float>}`. `target_users` is a sorted unique list. `count` is the number of auth_failure events in the first triggering window. Risk score = `count * 10.0` if more than 3 distinct users targeted, else `count * 5.0`.

2. **Port Scan**: A single `source_ip` sends connection or port_scan events to 10 or more distinct `dest_port` values on the same `dest_ip` within any 300-second sliding window. Threat output: `{"threat_type": "port_scan", "source_ip": "<ip>", "dest_ip": "<ip>", "ports_scanned": [<p1>, ...], "first_seen": "<ts>", "last_seen": "<ts>", "risk_score": <float>}`. `ports_scanned` is sorted. Risk score = `number_of_ports * 3.0` plus `20.0` if any of ports 22, 3389, 445, 1433, 3306, 5432 are in the scanned set (sensitive ports bonus).

3. **Data Exfiltration**: Total `payload_size` from a single `source_ip` exceeds 100 MB (104857600 bytes) within any 3600-second sliding window, where the events have action `"ALLOW"`. Threat output: `{"threat_type": "data_exfiltration", "source_ip": "<ip>", "total_bytes": <N>, "first_seen": "<ts>", "last_seen": "<ts>", "dest_ips": ["<ip1>", ...], "risk_score": <float>}`. `dest_ips` is sorted. Risk score = `(total_bytes / 1048576.0) * 0.5` (bytes to MB then multiply by 0.5).

4. **Privilege Escalation**: An `auth_success` event where `metadata` contains key `"privilege_change"` with value `"elevated"`, and that same `user` had at least one `auth_failure` in the preceding 300 seconds. Threat output: `{"threat_type": "privilege_escalation", "user": "<user>", "source_ip": "<ip>", "timestamp": "<ts>", "prior_failures": <N>, "risk_score": <float>}`. Risk score = `prior_failures * 25.0`.

5. **Lateral Movement**: A single `source_ip` makes `auth_success` connections to 3 or more distinct `dest_ip` values within any 600-second sliding window, where for each dest_ip there is at least one preceding `auth_failure` from the same source_ip to that same dest_ip within the past 300 seconds. Threat output: `{"threat_type": "lateral_movement", "source_ip": "<ip>", "compromised_hosts": ["<ip1>", ...], "first_seen": "<ts>", "last_seen": "<ts>", "risk_score": <float>}`. `compromised_hosts` is sorted. Risk score = `number_of_compromised_hosts * 40.0`.

6. **DNS Tunneling**: A single `source_ip` generates 50 or more `dns_query` events within any 60-second sliding window where the average `payload_size` of those queries exceeds 512 bytes. Threat output: `{"threat_type": "dns_tunneling", "source_ip": "<ip>", "query_count": <N>, "avg_payload": <float>, "first_seen": "<ts>", "last_seen": "<ts>", "risk_score": <float>}`. `avg_payload` is rounded to 2 decimal places. Risk score = `(avg_payload / 512.0) * query_count * 0.5`.

**Threat output ordering**: Output threats sorted by `risk_score` descending. If two threats have identical risk scores (compared as float64), sort by `first_seen` ascending. If still tied, sort by `threat_type` alphabetically.

**Deduplication**: Each unique threat is detected at most once per source_ip (or per source_ip+dest_ip for port_scan, per user for privilege_escalation). The first triggering window defines the threat. All events within that window contribute to the threat's output fields (counts, port lists, byte totals), not just the minimum number needed to trigger.

---

### `secsentinel analyze --chain`

When `--chain` is provided, after individual threat detection, perform **attack chain correlation**. An attack chain is a sequence of threats from the same `source_ip` that occur in temporal order and form one of these patterns:

- `"recon_exploit_exfil"`: port_scan followed by (brute_force or privilege_escalation) followed by data_exfiltration, each subsequent threat's `first_seen` is after the previous threat's `first_seen`.
- `"credential_lateral"`: brute_force followed by lateral_movement, lateral_movement's `first_seen` is after brute_force's `first_seen`.

For each detected chain, output an additional JSON line after all individual threats:
```json
{"chain_type": "recon_exploit_exfil", "source_ip": "<ip>", "stages": ["<threat_type1>", "<threat_type2>", ...], "total_risk_score": <float>, "first_seen": "<ts>", "last_seen": "<ts>"}
```
`total_risk_score` is the sum of risk_scores of all threats in the chain. `first_seen` is the earliest first_seen among chain threats, `last_seen` is the latest last_seen. Chain lines are output after all individual threat lines, sorted by `total_risk_score` descending, then `first_seen` ascending.

---

### `secsentinel summarize [--format text|json]`

Default format is `json`. Read all logs from stdin and output a summary.

**JSON format** (single JSON object to stdout):
```json
{
  "total_events": <N>,
  "time_range": {"start": "<ts>", "end": "<ts>"},
  "by_severity": {"low": <N>, "medium": <N>, "high": <N>, "critical": <N>},
  "by_action": {"ALLOW": <N>, "DENY": <N>, "DROP": <N>},
  "by_event_type": {"auth_failure": <N>, ...},
  "top_source_ips": [{"ip": "<ip>", "count": <N>, "threat_score": <float>}, ...],
  "top_dest_ports": [{"port": <N>, "count": <N>}, ...],
  "unique_source_ips": <N>,
  "unique_dest_ips": <N>,
  "severity_trend": [{"window_start": "<ts>", "window_end": "<ts>", "avg_severity": <float>}, ...]
}
```

- `by_severity`, `by_action`, `by_event_type`: only include keys with non-zero counts.
- `top_source_ips`: top 10, sorted by count descending then IP ascending. `threat_score` = sum of severity numeric values (low=1, medium=2, high=3, critical=4) for all events from that IP.
- `top_dest_ports`: top 10, sorted by count descending then port ascending.
- `severity_trend`: divide the time range into 1-hour windows (3600 seconds). Each window's `avg_severity` is the average numeric severity of events in that window, rounded to 2 decimal places. Windows with no events are omitted. `window_start` is the start of the window (aligned to the first event's timestamp as epoch 0), `window_end` is `window_start + 3600s`.

**Text format** (`--format text`): Output a human-readable report to stdout with these sections:
```
=== Security Log Summary ===
Total Events: <N>
Time Range: <start> to <end>
Unique Source IPs: <N>
Unique Dest IPs: <N>

--- Severity Distribution ---
  critical: <N> (<pct>%)
  high:     <N> (<pct>%)
  medium:   <N> (<pct>%)
  low:      <N> (<pct>%)

--- Top Source IPs ---
  1. <ip> - <count> events (threat score: <score>)
  2. <ip> - <count> events (threat score: <score>)
  ...

--- Action Distribution ---
  ALLOW: <N>
  DENY:  <N>
  DROP:  <N>
```

Percentages are rounded to 1 decimal place. Only show severity levels with non-zero counts. Show up to 10 source IPs. Action counts show all three categories even if zero.

---

### `secsentinel filter --severity <level> [--action <action>] [--event-type <type>] [--source-ip <ip>] [--dest-ip <ip>] [--since <timestamp>] [--until <timestamp>] [--port <port>] [--user <user>] [--has-metadata <key>]`

Filter log lines from stdin and output matching lines (original JSON) to stdout. All filters are AND-combined.

- `--severity`: required; includes events with severity >= the given level.
- `--action`, `--event-type`, `--source-ip`, `--dest-ip`, `--user`: optional exact-match filters.
- `--since`, `--until`: optional timestamp range (inclusive both ends).
- `--port`: optional, matches `dest_port`.
- `--has-metadata <key>`: optional, includes only events whose `metadata` contains the given key (any value).

Output in input order.

---

### `secsentinel respond --template <path>`

Read threats from stdin (output of `secsentinel analyze`) and a response template file, then generate executable response scripts to stdout.

The template file contains lines of the form:
```
<threat_type>: <action_template>
```

Where `<action_template>` can contain placeholders: `{source_ip}`, `{dest_ip}`, `{user}`, `{ports}`, `{timestamp}`.

For each input threat, look up its `threat_type` in the template, substitute placeholders, and output the resulting command. If a threat type has no matching template line, skip it.

Output format: one line per generated command, prefixed with `# Response for <threat_type> from <source_ip> (risk: <risk_score>)` followed by the command on the next line. Sort by risk_score descending, then threat_type alphabetically.

Example template:
```
brute_force: iptables -A INPUT -s {source_ip} -j DROP
port_scan: iptables -A INPUT -s {source_ip} -d {dest_ip} -j DROP
data_exfiltration: tc qdisc add dev eth0 root handle 1: htb && tc class add dev eth0 parent 1: classid 1:1 htb rate 1mbit
```

For `{ports}`, join the `ports_scanned` list with commas. For `{user}`, use the `user` field. If a placeholder references a field not present in the threat (e.g., `{dest_ip}` for brute_force), replace with `"N/A"`.

---

### Exit codes

- `0`: success
- `1`: invalid subcommand, missing required flags, or template file not found
- `2`: malformed input (invalid JSON line)

On malformed input, print error to stderr, exit 2. Process all valid lines before the malformed one normally.

### Build

Buildable with `go build -o secsentinel .` from `/app/`.
