#!/bin/bash
set -e

cd /app

# ============================================================
# Round 4 Solution: Per-Service Connection Limit Mode +
#                    Endpoint Warm-up Period
# This script patches the Round 3 code already present in /app/
# ============================================================

# ---- 1. Add ConnectionLimitMode to config struct ----

python3 -c "
import re
content = open('internal/config/config.go').read()

# Use regex to find MaxConnectionsPerEndpoint line regardless of spacing
pattern = re.compile(r'(MaxConnectionsPerEndpoint\s+int\s+\x60toml:\"max_connections_per_endpoint\"\x60)')
m = pattern.search(content)
if m:
    content = content[:m.end()] + '\n\tConnectionLimitMode       string \x60toml:\"connection_limit_mode\"\x60' + content[m.end():]

open('internal/config/config.go', 'w').write(content)
"

# ---- 2. Add WarmupDurationMs per-endpoint config ----

python3 -c "
import re
content = open('internal/config/config.go').read()

# Find the closing brace of the Endpoint struct and add WarmupDurationMs before it
# The Endpoint struct may have various fields; we add before the closing '}'
# Find the last field in Endpoint struct and add after it
pattern = re.compile(r'(type Endpoint struct \{[^}]*?)(HealthCmd\s+string\s+\x60[^}]*?\x60)')
m = pattern.search(content)
if m:
    # Add WarmupDurationMs after HealthCmd line
    content = content[:m.end()] + '\n\tWarmupDurationMs int    \x60toml:\"warmup_duration_ms\"\x60' + content[m.end():]
else:
    # Fallback: find any line right before the closing } of Endpoint struct
    pattern2 = re.compile(r'(type Endpoint struct \{)(.*?)(^\})', re.MULTILINE | re.DOTALL)
    m2 = pattern2.search(content)
    if m2:
        end_brace = m2.start(3)
        content = content[:end_brace] + '\tWarmupDurationMs int    \x60toml:\"warmup_duration_ms\"\x60\n' + content[end_brace:]

open('internal/config/config.go', 'w').write(content)
"

# ---- 3. Add ConnectionLimitMode and warm-up fields to health structs ----

python3 -c "
content = open('internal/health/health.go').read()

# Add ConnectionLimitMode to ServiceHealth
old = '''	// Idle timeout
	IdleTimeoutMs             int'''

new = '''	// Connection limit mode
	ConnectionLimitMode       string
	// Idle timeout
	IdleTimeoutMs             int'''

content = content.replace(old, new)

# Add warm-up fields to EndpointHealth
old2 = '''	IdleTimeouts   int64
	mu             sync.Mutex'''

new2 = '''	IdleTimeouts      int64
	WarmupDurationMs  int
	WarmingUp         bool
	WarmupStartTime   time.Time
	mu                sync.Mutex'''

content = content.replace(old2, new2)

open('internal/health/health.go', 'w').write(content)
"

python3 -c "
content = open('internal/health/health.go').read()

content = content.replace(
    'ConnectionLimitMode:       svc.ConnectionLimitMode,',
    'ConnectionLimitMode:       func() string { if svc.ConnectionLimitMode != \"\" { return svc.ConnectionLimitMode }; return \"per-endpoint\" }(),',
    1
)

content = content.replace(
    'ConnectionLimitMode:       svcCfg.ConnectionLimitMode,',
    'ConnectionLimitMode:       func() string { if svcCfg.ConnectionLimitMode != \"\" { return svcCfg.ConnectionLimitMode }; return \"per-endpoint\" }(),',
    1
)

content = content.replace(
    'existing.ConnectionLimitMode = svcCfg.ConnectionLimitMode',
    'if svcCfg.ConnectionLimitMode != \"\" {\n\t\t\t\texisting.ConnectionLimitMode = svcCfg.ConnectionLimitMode\n\t\t\t} else {\n\t\t\t\texisting.ConnectionLimitMode = \"per-endpoint\"\n\t\t\t}',
    1
)

open('internal/health/health.go', 'w').write(content)
"

# ---- 4. Wire ConnectionLimitMode + WarmupDurationMs into NewMonitor ----

python3 -c "
content = open('internal/health/health.go').read()

# In NewMonitor: add ConnectionLimitMode when creating ServiceHealth
old = '''			IdleTimeoutMs:             svc.IdleTimeoutMs,
			RateLimitRPS:              svc.RateLimitRPS,'''

new = '''			ConnectionLimitMode:       svc.ConnectionLimitMode,
			IdleTimeoutMs:             svc.IdleTimeoutMs,
			RateLimitRPS:              svc.RateLimitRPS,'''

content = content.replace(old, new)

# In NewMonitor new service creation: also in ReloadConfig for new services
old2 = '''				IdleTimeoutMs:             svcCfg.IdleTimeoutMs,
				RateLimitRPS:              svcCfg.RateLimitRPS,'''

new2 = '''				ConnectionLimitMode:       svcCfg.ConnectionLimitMode,
				IdleTimeoutMs:             svcCfg.IdleTimeoutMs,
				RateLimitRPS:              svcCfg.RateLimitRPS,'''

content = content.replace(old2, new2)

# In ReloadConfig: existing service update
old3 = '''			existing.IdleTimeoutMs = svcCfg.IdleTimeoutMs'''

new3 = '''			existing.ConnectionLimitMode = svcCfg.ConnectionLimitMode
			existing.IdleTimeoutMs = svcCfg.IdleTimeoutMs'''

content = content.replace(old3, new3)

open('internal/health/health.go', 'w').write(content)
"

# ---- 5. Wire WarmupDurationMs per-endpoint in NewMonitor and ReloadConfig ----

python3 -c "
import re
content = open('internal/health/health.go').read()

# Pattern 1: NewMonitor - sh.Endpoints = append(sh.Endpoints, &EndpointHealth{
pattern1 = re.compile(r'(sh\.Endpoints = append\(sh\.Endpoints, &EndpointHealth\{\s*\n(\s*)Address:\s+ep\.Address,)')
def repl1(m):
    indent = m.group(2)
    return m.group(0) + '\n' + indent + 'WarmupDurationMs: ep.WarmupDurationMs,'
content = pattern1.sub(repl1, content)

# Pattern 2: ReloadConfig - kept = append(kept, &EndpointHealth{
pattern2 = re.compile(r'(kept = append\(kept, &EndpointHealth\{\s*\n(\s*)Address:\s+epCfg\.Address,)')
def repl2(m):
    indent = m.group(2)
    return m.group(0) + '\n' + indent + 'WarmupDurationMs: epCfg.WarmupDurationMs,'
content = pattern2.sub(repl2, content)

open('internal/health/health.go', 'w').write(content)
"

# ---- 6. Add warm-up trigger on health recovery and circuit reset ----
# When endpoint transitions to healthy or circuit closes, start warm-up

python3 -c "
content = open('internal/health/health.go').read()

# Find the health check success path where state transitions to healthy
# In the health check loop, when consecutiveSuccesses >= threshold
# We need to start warm-up timer when transitioning to healthy

# Add StartWarmup method
warmup_method = '''
func (ep *EndpointHealth) StartWarmup() {
	if ep.WarmupDurationMs > 0 {
		ep.WarmingUp = true
		ep.WarmupStartTime = time.Now()
	}
}

func (ep *EndpointHealth) CheckWarmupExpired() {
	if ep.WarmingUp && ep.WarmupDurationMs > 0 {
		elapsed := time.Since(ep.WarmupStartTime).Milliseconds()
		if elapsed >= int64(ep.WarmupDurationMs) {
			ep.WarmingUp = false
		}
	}
}

func (ep *EndpointHealth) GetEffectiveWeight() int {
	ep.CheckWarmupExpired()
	if ep.WarmingUp {
		ew := ep.Weight / 4
		if ew < 1 {
			ew = 1
		}
		return ew
	}
	return ep.Weight
}

func (ep *EndpointHealth) GetWarmupRemainingMs() int64 {
	if !ep.WarmingUp || ep.WarmupDurationMs <= 0 {
		return 0
	}
	elapsed := time.Since(ep.WarmupStartTime).Milliseconds()
	remaining := int64(ep.WarmupDurationMs) - elapsed
	if remaining < 0 {
		remaining = 0
	}
	return remaining
}
'''

content += warmup_method

# Now patch the health check to call StartWarmup on healthy transition
# Find where state transitions from unhealthy/unknown to healthy
import re

# Pattern: when consecutive successes reach threshold, set state to healthy
# We look for the pattern that sets State = StateHealthy
old_healthy = 'ep.State = StateHealthy'
new_healthy = '''ep.State = StateHealthy
					ep.StartWarmup()'''

# Only replace the first occurrence (in the health check loop)
content = content.replace(old_healthy, new_healthy, 1)

open('internal/health/health.go', 'w').write(content)
"

# ---- 7. Modify circuit breaker reset to trigger warm-up ----

python3 -c "
import re
content = open('internal/health/health.go').read()

# Find the ResetCircuitBreaker method where it sets CircuitState = CircuitClosed
# and add StartWarmup call before mu.Unlock()
# Use regex to handle indentation flexibly

pattern = re.compile(r'(ep\.CircuitState = CircuitClosed\s*\n(\s*)ep\.ProbeActive = false\s*\n\s*ep\.CircuitStateTime = time\.Now\(\)\s*\n)(\s*ep\.mu\.Unlock\(\))')
m = pattern.search(content)
if m:
    indent = m.group(2)  # capture the indentation
    content = content[:m.end(1)] + indent + 'ep.StartWarmup()\n' + m.group(3) + content[m.end():]

open('internal/health/health.go', 'w').write(content)
"

# ---- 8. Modify router connection limit check for per-service mode ----

python3 -c "
import re
content = open('internal/router/router.go').read()

# Add helper method to Router for per-service connection limit check
helper = '''
func (r *Router) isServiceAtConnLimit(svcName string) bool {
	r.monitor.RLock()
	svc, ok := r.monitor.Services[svcName]
	r.monitor.RUnlock()
	if !ok {
		return false
	}

	svc.RLock()
	mode := svc.ConnectionLimitMode
	maxConns := svc.MaxConnectionsPerEndpoint
	svc.RUnlock()

	if mode == \"per-service\" && maxConns > 0 {
		var total int64
		svc.RLock()
		for _, ep := range svc.Endpoints {
			total += atomic.LoadInt64(&ep.ActiveConns)
		}
		svc.RUnlock()
		return total >= int64(maxConns)
	}
	return false
}
'''
content += helper

open('internal/router/router.go', 'w').write(content)
"

# Now patch the endpoint selection to skip per-endpoint limit in per-service mode
# and add per-service check before endpoint selection

python3 -c "
import re
content = open('internal/router/router.go').read()

# In selectEndpoint and selectEndpointExcluding, the pattern is:
#   maxConns := svc.MaxConnectionsPerEndpoint
#   svc.RUnlock()
# For per-service mode, all healthy closed-circuit endpoints are eligible
# We need to also read ConnectionLimitMode
# BUT: this pattern also appears in the IPC resolve function where connMode is not used
# So we only replace in selectEndpoint and selectEndpointExcluding (first 2 occurrences)

# Step 1: Add connMode reading after maxConns (only first 2 occurrences)
old_select = 'maxConns := svc.MaxConnectionsPerEndpoint\n\tsvc.RUnlock()'
new_select = 'maxConns := svc.MaxConnectionsPerEndpoint\n\tconnMode := svc.ConnectionLimitMode\n\tsvc.RUnlock()'
# Replace first 2 occurrences
count = 0
result = ''
remaining = content
while old_select in remaining and count < 2:
    idx = remaining.index(old_select)
    result += remaining[:idx] + new_select
    remaining = remaining[idx + len(old_select):]
    count += 1
result += remaining
content = result

# Step 2: Change the per-endpoint capacity check
old_check = 'if active < int64(maxConns) {'
new_check = 'if connMode == \"per-service\" || active < int64(maxConns) {'
content = content.replace(old_check, new_check)

# Step 3: Also update the half-open per-endpoint check
old_half = '!probeActive && active < int64(maxConns)'
new_half = '!probeActive && (connMode == \"per-service\" || active < int64(maxConns))'
content = content.replace(old_half, new_half)

open('internal/router/router.go', 'w').write(content)
"

# Add per-service connection limit check in routeConnection
# The function is: routeConnection(svcName string, svc *health.ServiceHealth, conn net.Conn)
# Note: variable is 'conn' not 'clientConn'

python3 -c "
import re
content = open('internal/router/router.go').read()

# Find the selectEndpoint call in routeConnection
# Pattern: 'ep := r.selectEndpoint(svcName, svc)'
# Insert per-service check before it

old_select = 'ep := r.selectEndpoint(svcName, svc)'
new_select = '''// Per-service connection limit check
\tif r.isServiceAtConnLimit(svcName) {
\t\tr.stats.RecordRejection(svcName, \"\")
\t\tconn.Close()
\t\tr.wg.Done()
\t\treturn
\t}

\tep := r.selectEndpoint(svcName, svc)'''

content = content.replace(old_select, new_select, 1)

open('internal/router/router.go', 'w').write(content)
"

# ---- 9. Modify weighted routing to use effective weight during warm-up ----

python3 -c "
content = open('internal/router/router.go').read()

# Replace all ep.Weight references in routing with ep.GetEffectiveWeight()
# This affects: selectEndpoint, selectEndpointExcluding, selectWRR
# Pattern 1: 'weight := ep.Weight' in selectEndpoint and selectEndpointExcluding
content = content.replace('weight := ep.Weight', 'weight := ep.GetEffectiveWeight()')

# Pattern 2: 'totalWeight += ep.Weight' in selectWRR
content = content.replace('totalWeight += ep.Weight', 'totalWeight += ep.GetEffectiveWeight()')

# Pattern 3: 'w := ep.Weight' in selectWRR
content = content.replace('w := ep.Weight', 'w := ep.GetEffectiveWeight()')

open('internal/router/router.go', 'w').write(content)
"

# ---- 10. Add warm-up fields to get_service IPC response ----

python3 -c "
import re
content = open('internal/ipc/ipc.go').read()

# Find EndpointInfo struct and add warming_up, warmup_remaining_ms after CircuitState
# Use regex for spacing flexibility
pattern = re.compile(r'(CircuitState\s+string\s+\x60json:\"circuit_state\"\x60)')
m = pattern.search(content)
if m:
    content = content[:m.end()] + '\n\tWarmingUp         bool   \x60json:\"warming_up\"\x60\n\tWarmupRemainingMs int64  \x60json:\"warmup_remaining_ms\"\x60' + content[m.end():]

# Wire the fields in getService: add CheckWarmupExpired before EndpointInfo creation
old_wire = 'si.Endpoints = append(si.Endpoints, EndpointInfo{'
new_wire = '''ep.CheckWarmupExpired()
			si.Endpoints = append(si.Endpoints, EndpointInfo{'''
content = content.replace(old_wire, new_wire)

# Add WarmingUp/WarmupRemainingMs to the EndpointInfo initialization
# Find CircuitState field assignment in EndpointInfo init
old_circuit = 'CircuitState: string(ep.CircuitState),'
new_circuit = '''CircuitState:      string(ep.CircuitState),
				WarmingUp:         ep.WarmingUp,
				WarmupRemainingMs: ep.GetWarmupRemainingMs(),'''
content = content.replace(old_circuit, new_circuit)

# Add ConnectionLimitMode to ServiceInfo struct
# Find IdleTimeoutMs line in ServiceInfo and add after it
pattern2 = re.compile(r'(IdleTimeoutMs\s+int\s+\x60json:\"idle_timeout_ms\"\x60)')
m2 = pattern2.search(content)
if m2:
    content = content[:m2.end()] + '\n\tConnectionLimitMode string         \x60json:\"connection_limit_mode\"\x60' + content[m2.end():]

# Wire ConnectionLimitMode in getService
old_si_wire = 'IdleTimeoutMs: svc.IdleTimeoutMs,'
new_si_wire = '''IdleTimeoutMs:       svc.IdleTimeoutMs,
		ConnectionLimitMode: svc.ConnectionLimitMode,'''
content = content.replace(old_si_wire, new_si_wire)

open('internal/ipc/ipc.go', 'w').write(content)
"

python3 -c "
content = open('internal/ipc/ipc.go').read()

content = content.replace(
    'ConnectionLimitMode: svc.ConnectionLimitMode,',
    'ConnectionLimitMode: func() string { if svc.ConnectionLimitMode != \"\" { return svc.ConnectionLimitMode }; return \"per-endpoint\" }(),'
)

open('internal/ipc/ipc.go', 'w').write(content)
"

# ---- 11. Add get_warmup_status IPC handler ----

python3 -c "
import re
content = open('internal/ipc/ipc.go').read()

# Find the default: case in the handleRequest switch (NOT in select statements)
# The handleRequest switch has cases like 'case \"get_stats\":', 'case \"reset_circuit\":'
# We need to find the last case before default: in the handleRequest switch
# Strategy: find 'default:' that is preceded by a case statement with a string literal

# Find all default: positions
defaults = list(re.finditer(r'\n(\t)default:', content))
# The handleRequest default: is the one where the preceding lines have 'case \"...' patterns
for d in defaults:
    # Check 500 chars before this default for 'case \"' pattern
    start = max(0, d.start() - 500)
    context = content[start:d.start()]
    if 'case \"' in context:
        # This is the handleRequest switch default
        warmup_case = '''
\tcase \"get_warmup_status\":
\t\tname, _ := req.Args[\"name\"].(string)
\t\treturn s.getWarmupStatus(name)
'''
        content = content[:d.start()] + warmup_case + content[d.start():]
        break

open('internal/ipc/ipc.go', 'w').write(content)
"

# Add the getWarmupStatus method
cat >> internal/ipc/ipc.go << 'GOFILE'

func (s *Server) getWarmupStatus(name string) Response {
	s.monitor.RLock()
	svc, ok := s.monitor.Services[name]
	s.monitor.RUnlock()
	if !ok {
		return Response{Status: "error", Data: "service not found"}
	}

	type WarmupEntry struct {
		Endpoint         string `json:"endpoint"`
		WarmingUp        bool   `json:"warming_up"`
		WarmupRemainingMs int64 `json:"warmup_remaining_ms"`
		EffectiveWeight  int    `json:"effective_weight"`
		ConfigWeight     int    `json:"config_weight"`
	}

	svc.RLock()
	var entries []WarmupEntry
	for _, ep := range svc.Endpoints {
		ep.Lock()
		ep.CheckWarmupExpired()
		entry := WarmupEntry{
			Endpoint:          ep.Address,
			WarmingUp:         ep.WarmingUp,
			WarmupRemainingMs: ep.GetWarmupRemainingMs(),
			EffectiveWeight:   ep.GetEffectiveWeight(),
			ConfigWeight:      ep.Weight,
		}
		ep.Unlock()
		entries = append(entries, entry)
	}
	svc.RUnlock()

	return Response{Status: "ok", Data: entries}
}
GOFILE

# ---- 12. Add meshctl warmup command ----

python3 -c "
import re
content = open('cmd/meshctl/main.go').read()

# Insert warmup case before default
default_pattern = re.compile(r'(\n[ \t]*default:)')
m = default_pattern.search(content)
if m:
    warmup_case = '''
\tcase \"warmup\":
\t\tif len(os.Args) < 3 {
\t\t\tfmt.Fprintf(os.Stderr, \"Usage: meshctl warmup <service>\\\\n\")
\t\t\tos.Exit(1)
\t\t}
\t\tdoWarmup(os.Args[2])
'''
    content = content[:m.start()] + warmup_case + content[m.start():]

open('cmd/meshctl/main.go', 'w').write(content)
"

cat >> cmd/meshctl/main.go << 'GOFILE'

func doWarmup(service string) {
	resp, err := sendRequest(Request{
		Cmd: "get_warmup_status",
		Args: map[string]interface{}{
			"name": service,
		},
	})
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
	if resp.Status != "ok" {
		fmt.Fprintf(os.Stderr, "error: %s\n", string(resp.Data))
		os.Exit(1)
	}

	var entries []struct {
		Endpoint          string `json:"endpoint"`
		WarmingUp         bool   `json:"warming_up"`
		WarmupRemainingMs int64  `json:"warmup_remaining_ms"`
		EffectiveWeight   int    `json:"effective_weight"`
		ConfigWeight      int    `json:"config_weight"`
	}
	json.Unmarshal(resp.Data, &entries)

	fmt.Printf("%-17s %-12s %-14s %-18s %s\n", "ENDPOINT", "WARMING_UP", "REMAINING_MS", "EFFECTIVE_WEIGHT", "CONFIG_WEIGHT")
	for _, e := range entries {
		fmt.Printf("%-17s %-12v %-14d %-18d %d\n",
			e.Endpoint, e.WarmingUp, e.WarmupRemainingMs, e.EffectiveWeight, e.ConfigWeight)
	}
}
GOFILE

# ---- 13. Update config: data-store uses per-service mode, add warmup_duration_ms ----

python3 -c "
content = open('config/services.toml').read()

# Add connection_limit_mode = 'per-service' to data-store
# The data-store service block has max_connections_per_endpoint = 3
content = content.replace(
    'max_connections_per_endpoint = 3',
    'max_connections_per_endpoint = 3\nconnection_limit_mode = \"per-service\"',
    1  # Only first occurrence (data-store)
)

# Add warmup_duration_ms to data-store endpoints
# The data-store endpoints are 8091 and 8092
content = content.replace(
    'address = \"127.0.0.1:8091\"\n  weight = ',
    'address = \"127.0.0.1:8091\"\n  warmup_duration_ms = 5000\n  weight = '
)
content = content.replace(
    'address = \"127.0.0.1:8092\"\n  weight = ',
    'address = \"127.0.0.1:8092\"\n  warmup_duration_ms = 5000\n  weight = '
)

open('config/services.toml', 'w').write(content)
"

# ---- 14. Handle endpoint warm-up in ReloadConfig ----

python3 -c "
import re
content = open('internal/health/health.go').read()

# When reloading config, update WarmupDurationMs for existing endpoints
# Round 2 uses: ep.Weight = newCfg.Weight in the endpoint update loop
# We add WarmupDurationMs update after it

old_ep_update = 'ep.Weight = newCfg.Weight'
new_ep_update = '''ep.Weight = newCfg.Weight
					ep.WarmupDurationMs = newCfg.WarmupDurationMs'''

if old_ep_update in content:
    content = content.replace(old_ep_update, new_ep_update, 1)

open('internal/health/health.go', 'w').write(content)
"

# ---- 15. Build verification ----

cd /app
echo "Building to verify..."
go build ./... 2>&1

echo "Round 4 solution applied successfully"
