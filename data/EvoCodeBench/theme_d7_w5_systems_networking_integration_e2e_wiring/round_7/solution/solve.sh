#!/bin/bash
set -e

cd /app

# ============================================================
# Round 7 Solution: Service Dependency Health Checking
# This script patches the Round 6 code already present in /app/
# ============================================================

# ---- 1. Add DependsOn to config struct ----

python3 -c "
import re
content = open('internal/config/config.go').read()

# Add DependsOn field after ConnectionLimitMode (added by R4)
old = 'ConnectionLimitMode       string \x60toml:\"connection_limit_mode\"\x60'
new = 'ConnectionLimitMode       string   \x60toml:\"connection_limit_mode\"\x60\n\tDependsOn                 []string \x60toml:\"depends_on\"\x60'
content = content.replace(old, new, 1)

open('internal/config/config.go', 'w').write(content)
"

# ---- 2. Add DependsOn and DependencyRejections to health struct ----

python3 -c "
content = open('internal/health/health.go').read()

# Add DependsOn and DependencyRejections to ServiceHealth
# Add after ConnectionLimitMode field (added by R4)
old = '// Connection limit mode\n\tConnectionLimitMode       string'
new = '// Service dependencies\n\tDependsOn                 []string\n\tDependencyRejections      int64\n\t// Connection limit mode\n\tConnectionLimitMode       string'
content = content.replace(old, new, 1)

open('internal/health/health.go', 'w').write(content)
"

# ---- 3. Wire DependsOn in NewMonitor and ReloadConfig ----

python3 -c "
content = open('internal/health/health.go').read()

# In NewMonitor: add DependsOn when creating ServiceHealth
old = '\t\t\tConnectionLimitMode:       svc.ConnectionLimitMode,'
new = '\t\t\tDependsOn:                 svc.DependsOn,\n\t\t\tConnectionLimitMode:       svc.ConnectionLimitMode,'
content = content.replace(old, new, 1)

# In ReloadConfig: new service creation
old2 = '\t\t\t\tConnectionLimitMode:       svcCfg.ConnectionLimitMode,'
new2 = '\t\t\t\tDependsOn:                 svcCfg.DependsOn,\n\t\t\t\tConnectionLimitMode:       svcCfg.ConnectionLimitMode,'
content = content.replace(old2, new2, 1)

# In ReloadConfig: existing service update
old3 = '\t\t\texisting.ConnectionLimitMode = svcCfg.ConnectionLimitMode'
new3 = '\t\t\texisting.DependsOn = svcCfg.DependsOn\n\t\t\texisting.ConnectionLimitMode = svcCfg.ConnectionLimitMode'
content = content.replace(old3, new3, 1)

open('internal/health/health.go', 'w').write(content)
"

# ---- 4. Add circular dependency detection ----

python3 -c "
content = open('internal/health/health.go').read()

# Add DetectAndDropCycles function at the end of the file
cycle_func = '''

// DetectAndDropCycles removes edges that form cycles in the dependency graph.
func DetectAndDropCycles(services map[string]*ServiceHealth) {
\tvisited := make(map[string]int) // 0=unvisited, 1=in-progress, 2=done

\tvar dfs func(name string)
\tdfs = func(name string) {
\t\tvisited[name] = 1
\t\tsvc := services[name]
\t\tif svc == nil {
\t\t\tvisited[name] = 2
\t\t\treturn
\t\t}

\t\tclean := make([]string, 0, len(svc.DependsOn))
\t\tfor _, dep := range svc.DependsOn {
\t\t\tswitch visited[dep] {
\t\t\tcase 1: // Back edge — cycle detected, drop this edge
\t\t\t\tcontinue
\t\t\tcase 0:
\t\t\t\tclean = append(clean, dep)
\t\t\t\tdfs(dep)
\t\t\tdefault:
\t\t\t\tclean = append(clean, dep)
\t\t\t}
\t\t}
\t\tsvc.DependsOn = clean
\t\tvisited[name] = 2
\t}

\tfor name := range services {
\t\tif visited[name] == 0 {
\t\t\tdfs(name)
\t\t}
\t}
}
'''

content += cycle_func

open('internal/health/health.go', 'w').write(content)
"

# ---- 5. Call cycle detection in NewMonitor and ReloadConfig ----

python3 -c "
import re
content = open('internal/health/health.go').read()

# In NewMonitor: call DetectAndDropCycles after all services are created
# Find the return statement in NewMonitor
pattern = re.compile(r'(func NewMonitor\(.*?\n)(.*?)(return m\b)', re.DOTALL)
m = pattern.search(content)
if m:
    insert = '\tDetectAndDropCycles(m.Services)\n\n\t'
    content = content[:m.start(3)] + insert + content[m.start(3):]

# In ReloadConfig: call DetectAndDropCycles before 'return nil'
# Find ReloadConfig and its return nil
reload_pattern = re.compile(r'(func \(m \*Monitor\) ReloadConfig\(.*?\n)(.*?)(return nil\n\})', re.DOTALL)
m2 = reload_pattern.search(content)
if m2:
    insert2 = '\tDetectAndDropCycles(m.Services)\n\n\t'
    content = content[:m2.start(3)] + insert2 + content[m2.start(3):]

open('internal/health/health.go', 'w').write(content)
"

# ---- 6. Add FailedDependency to accesslog.Entry ----

python3 -c "
content = open('internal/accesslog/accesslog.go').read()

# Add FailedDependency field after QueueWaitMs (added by R6)
old = 'QueueWaitMs  *int64  \x60json:\"queue_wait_ms,omitempty\"\x60'
new = 'QueueWaitMs       *int64  \x60json:\"queue_wait_ms,omitempty\"\x60\n\tFailedDependency  string  \x60json:\"failed_dependency,omitempty\"\x60'
content = content.replace(old, new, 1)

open('internal/accesslog/accesslog.go', 'w').write(content)
"

# ---- 7. Add checkDependency method to Router ----

cat >> internal/router/router.go << 'GOFILE'

func (r *Router) checkDependency(svcName string) (bool, string) {
	r.monitor.RLock()
	svc, ok := r.monitor.Services[svcName]
	r.monitor.RUnlock()
	if !ok {
		return true, ""
	}

	svc.RLock()
	deps := make([]string, len(svc.DependsOn))
	copy(deps, svc.DependsOn)
	svc.RUnlock()

	for _, depName := range deps {
		r.monitor.RLock()
		depSvc, ok := r.monitor.Services[depName]
		r.monitor.RUnlock()
		if !ok {
			return false, depName
		}

		depSvc.RLock()
		hasHealthy := false
		for _, ep := range depSvc.Endpoints {
			if ep.State == health.StateHealthy && ep.CircuitState == health.CircuitClosed {
				hasHealthy = true
				break
			}
		}
		depSvc.RUnlock()

		if !hasHealthy {
			return false, depName
		}
	}
	return true, ""
}
GOFILE

# ---- 8. Wire dependency check into routeConnection ----

python3 -c "
content = open('internal/router/router.go').read()

# Insert dependency check BEFORE the rate limiter call
# After R6, the pattern is: rl := r.GetRateLimiter(svcName)
old_rl = '\trl := r.GetRateLimiter(svcName)'
new_dep = '''\t// Dependency check
\tif depOk, failedDep := r.checkDependency(svcName); !depOk {
\t\tif r.accessLog != nil {
\t\t\tr.accessLog.Log(accesslog.Entry{
\t\t\t\tService:          svcName,
\t\t\t\tClient:           conn.RemoteAddr().String(),
\t\t\t\tResult:           \"rejected_dependency\",
\t\t\t\tFailedDependency: failedDep,
\t\t\t})
\t\t}
\t\tatomic.AddInt64(&svc.DependencyRejections, 1)
\t\tconn.Close()
\t\tr.wg.Done()
\t\treturn
\t}

\trl := r.GetRateLimiter(svcName)'''

content = content.replace(old_rl, new_dep, 1)

open('internal/router/router.go', 'w').write(content)
"

# ---- 9. Add get_dependencies IPC command ----

python3 -c "
import re
content = open('internal/ipc/ipc.go').read()

# Find the handleRequest switch default: (NOT select default:)
defaults = list(re.finditer(r'\n(\t)default:', content))
for d in defaults:
    start = max(0, d.start() - 500)
    context = content[start:d.start()]
    if 'case \"' in context:
        dep_case = '''
\tcase \"get_dependencies\":
\t\tname, _ := req.Args[\"name\"].(string)
\t\treturn s.getDependencies(name)
'''
        content = content[:d.start()] + dep_case + content[d.start():]
        break

open('internal/ipc/ipc.go', 'w').write(content)
"

python3 <<'PY'
import re

content = open('internal/ipc/ipc.go').read()
pattern = re.compile(r'\treturn Response\{Status: "ok", Data: st\}')
replacement = '''\tresult := struct {
\t\tstats.ServiceStats
\t\tDependencyRejections int64 `json:"dependency_rejections"`
\t}{
\t\tServiceStats:         st,
\t\tDependencyRejections: atomic.LoadInt64(&svc.DependencyRejections),
\t}
\treturn Response{Status: "ok", Data: result}'''

content, count = pattern.subn(lambda _: replacement, content, count=1)
if count != 1:
    raise SystemExit(1)

open('internal/ipc/ipc.go', 'w').write(content)
PY

# Add the getDependencies method
cat >> internal/ipc/ipc.go << 'GOFILE'

func (s *Server) getDependencies(name string) Response {
	s.monitor.RLock()
	svc, ok := s.monitor.Services[name]
	s.monitor.RUnlock()
	if !ok {
		return Response{Status: "error", Data: "service not found"}
	}

	type DepInfo struct {
		Name             string `json:"name"`
		Available        bool   `json:"available"`
		HealthyEndpoints int    `json:"healthy_endpoints"`
	}

	svc.RLock()
	deps := make([]string, len(svc.DependsOn))
	copy(deps, svc.DependsOn)
	svc.RUnlock()

	var depInfos []DepInfo
	for _, depName := range deps {
		info := DepInfo{Name: depName}

		s.monitor.RLock()
		depSvc, exists := s.monitor.Services[depName]
		s.monitor.RUnlock()

		if exists {
			depSvc.RLock()
			for _, ep := range depSvc.Endpoints {
				if ep.State == health.StateHealthy && ep.CircuitState == health.CircuitClosed {
					info.HealthyEndpoints++
					info.Available = true
				}
			}
			depSvc.RUnlock()
		}
		depInfos = append(depInfos, info)
	}

	if depInfos == nil {
		depInfos = []DepInfo{}
	}

	result := struct {
		Service      string    `json:"service"`
		Dependencies []DepInfo `json:"dependencies"`
	}{
		Service:      name,
		Dependencies: depInfos,
	}

	return Response{Status: "ok", Data: result}
}
GOFILE

# ---- 10. Add DependencyRejections to IPC service info ----

python3 -c "
import re
content = open('internal/ipc/ipc.go').read()

# Add DependencyRejections and DependsOn to ServiceInfo struct
# Find ConnectionLimitMode in ServiceInfo
old = 'ConnectionLimitMode string'
new = 'ConnectionLimitMode    string   \x60json:\"connection_limit_mode\"\x60\n\tDependsOn              []string \x60json:\"depends_on\"\x60\n\tDependencyRejections   int64    \x60json:\"dependency_rejections\"\x60'

# Only replace in the struct definition (which has the json tag)
old_with_tag = 'ConnectionLimitMode string         \x60json:\"connection_limit_mode\"\x60'
new_with_tag = 'ConnectionLimitMode    string   \x60json:\"connection_limit_mode\"\x60\n\tDependsOn              []string \x60json:\"depends_on\"\x60\n\tDependencyRejections   int64    \x60json:\"dependency_rejections\"\x60'
content = content.replace(old_with_tag, new_with_tag, 1)

# Wire in getService/listServices without depending on the exact expression used for defaults
pattern_wire = re.compile(r'(\t\t\t)ConnectionLimitMode:\s+.*,\n')
def repl_wire(m):
    indent = m.group(1)
    return (
        f'{indent}ConnectionLimitMode:  svc.ConnectionLimitMode,\\n'
        f'{indent}DependsOn:            svc.DependsOn,\\n'
        f'{indent}DependencyRejections: atomic.LoadInt64(&svc.DependencyRejections),\\n'
    )
content = pattern_wire.sub(repl_wire, content)

# Add sync/atomic import if not present
if '\"sync/atomic\"' not in content:
    content = content.replace('\"meshrouter/internal/health\"', '\"meshrouter/internal/health\"\n\t\"sync/atomic\"', 1)

open('internal/ipc/ipc.go', 'w').write(content)
"

# ---- 11. Add meshctl deps command ----

python3 -c "
import re
content = open('cmd/meshctl/main.go').read()

# Insert deps case before default
default_pattern = re.compile(r'(\n[ \t]*default:)')
m = default_pattern.search(content)
if m:
    deps_case = '''
\tcase \"deps\":
\t\tservice := \"\"
\t\tif len(os.Args) >= 3 {
\t\t\tservice = os.Args[2]
\t\t}
\t\tdoDeps(service)
'''
    content = content[:m.start()] + deps_case + content[m.start():]

open('cmd/meshctl/main.go', 'w').write(content)
"

cat >> cmd/meshctl/main.go << 'GOFILE'

func doDeps(service string) {
	if service != "" {
		// Show deps for a single service
		resp, err := sendRequest(Request{
			Cmd: "get_dependencies",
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
			Service      string `json:"service"`
			Dependencies []struct {
				Name             string `json:"name"`
				Available        bool   `json:"available"`
				HealthyEndpoints int    `json:"healthy_endpoints"`
			} `json:"dependencies"`
		}
		json.Unmarshal(resp.Data, &result)

		fmt.Printf("%-15s %-14s %-11s %s\n", "SERVICE", "DEPENDS_ON", "AVAILABLE", "HEALTHY_ENDPOINTS")
		for _, dep := range result.Dependencies {
			fmt.Printf("%-15s %-14s %-11v %d\n", result.Service, dep.Name, dep.Available, dep.HealthyEndpoints)
		}
		return
	}

	// Show all services with dependencies
	// Get list of all services from list_services, then check each
	resp, err := sendRequest(Request{Cmd: "list_services"})
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	var svcs []struct {
		Name string `json:"name"`
	}
	json.Unmarshal(resp.Data, &svcs)

	fmt.Printf("%-15s %-14s %-11s %s\n", "SERVICE", "DEPENDS_ON", "AVAILABLE", "HEALTHY_ENDPOINTS")

	for _, s := range svcs {
		depResp, err := sendRequest(Request{
			Cmd:  "get_dependencies",
			Args: map[string]interface{}{"name": s.Name},
		})
		if err != nil {
			continue
		}
		var result struct {
			Dependencies []struct {
				Name             string `json:"name"`
				Available        bool   `json:"available"`
				HealthyEndpoints int    `json:"healthy_endpoints"`
			} `json:"dependencies"`
		}
		json.Unmarshal(depResp.Data, &result)
		for _, dep := range result.Dependencies {
			fmt.Printf("%-15s %-14s %-11v %d\n", s.Name, dep.Name, dep.Available, dep.HealthyEndpoints)
		}
	}
}
GOFILE

# ---- 12. Update config to add depends_on for api-gateway ----

python3 -c "
content = open('config/services.toml').read()

# Add depends_on to api-gateway section (after listen_port line)
content = content.replace(
    'name = \"api-gateway\"\nlisten_port = 9001',
    'name = \"api-gateway\"\nlisten_port = 9001\ndepends_on = [\"data-store\"]',
    1
)

open('config/services.toml', 'w').write(content)
"

# ---- 13. Build verification ----

cd /app
echo "Building to verify..."
BUILD_OUT=$(go build ./... 2>&1)
if [ $? -ne 0 ]; then
    echo "Build failed: $BUILD_OUT"
    echo "Attempting fixes..."
    goimports -w . 2>/dev/null || true
    go build ./... 2>&1
fi

echo "Round 7 solution applied successfully"
