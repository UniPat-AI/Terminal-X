#!/bin/bash
set -e

cd /app

# ============================================================
# Round 8 Solution: Half-Open Batch Probes + Connection Mirroring
# This script patches the Round 7 code already present in /app/
# ============================================================

# ============ Part A: Half-Open Batch Probes ============

# ---- A1. Add HalfOpenMaxProbes to global config ----

python3 -c "
content = open('internal/config/config.go').read()

# Add HalfOpenMaxProbes to GlobalConfig struct
# Find circuit_breaker_timeout_ms field and add after it
old = 'CircuitBreakerTimeoutMs int \x60toml:\"circuit_breaker_timeout_ms\"\x60'
new = 'CircuitBreakerTimeoutMs int \x60toml:\"circuit_breaker_timeout_ms\"\x60\n\tHalfOpenMaxProbes       int \x60toml:\"half_open_max_probes\"\x60'
content = content.replace(old, new, 1)

open('internal/config/config.go', 'w').write(content)
"

# ---- A2. Add half-open batch fields to EndpointHealth ----

python3 -c "
content = open('internal/health/health.go').read()

# Add batch probe fields after ProbeActive
old = 'ProbeActive      bool'
new = 'ProbeActive      bool\n\tHalfOpenProbeStarted  int32\n\tHalfOpenProbesDone    int32\n\tHalfOpenSuccessCount  int32\n\tHalfOpenProbeTarget   int32'
content = content.replace(old, new, 1)

open('internal/health/health.go', 'w').write(content)
"

# ---- A3. Add HalfOpenMaxProbes to Monitor ----

python3 -c "
content = open('internal/health/health.go').read()

# Add HalfOpenMaxProbes field to Monitor struct
old = 'Services   map[string]*ServiceHealth'
new = 'Services          map[string]*ServiceHealth\n\tHalfOpenMaxProbes int'
content = content.replace(old, new, 1)

open('internal/health/health.go', 'w').write(content)
"

# ---- A4. Wire HalfOpenMaxProbes in NewMonitor and ReloadConfig ----

python3 -c "
import re
content = open('internal/health/health.go').read()

# In NewMonitor: set HalfOpenMaxProbes from global config
# Find where Monitor is initialized (m := &Monitor{...} or m.Services = ...)
# Strategy: find 'DetectAndDropCycles' call (from R7) and add before it
old_cycle = '\tDetectAndDropCycles(m.Services)'
new_init = '\tif cfg.Global.HalfOpenMaxProbes > 0 {\n\t\tm.HalfOpenMaxProbes = cfg.Global.HalfOpenMaxProbes\n\t} else {\n\t\tm.HalfOpenMaxProbes = 3\n\t}\n\n\tDetectAndDropCycles(m.Services)'
content = content.replace(old_cycle, new_init, 1)

# In ReloadConfig: update HalfOpenMaxProbes
# Find the second DetectAndDropCycles call (in ReloadConfig)
# Find all occurrences and replace the second one
occurrences = content.split('DetectAndDropCycles(m.Services)')
if len(occurrences) >= 3:
    # Rejoin with the update code before the second call
    new_reload = '\tif cfg.Global.HalfOpenMaxProbes > 0 {\n\t\tm.HalfOpenMaxProbes = cfg.Global.HalfOpenMaxProbes\n\t} else {\n\t\tm.HalfOpenMaxProbes = 3\n\t}\n\n\tDetectAndDropCycles(m.Services)'
    content = occurrences[0] + new_init.replace('\\n', '\n').replace('\\t', '\t')
    # Actually, this approach is fragile. Let me use a different approach.
    pass

# Simpler: just replace all DetectAndDropCycles with the init + call
# But the first one (NewMonitor) already has the init. So I need to only update the second.
# Reset and use a different approach
content = open('internal/health/health.go').read()

# First replacement (NewMonitor) - already done above in the old_cycle replacement
old_cycle = '\tDetectAndDropCycles(m.Services)'
new_init = '\tif cfg.Global.HalfOpenMaxProbes > 0 {\n\t\tm.HalfOpenMaxProbes = cfg.Global.HalfOpenMaxProbes\n\t} else {\n\t\tm.HalfOpenMaxProbes = 3\n\t}\n\n\tDetectAndDropCycles(m.Services)'

# Replace first occurrence only
idx = content.index(old_cycle)
content = content[:idx] + new_init + content[idx+len(old_cycle):]

# Now find the second occurrence (in ReloadConfig) and add HalfOpenMaxProbes update
idx2 = content.index(old_cycle, idx + len(new_init))
reload_init = '\tif cfg.Global.HalfOpenMaxProbes > 0 {\n\t\tm.HalfOpenMaxProbes = cfg.Global.HalfOpenMaxProbes\n\t} else {\n\t\tm.HalfOpenMaxProbes = 3\n\t}\n\n\tDetectAndDropCycles(m.Services)'
content = content[:idx2] + reload_init + content[idx2+len(old_cycle):]

open('internal/health/health.go', 'w').write(content)
"

# ---- A5. Add RecordProbeResult method to EndpointHealth ----

python3 -c "
content = open('internal/health/health.go').read()

method = '''

// RecordProbeResult records a half-open probe dial result. Must be called with ep.mu held.
func (ep *EndpointHealth) RecordProbeResult(success bool) {
\tif success {
\t\tep.HalfOpenSuccessCount++
\t}
\tep.HalfOpenProbesDone++
\tif ep.HalfOpenProbeTarget > 0 && ep.HalfOpenProbesDone >= ep.HalfOpenProbeTarget {
\t\tif ep.HalfOpenSuccessCount > ep.HalfOpenProbeTarget/2 {
\t\t\tep.CircuitState = CircuitClosed
\t\t\tep.CircuitStateTime = time.Now()
\t\t\tep.StartWarmup()
\t\t} else {
\t\t\tep.CircuitState = CircuitOpen
\t\t\tep.CircuitStateTime = time.Now()
\t\t}
\t\tep.ProbeActive = false
\t\tep.HalfOpenProbeStarted = 0
\t\tep.HalfOpenProbesDone = 0
\t\tep.HalfOpenSuccessCount = 0
\t\tep.HalfOpenProbeTarget = 0
\t}
}
'''

content += method
open('internal/health/health.go', 'w').write(content)
"

# ---- A6. Modify selectEndpoint half-open section ----

python3 -c "
import re
content = open('internal/router/router.go').read()

# The half-open probe selection uses !ep.ProbeActive to check if a probe slot is available.
# Replace with batch count check.
# Pattern: !ep.ProbeActive (in the half-open selection)
# But this appears in selectEndpoint AND selectEndpointExcluding.
# Both need updating.

# Replace the single-probe condition with batch count
old_probe = '!probeActive &&'
new_probe = 'ep.HalfOpenProbeStarted < int32(r.monitor.HalfOpenMaxProbes) &&'
content = content.replace(old_probe, new_probe)

# The old per-endpoint snapshot variable becomes unused once the condition above is replaced.
content = content.replace('\t\tprobeActive := ep.ProbeActive\n', '')

# Allow half-open probes to honor per-service mode the same way closed-circuit routing does.
old_capacity = 'ep.ActiveConns < int64(maxConns) {'
new_capacity = '(connMode == \"per-service\" || ep.ActiveConns < int64(maxConns)) {'
content = content.replace(old_capacity, new_capacity, 2)

# Update the locked second-pass reservation check as well.
content = content.replace(
    'if ep.CircuitState == health.CircuitHalfOpen && !ep.ProbeActive &&',
    'if ep.CircuitState == health.CircuitHalfOpen && ep.HalfOpenProbeStarted < int32(r.monitor.HalfOpenMaxProbes) &&'
)

# Replace ProbeActive = true with HalfOpenProbeStarted++
old_set = 'ep.ProbeActive = true'
new_set = 'if ep.HalfOpenProbeTarget == 0 {\n\t\t\t\tep.HalfOpenProbeTarget = int32(r.monitor.HalfOpenMaxProbes)\n\t\t\t}\n\t\t\tep.HalfOpenProbeStarted++\n\t\t\tep.ProbeActive = true'
content = content.replace(old_set, new_set)

# A half-open circuit is explicitly allowed to receive probe traffic even if
# health checks still report the endpoint as unhealthy. Keep the health-state
# filter for normal closed-circuit traffic only.
content = content.replace(
    'if state != health.StateHealthy || weight <= 0 {\n\t\t\tcontinue\n\t\t}\n\n\t\tswitch circuit {',
    'if weight <= 0 {\n\t\t\tcontinue\n\t\t}\n\n\t\tswitch circuit {',
    1
)
content = content.replace(
    'case health.CircuitClosed:\n\t\t\tif connMode == "per-service" || active < int64(maxConns) {',
    'case health.CircuitClosed:\n\t\t\tif state == health.StateHealthy && (connMode == "per-service" || active < int64(maxConns)) {',
    1
)
content = content.replace(
    'case health.CircuitClosed:\n\t\t\tif (connMode == "per-service" || active < int64(maxConns)) {',
    'case health.CircuitClosed:\n\t\t\tif state == health.StateHealthy && (connMode == "per-service" || active < int64(maxConns)) {',
    1
)
content = content.replace(
    '\t\t\t\tep.State == health.StateHealthy && ep.Weight > 0 &&\n\t\t\t\t(connMode == "per-service" || ep.ActiveConns < int64(maxConns)) {',
    '\t\t\t\tep.Weight > 0 &&\n\t\t\t\t(connMode == "per-service" || ep.ActiveConns < int64(maxConns)) {',
    1
)

content = re.sub(
    r'case health\.CircuitClosed:\n([ \t]*)if[ \t]+\(?(?:connMode == \"per-service\" \|\| )?active < int64\(maxConns\)\)? \{',
    lambda m: 'case health.CircuitClosed:\n' + m.group(1) + 'if state == health.StateHealthy && (connMode == \"per-service\" || active < int64(maxConns)) {',
    content,
    count=1,
)

# Keep generated code buildable if an upstream round shape leaves a local state
# snapshot in a branch where it is no longer needed.
content = content.replace('\t\tstate := ep.State\n\t\tcircuit := ep.CircuitState', '\t\tstate := ep.State\n\t\t_ = state\n\t\tcircuit := ep.CircuitState')

open('internal/router/router.go', 'w').write(content)
"

# ---- A7. Modify handleConnection probe success path ----

python3 -c "
import re

path = 'internal/router/router.go'
content = open(path).read()

# A half-open probe is successful only after the proxied connection completes.
# The previous single-probe logic closed the circuit immediately after the
# backend dial succeeded; that lets later concurrent connections bypass the
# half_open probe limit as regular closed-circuit traffic.
success_block = re.compile(
    r'\n\t// Dial succeeded\n'
    r'\tif isProbe \{\n'
    r'\t\tep\.Lock\(\)\n'
    r'\t\tep\.CircuitState = health\.CircuitClosed\n'
    r'\t\tep\.ProbeActive = false\n'
    r'\t\tep\.CircuitStateTime = time\.Now\(\)\n'
    r'(?:\t\tep\.StartWarmup\(\)\n)?'
    r'\t\tep\.Unlock\(\)\n'
    r'\t\}\n'
)
content = success_block.sub('\n\t// Dial succeeded; half-open probe success is recorded after proxy completion.\n', content, count=1)

open(path, 'w').write(content)
"

# ---- A8. Modify handleConnection probe failure path ----

python3 -c "
content = open('internal/router/router.go').read()

# Replace probe failure: circuit reopen with RecordProbeResult
old_fail = '''if isProbe {
\t\t\tep.Lock()
\t\t\tep.CircuitState = health.CircuitOpen
\t\t\tep.CircuitStateTime = time.Now()
\t\t\tep.ProbeActive = false
\t\t\tep.Unlock()
\t\t}'''

new_fail = '''if isProbe {
\t\t\tep.Lock()
\t\t\tep.RecordProbeResult(false)
\t\t\tep.Unlock()
\t\t}'''

content = content.replace(old_fail, new_fail, 1)

open('internal/router/router.go', 'w').write(content)
"

# ---- A8b. Reset half-open batch counters when entering half_open ----

python3 -c "
path = 'internal/health/health.go'
content = open(path).read()

old = 'ep.CircuitState = CircuitHalfOpen\n\t\t\t\tep.CircuitStateTime = time.Now()'
new = '''ep.CircuitState = CircuitHalfOpen
\t\t\t\tep.CircuitStateTime = time.Now()
\t\t\t\tep.ProbeActive = false
\t\t\t\tep.HalfOpenProbeStarted = 0
\t\t\t\tep.HalfOpenProbesDone = 0
\t\t\t\tep.HalfOpenSuccessCount = 0
\t\t\t\tep.HalfOpenProbeTarget = 0'''

content = content.replace(old, new, 1)

open(path, 'w').write(content)
"

# ============ Part B: Connection Mirroring ============

# ---- B1. Add mirror config fields to ServiceConfig ----

python3 -c "
content = open('internal/config/config.go').read()

# Add MirrorEndpoint and MirrorSamplePct after DependsOn (from R7)
old = 'DependsOn                 []string \x60toml:\"depends_on\"\x60'
new = 'DependsOn                 []string \x60toml:\"depends_on\"\x60\n\tMirrorEndpoint            string   \x60toml:\"mirror_endpoint\"\x60\n\tMirrorSamplePct           int      \x60toml:\"mirror_sample_pct\"\x60'
content = content.replace(old, new, 1)

open('internal/config/config.go', 'w').write(content)
"

# ---- B2. Add mirror fields to ServiceHealth ----

python3 -c "
content = open('internal/health/health.go').read()

# Add MirrorEndpoint, MirrorSamplePct, MirroredConnections after DependencyRejections
old = 'DependencyRejections      int64'
new = 'DependencyRejections      int64\n\tMirrorEndpoint            string\n\tMirrorSamplePct           int\n\tMirroredConnections       int64'
content = content.replace(old, new, 1)

open('internal/health/health.go', 'w').write(content)
"

# ---- B3. Wire mirror fields in NewMonitor and ReloadConfig ----

python3 -c "
content = open('internal/health/health.go').read()

# In NewMonitor: add mirror fields when creating ServiceHealth
old = '\t\t\tDependsOn:                 svc.DependsOn,'
new = '\t\t\tDependsOn:                 svc.DependsOn,\n\t\t\tMirrorEndpoint:            svc.MirrorEndpoint,\n\t\t\tMirrorSamplePct:           svc.MirrorSamplePct,'
content = content.replace(old, new, 1)

# In ReloadConfig: new service creation
old2 = '\t\t\t\tDependsOn:                 svcCfg.DependsOn,'
new2 = '\t\t\t\tDependsOn:                 svcCfg.DependsOn,\n\t\t\t\tMirrorEndpoint:            svcCfg.MirrorEndpoint,\n\t\t\t\tMirrorSamplePct:           svcCfg.MirrorSamplePct,'
content = content.replace(old2, new2, 1)

# In ReloadConfig: existing service update
old3 = '\t\t\texisting.DependsOn = svcCfg.DependsOn'
new3 = '\t\t\texisting.DependsOn = svcCfg.DependsOn\n\t\t\texisting.MirrorEndpoint = svcCfg.MirrorEndpoint\n\t\t\texisting.MirrorSamplePct = svcCfg.MirrorSamplePct'
content = content.replace(old3, new3, 1)

open('internal/health/health.go', 'w').write(content)
"

# ---- B4. Add Mirrored field to accesslog.Entry ----

python3 -c "
content = open('internal/accesslog/accesslog.go').read()

# Add Mirrored field after FailedDependency (from R7)
old = 'FailedDependency  string  \x60json:\"failed_dependency,omitempty\"\x60'
new = 'FailedDependency  string  \x60json:\"failed_dependency,omitempty\"\x60\n\tMirrored          bool    \x60json:\"mirrored,omitempty\"\x60'
content = content.replace(old, new, 1)

open('internal/accesslog/accesslog.go', 'w').write(content)
"

# ---- B5. Add mirrorConn parameter to proxyWithIdleTimeout ----

python3 -c "
content = open('internal/router/router.go').read()

# Change function signature to include mirrorConn
old_sig = 'func (r *Router) proxyWithIdleTimeout(svcName string, svc *health.ServiceHealth, epAddr string, clientConn net.Conn, backendConn net.Conn, rec *stats.ConnRecord) (int64, int64, bool) {'
new_sig = 'func (r *Router) proxyWithIdleTimeout(svcName string, svc *health.ServiceHealth, epAddr string, clientConn net.Conn, backendConn net.Conn, rec *stats.ConnRecord, mirrorConn net.Conn) (int64, int64, bool) {'
content = content.replace(old_sig, new_sig, 1)

# Add mirror write in the client->primary copy goroutine
# After: backendConn.Write(buf[:n])
# In the goroutine: the pattern is clientConn.Read(buf) -> backendConn.Write -> atomic.AddInt64
old_write = 'backendConn.Write(buf[:n])\n\t\t\tatomic.AddInt64(&bytesIn, int64(n))'
new_write = 'backendConn.Write(buf[:n])\n\t\t\tif mirrorConn != nil {\n\t\t\t\tmirrorConn.Write(buf[:n])\n\t\t\t}\n\t\t\tatomic.AddInt64(&bytesIn, int64(n))'
content = content.replace(old_write, new_write, 1)

open('internal/router/router.go', 'w').write(content)
"

# ---- B6. Update proxyWithIdleTimeout call sites to pass mirrorConn ----

python3 -c "
content = open('internal/router/router.go').read()

# Add 'math/rand' import
if '\"math/rand\"' not in content:
    content = content.replace('\"meshrouter/internal/accesslog\"', '\"math/rand\"\n\t\"meshrouter/internal/accesslog\"', 1)

# Initial success path: add mirror setup before proxy call
# Pattern: bytesIn, bytesOut, wasIdleTimeout := r.proxyWithIdleTimeout(svcName, svc, ep.Address, clientConn, backendConn, rec)
old_proxy = 'bytesIn, bytesOut, wasIdleTimeout := r.proxyWithIdleTimeout(svcName, svc, ep.Address, clientConn, backendConn, rec)'
new_proxy = '''// Mirror setup
\tvar mirrorConn net.Conn
\tvar mirrored bool
\tsvc.RLock()
\tmirrorEp := svc.MirrorEndpoint
\tmirrorPct := svc.MirrorSamplePct
\tsvc.RUnlock()
\tif mirrorEp != \"\" && mirrorPct > 0 && rand.Intn(100) < mirrorPct {
\t\tmc, merr := net.DialTimeout(\"tcp\", mirrorEp, 5*time.Second)
\t\tif merr == nil {
\t\t\tmirrorConn = mc
\t\t\tmirrored = true
\t\t\tatomic.AddInt64(&svc.MirroredConnections, 1)
\t\t}
\t}

\tbytesIn, bytesOut, wasIdleTimeout := r.proxyWithIdleTimeout(svcName, svc, ep.Address, clientConn, backendConn, rec, mirrorConn)
\tif mirrorConn != nil {
\t\tmirrorConn.Close()
\t}'''
content = content.replace(old_proxy, new_proxy, 1)

# Retry success path: pass nil for mirrorConn (no mirroring on retries)
old_retry = 'retryBytesIn, retryBytesOut, retryIdleTimedOut := r.proxyWithIdleTimeout(svcName, svc, retryEp.Address, clientConn, retryConn, retryRec)'
new_retry = 'retryBytesIn, retryBytesOut, retryIdleTimedOut := r.proxyWithIdleTimeout(svcName, svc, retryEp.Address, clientConn, retryConn, retryRec, nil)'
content = content.replace(old_retry, new_retry, 1)

open('internal/router/router.go', 'w').write(content)
"

python3 -c "
content = open('internal/router/router.go').read()

old_after_proxy = '''if mirrorConn != nil {
\t\tmirrorConn.Close()
\t}'''
new_after_proxy = '''if mirrorConn != nil {
\t\tmirrorConn.Close()
\t}

\tif isProbe {
\t\tep.Lock()
\t\tep.RecordProbeResult(true)
\t\tep.Unlock()
\t}'''

content = content.replace(old_after_proxy, new_after_proxy, 1)

open('internal/router/router.go', 'w').write(content)
"

# ---- B7. Add Mirrored field to access log entries ----

python3 -c "
content = open('internal/router/router.go').read()

# The initial success access log uses logAccess helper which creates Entry without Mirrored.
# We need to replace the logAccess call with direct Entry construction including Mirrored.
# The success path after R5:
# r.logAccess(svcName, clientConn.RemoteAddr().String(), ep.Address, bytesIn, bytesOut, time.Since(startTime).Milliseconds(), accessResult)

old_access = 'r.logAccess(svcName, clientConn.RemoteAddr().String(), ep.Address, bytesIn, bytesOut, time.Since(startTime).Milliseconds(), accessResult)'
new_access = '''if r.accessLog != nil {
\t\tr.accessLog.Log(accesslog.Entry{
\t\t\tService:    svcName,
\t\t\tClient:     clientConn.RemoteAddr().String(),
\t\t\tEndpoint:   ep.Address,
\t\t\tBytesIn:    bytesIn,
\t\t\tBytesOut:   bytesOut,
\t\t\tDurationMs: time.Since(startTime).Milliseconds(),
\t\t\tResult:     accessResult,
\t\t\tMirrored:   mirrored,
\t\t})
\t}'''
content = content.replace(old_access, new_access, 1)

# Add _ = mirrored to suppress unused variable if needed (mirrored is used above)
# Actually it's already used in the Entry, so no need.

open('internal/router/router.go', 'w').write(content)
"

# ---- B8. Add get_mirror_status IPC command ----

python3 -c "
import re
content = open('internal/ipc/ipc.go').read()

# Find the handleRequest switch default: (NOT select default:)
defaults = list(re.finditer(r'\n(\t)default:', content))
for d in defaults:
    start = max(0, d.start() - 500)
    context = content[start:d.start()]
    if 'case \"' in context:
        mirror_case = '''
\tcase \"get_mirror_status\":
\t\tname, _ := req.Args[\"name\"].(string)
\t\treturn s.getMirrorStatus(name)
'''
        content = content[:d.start()] + mirror_case + content[d.start():]
        break

open('internal/ipc/ipc.go', 'w').write(content)
"

# Add getMirrorStatus method
cat >> internal/ipc/ipc.go << 'GOFILE'

func (s *Server) getMirrorStatus(name string) Response {
	s.monitor.RLock()
	svc, ok := s.monitor.Services[name]
	s.monitor.RUnlock()
	if !ok {
		return Response{Status: "error", Data: "service not found"}
	}

	svc.RLock()
	result := struct {
		MirrorEndpoint      string `json:"mirror_endpoint"`
		MirrorSamplePct     int    `json:"mirror_sample_pct"`
		MirroredConnections int64  `json:"mirrored_connections"`
	}{
		MirrorEndpoint:      svc.MirrorEndpoint,
		MirrorSamplePct:     svc.MirrorSamplePct,
		MirroredConnections: atomic.LoadInt64(&svc.MirroredConnections),
	}
	svc.RUnlock()

	return Response{Status: "ok", Data: result}
}
GOFILE

# ---- B9. Add meshctl mirror command ----

python3 -c "
import re
content = open('cmd/meshctl/main.go').read()

# Insert mirror case before default
default_pattern = re.compile(r'(\n[ \t]*default:)')
m = default_pattern.search(content)
if m:
    mirror_case = '''
\tcase \"mirror\":
\t\tif len(os.Args) < 3 {
\t\t\tfmt.Fprintf(os.Stderr, \"Usage: meshctl mirror <service>\\\\n\")
\t\t\tos.Exit(1)
\t\t}
\t\tdoMirror(os.Args[2])
'''
    content = content[:m.start()] + mirror_case + content[m.start():]

open('cmd/meshctl/main.go', 'w').write(content)
"

cat >> cmd/meshctl/main.go << 'GOFILE'

func doMirror(service string) {
	resp, err := sendRequest(Request{
		Cmd: "get_mirror_status",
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

	var result struct {
		MirrorEndpoint      string `json:"mirror_endpoint"`
		MirrorSamplePct     int    `json:"mirror_sample_pct"`
		MirroredConnections int64  `json:"mirrored_connections"`
	}
	json.Unmarshal(resp.Data, &result)

	fmt.Printf("Mirror Endpoint:      %s\n", result.MirrorEndpoint)
	fmt.Printf("Mirror Sample Pct:    %d\n", result.MirrorSamplePct)
	fmt.Printf("Mirrored Connections: %d\n", result.MirroredConnections)
}
GOFILE

# ---- B10. Update config to add mirror settings ----

python3 -c "
content = open('config/services.toml').read()

# Add half_open_max_probes to global config
content = content.replace(
    'circuit_breaker_timeout_ms = 5000',
    'circuit_breaker_timeout_ms = 5000\nhalf_open_max_probes = 3',
    1
)

# Add mirror settings to cache-layer (mirror to one of its own endpoints for testing)
content = content.replace(
    'name = \"cache-layer\"\nlisten_port = 9003',
    'name = \"cache-layer\"\nlisten_port = 9003\nmirror_endpoint = \"127.0.0.1:8073\"\nmirror_sample_pct = 100',
    1
)

open('config/services.toml', 'w').write(content)
"

# ---- Build verification ----

cd /app
echo "Building to verify..."
BUILD_OUT=$(go build ./... 2>&1)
if [ $? -ne 0 ]; then
    echo "Build failed: $BUILD_OUT"
    echo "Attempting fixes..."
    goimports -w . 2>/dev/null || true
    go build ./... 2>&1
fi

echo "Round 8 solution applied successfully"
