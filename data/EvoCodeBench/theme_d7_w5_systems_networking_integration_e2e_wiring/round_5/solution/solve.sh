#!/bin/bash
set -e

cd /app

# ============================================================
# Round 5 Solution: Structured Access Logging
# This script patches the Round 4 code already present in /app/
# ============================================================

# ---- 1. Create the access logger package ----

mkdir -p internal/accesslog

cat > internal/accesslog/accesslog.go << 'GOFILE'
package accesslog

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"
)

const (
	MaxLogSize   = 1 * 1024 * 1024 // 1 MB
	ChannelSize  = 4096
)

type Entry struct {
	Ts         string `json:"ts"`
	Service    string `json:"service"`
	Client     string `json:"client"`
	Endpoint   string `json:"endpoint"`
	BytesIn    int64  `json:"bytes_in"`
	BytesOut   int64  `json:"bytes_out"`
	DurationMs int64  `json:"duration_ms"`
	Result     string `json:"result"`
}

type Logger struct {
	logPath string
	ch      chan Entry
	mu      sync.Mutex
	file    *os.File
	size    int64
	done    chan struct{}
}

func New(logPath string) (*Logger, error) {
	dir := filepath.Dir(logPath)
	if err := os.MkdirAll(dir, 0755); err != nil {
		return nil, fmt.Errorf("create log dir: %w", err)
	}

	f, err := os.OpenFile(logPath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0644)
	if err != nil {
		return nil, fmt.Errorf("open log file: %w", err)
	}

	info, _ := f.Stat()
	size := int64(0)
	if info != nil {
		size = info.Size()
	}

	l := &Logger{
		logPath: logPath,
		ch:      make(chan Entry, ChannelSize),
		file:    f,
		size:    size,
		done:    make(chan struct{}),
	}

	go l.writeLoop()
	return l, nil
}

func (l *Logger) Log(e Entry) {
	if e.Ts == "" {
		e.Ts = time.Now().UTC().Format(time.RFC3339)
	}
	// recover protects against send-on-closed-channel during shutdown
	defer func() { recover() }()
	select {
	case l.ch <- e:
	default:
		// Drop entry if channel full — non-blocking
	}
}

func (l *Logger) Close() {
	close(l.ch)
	<-l.done
	l.mu.Lock()
	l.file.Close()
	l.mu.Unlock()
}

func (l *Logger) writeLoop() {
	defer close(l.done)
	for e := range l.ch {
		data, err := json.Marshal(e)
		if err != nil {
			continue
		}
		data = append(data, '\n')

		l.mu.Lock()
		n, _ := l.file.Write(data)
		l.size += int64(n)

		if l.size >= MaxLogSize {
			l.rotate()
		}
		l.mu.Unlock()
	}
}

func (l *Logger) rotate() {
	l.file.Close()
	backup := l.logPath + ".1"
	os.Remove(backup)
	os.Rename(l.logPath, backup)
	l.file, _ = os.OpenFile(l.logPath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0644)
	l.size = 0
}

// parseLogEntries reads all entries from current and backup log files, filtered by service.
func parseLogEntries(logPath string, service string) []Entry {
	var allEntries []Entry

	for _, path := range []string{logPath + ".1", logPath} {
		f, err := os.Open(path)
		if err != nil {
			continue
		}
		data, err := os.ReadFile(path)
		f.Close()
		if err != nil {
			continue
		}

		// Parse JSON lines
		start := 0
		for i := 0; i < len(data); i++ {
			if data[i] == '\n' || i == len(data)-1 {
				end := i
				if i == len(data)-1 && data[i] != '\n' {
					end = i + 1
				}
				line := data[start:end]
				start = i + 1
				if len(line) == 0 {
					continue
				}
				var e Entry
				if err := json.Unmarshal(line, &e); err != nil {
					continue
				}
				if service != "" && e.Service != service {
					continue
				}
				allEntries = append(allEntries, e)
			}
		}
	}
	return allEntries
}

// ReadLast reads the last N entries from the log file, optionally filtered by service, result, and minimum duration.
func ReadLast(logPath string, n int, service string, result string, minDurationMs int64) ([]Entry, error) {
	allEntries := parseLogEntries(logPath, service)

	// Apply result filter
	if result != "" {
		filtered := make([]Entry, 0, len(allEntries))
		for _, e := range allEntries {
			if e.Result == result {
				filtered = append(filtered, e)
			}
		}
		allEntries = filtered
	}

	// Apply min_duration_ms filter
	if minDurationMs > 0 {
		filtered := make([]Entry, 0, len(allEntries))
		for _, e := range allEntries {
			if e.DurationMs >= minDurationMs {
				filtered = append(filtered, e)
			}
		}
		allEntries = filtered
	}

	// Return last N
	if n > 0 && len(allEntries) > n {
		allEntries = allEntries[len(allEntries)-n:]
	}
	return allEntries, nil
}

// ResultStats holds aggregated statistics for a single result type.
type ResultStats struct {
	Count         int64 `json:"count"`
	AvgDurationMs int64 `json:"avg_duration_ms"`
	TotalBytesIn  int64 `json:"total_bytes_in"`
	TotalBytesOut int64 `json:"total_bytes_out"`
}

// AccessStats holds overall aggregated access log statistics.
type AccessStats struct {
	TotalRequests int64                  `json:"total_requests"`
	ByResult      map[string]ResultStats `json:"by_result"`
}

// ReadStats computes aggregated statistics from the access log, optionally filtered by service.
func ReadStats(logPath string, service string) (*AccessStats, error) {
	allEntries := parseLogEntries(logPath, service)

	stats := &AccessStats{
		TotalRequests: int64(len(allEntries)),
		ByResult:      make(map[string]ResultStats),
	}

	// Accumulate totals per result type
	type accumulator struct {
		count         int64
		totalDuration int64
		totalBytesIn  int64
		totalBytesOut int64
	}
	accum := make(map[string]*accumulator)

	for _, e := range allEntries {
		a, ok := accum[e.Result]
		if !ok {
			a = &accumulator{}
			accum[e.Result] = a
		}
		a.count++
		a.totalDuration += e.DurationMs
		a.totalBytesIn += e.BytesIn
		a.totalBytesOut += e.BytesOut
	}

	for result, a := range accum {
		avgDur := int64(0)
		if a.count > 0 {
			avgDur = a.totalDuration / a.count // truncate, not round
		}
		stats.ByResult[result] = ResultStats{
			Count:         a.count,
			AvgDurationMs: avgDur,
			TotalBytesIn:  a.totalBytesIn,
			TotalBytesOut: a.totalBytesOut,
		}
	}

	return stats, nil
}
GOFILE

# ---- 2. Wire access logger into Router ----

python3 -c "
import re
content = open('internal/router/router.go').read()

# Add import for accesslog package
old_import = '\"meshrouter/internal/health\"'
new_import = '\"meshrouter/internal/accesslog\"\n\t\"meshrouter/internal/health\"'
content = content.replace(old_import, new_import, 1)

# Add accessLog field to Router struct
# Find the Router struct definition
pattern = re.compile(r'(type Router struct \{[^}]*?)(stats\s+\*stats\.StatsCollector)')
m = pattern.search(content)
if m:
    content = content[:m.start(2)] + 'accessLog *accesslog.Logger\n\t' + content[m.start(2):]

open('internal/router/router.go', 'w').write(content)
"

# ---- 3. Initialize access logger in NewRouter ----

python3 -c "
import re
content = open('internal/router/router.go').read()

# Strategy: Find r.stats = stats... line and add accesslog init after it
# This works whether NewRouter uses struct literal or field assignment
stat_pattern = re.compile(r'(r\.stats\s*=\s*[^\n]+)')
m = stat_pattern.search(content)
if m:
    init_code = '\n\tal, _ := accesslog.New(\"/app/logs/access.log\")\n\tr.accessLog = al'
    content = content[:m.end()] + init_code + content[m.end():]
else:
    # Fallback: find NewRouter return and add before it
    pattern = re.compile(r'(func NewRouter\(.*?\n)(.*?)(return\s+)', re.DOTALL)
    m2 = pattern.search(content)
    if m2:
        init_code = '\tal, _ := accesslog.New(\"/app/logs/access.log\")\n\tr.accessLog = al\n\t'
        content = content[:m2.start(3)] + init_code + content[m2.start(3):]

open('internal/router/router.go', 'w').write(content)
"

# ---- 4. Add access log helper to Router ----

cat >> internal/router/router.go << 'GOFILE'

func (r *Router) logAccess(service, client, endpoint string, bytesIn, bytesOut, durationMs int64, result string) {
	if r.accessLog == nil {
		return
	}
	r.accessLog.Log(accesslog.Entry{
		Service:    service,
		Client:     client,
		Endpoint:   endpoint,
		BytesIn:    bytesIn,
		BytesOut:   bytesOut,
		DurationMs: durationMs,
		Result:     result,
	})
}
GOFILE

# ---- 5. Add startTime + hook access logging into success/idle_timeout path ----

python3 -c "
import re
content = open('internal/router/router.go').read()

# Add startTime at beginning of handleConnection
old_handle_start = 'func (r *Router) handleConnection(svcName string, svc *health.ServiceHealth, ep *health.EndpointHealth, clientConn net.Conn) {\n\tdefer r.wg.Done()'
new_handle_start = 'func (r *Router) handleConnection(svcName string, svc *health.ServiceHealth, ep *health.EndpointHealth, clientConn net.Conn) {\n\tstartTime := time.Now()\n\tdefer r.wg.Done()'
content = content.replace(old_handle_start, new_handle_start, 1)

# Capture bytesIn/bytesOut from success proxyWithIdleTimeout
old_proxy = '_, _, wasIdleTimeout := r.proxyWithIdleTimeout(svcName, svc, ep.Address, clientConn, backendConn, rec)'
new_proxy = 'bytesIn, bytesOut, wasIdleTimeout := r.proxyWithIdleTimeout(svcName, svc, ep.Address, clientConn, backendConn, rec)'
content = content.replace(old_proxy, new_proxy, 1)

# Add logAccess after success proxy idle timeout check
old_idle = '\tif wasIdleTimeout {\n\t\tr.stats.RecordIdleTimeout(svcName, ep.Address)\n\t\tatomic.AddInt64(&ep.IdleTimeouts, 1)\n\t}'
new_idle = '\taccessResult := \"success\"\n\tif wasIdleTimeout {\n\t\taccessResult = \"idle_timeout\"\n\t\tr.stats.RecordIdleTimeout(svcName, ep.Address)\n\t\tatomic.AddInt64(&ep.IdleTimeouts, 1)\n\t}\n\tr.logAccess(svcName, clientConn.RemoteAddr().String(), ep.Address, bytesIn, bytesOut, time.Since(startTime).Milliseconds(), accessResult)'
content = content.replace(old_idle, new_idle, 1)

# Capture bytesIn/bytesOut from retry success proxyWithIdleTimeout
old_retry_proxy = '_, _, retryIdleTimedOut := r.proxyWithIdleTimeout(svcName, svc, retryEp.Address, clientConn, retryConn, retryRec)'
new_retry_proxy = 'retryBytesIn, retryBytesOut, retryIdleTimedOut := r.proxyWithIdleTimeout(svcName, svc, retryEp.Address, clientConn, retryConn, retryRec)'
content = content.replace(old_retry_proxy, new_retry_proxy, 1)

# Add logAccess after retry success idle timeout check
old_retry_idle = '\t\t\t\tif retryIdleTimedOut {\n\t\t\t\t\tr.stats.RecordIdleTimeout(svcName, retryEp.Address)\n\t\t\t\t\tatomic.AddInt64(&retryEp.IdleTimeouts, 1)\n\t\t\t\t}'
new_retry_idle = '\t\t\t\tretryAccessResult := \"success\"\n\t\t\t\tif retryIdleTimedOut {\n\t\t\t\t\tretryAccessResult = \"idle_timeout\"\n\t\t\t\t\tr.stats.RecordIdleTimeout(svcName, retryEp.Address)\n\t\t\t\t\tatomic.AddInt64(&retryEp.IdleTimeouts, 1)\n\t\t\t\t}\n\t\t\t\tr.logAccess(svcName, clientConn.RemoteAddr().String(), retryEp.Address, retryBytesIn, retryBytesOut, time.Since(startTime).Milliseconds(), retryAccessResult)'
content = content.replace(old_retry_idle, new_retry_idle, 1)

open('internal/router/router.go', 'w').write(content)
"

# ---- 6. Hook access logging into rejection paths in routeConnection ----
# routeConnection uses 'conn' (not 'clientConn')

python3 -c "
content = open('internal/router/router.go').read()

# 1. Rate limit rejection in routeConnection
# After R2: if rl != nil && !rl.Allow() { conn.Close(); r.wg.Done(); return }
old_rl = 'if rl != nil && !rl.Allow() {\n\t\tconn.Close()\n\t\tr.wg.Done()\n\t\treturn\n\t}'
new_rl = 'if rl != nil && !rl.Allow() {\n\t\tr.logAccess(svcName, conn.RemoteAddr().String(), \"\", 0, 0, 0, \"rejected_rate_limit\")\n\t\tconn.Close()\n\t\tr.wg.Done()\n\t\treturn\n\t}'
content = content.replace(old_rl, new_rl, 1)

# 2. Per-service connection limit rejection in routeConnection (added by R4)
old_per_svc = 'if r.isServiceAtConnLimit(svcName) {\n\t\tr.stats.RecordRejection(svcName, \"\")\n\t\tconn.Close()\n\t\tr.wg.Done()\n\t\treturn\n\t}'
new_per_svc = 'if r.isServiceAtConnLimit(svcName) {\n\t\tr.stats.RecordRejection(svcName, \"\")\n\t\tr.logAccess(svcName, conn.RemoteAddr().String(), \"\", 0, 0, 0, \"rejected_conn_limit\")\n\t\tconn.Close()\n\t\tr.wg.Done()\n\t\treturn\n\t}'
content = content.replace(old_per_svc, new_per_svc, 1)

# 3. No endpoint available in routeConnection
old_no_ep = 'ep := r.selectEndpoint(svcName, svc)\n\tif ep == nil {\n\t\tconn.Close()\n\t\tr.wg.Done()\n\t\treturn\n\t}'
new_no_ep = 'ep := r.selectEndpoint(svcName, svc)\n\tif ep == nil {\n\t\tr.logAccess(svcName, conn.RemoteAddr().String(), \"\", 0, 0, 0, \"rejected_no_endpoint\")\n\t\tconn.Close()\n\t\tr.wg.Done()\n\t\treturn\n\t}'
content = content.replace(old_no_ep, new_no_ep, 1)

open('internal/router/router.go', 'w').write(content)
"

# ---- 7. Add access log for dial failure path in handleConnection ----

python3 -c "
import re
content = open('internal/router/router.go').read()

# After initial dial failure: record failed connection access log
# Pattern: rec := &stats.ConnRecord{...HasError: true...} then r.stats.RecordConnection(svcName, rec)
# This is right after the dial fails and before retry logic
# Add logAccess for the dial failure (if no retries, or as initial failure)
old_dial_fail = 'rec := &stats.ConnRecord{\n\t\t\tStartTime: time.Now(),\n\t\t\tEndTime:   time.Now(),\n\t\t\tEndpoint:  ep.Address,\n\t\t\tHasError:  true,\n\t\t}\n\t\tr.stats.RecordConnection(svcName, rec)'
new_dial_fail = 'rec := &stats.ConnRecord{\n\t\t\tStartTime: time.Now(),\n\t\t\tEndTime:   time.Now(),\n\t\t\tEndpoint:  ep.Address,\n\t\t\tHasError:  true,\n\t\t}\n\t\tr.stats.RecordConnection(svcName, rec)\n\t\tr.logAccess(svcName, clientConn.RemoteAddr().String(), ep.Address, 0, 0, time.Since(startTime).Milliseconds(), \"dial_failure\")'
content = content.replace(old_dial_fail, new_dial_fail, 1)

open('internal/router/router.go', 'w').write(content)
"

# ---- 8. Add access log close on shutdown ----

python3 -c "
import re
content = open('internal/router/router.go').read()

# Find the Shutdown/Stop/Close method of Router
# Add r.accessLog.Close() at shutdown
shutdown_pattern = re.compile(r'(func \(r \*Router\) (Shutdown|Stop|Close)\([^)]*\)[^{]*\{)')
m = shutdown_pattern.search(content)
if m:
    insert = m.group(0) + '\n\tdefer func() {\n\t\tif r.accessLog != nil {\n\t\t\tr.accessLog.Close()\n\t\t}\n\t}()'
    content = content.replace(m.group(0), insert, 1)

open('internal/router/router.go', 'w').write(content)
"

# ---- 9. Add get_access_log IPC command ----

python3 -c "
import re
content = open('internal/ipc/ipc.go').read()

# Add import for accesslog
old_import = '\"meshrouter/internal/health\"'
new_import = '\"meshrouter/internal/accesslog\"\n\t\"meshrouter/internal/health\"'
content = content.replace(old_import, new_import, 1)

# Find the handleRequest switch default: (NOT select default:)
# Use lookback to find one preceded by case string literals
defaults = list(re.finditer(r'\n(\t)default:', content))
for d in defaults:
    start = max(0, d.start() - 500)
    context = content[start:d.start()]
    if 'case \"' in context:
        access_case = '''
\tcase \"get_access_log\":
\t\tservice, _ := req.Args[\"service\"].(string)
\t\tlastN := 20
\t\tif n, ok := req.Args[\"last_n\"].(float64); ok {
\t\t\tlastN = int(n)
\t\t}
\t\tresultFilter, _ := req.Args[\"result\"].(string)
\t\tminDurMs := int64(0)
\t\tif md, ok := req.Args[\"min_duration_ms\"].(float64); ok {
\t\t\tminDurMs = int64(md)
\t\t}
\t\treturn s.getAccessLog(service, lastN, resultFilter, minDurMs)
\tcase \"get_access_stats\":
\t\tservice, _ := req.Args[\"service\"].(string)
\t\treturn s.getAccessStats(service)
'''
        content = content[:d.start()] + access_case + content[d.start():]
        break

open('internal/ipc/ipc.go', 'w').write(content)
"

# Add the getAccessLog and getAccessStats methods
cat >> internal/ipc/ipc.go << 'GOFILE'

func (s *Server) getAccessLog(service string, lastN int, result string, minDurMs int64) Response {
	entries, err := accesslog.ReadLast("/app/logs/access.log", lastN, service, result, minDurMs)
	if err != nil {
		return Response{Status: "error", Data: err.Error()}
	}
	if entries == nil {
		entries = []accesslog.Entry{}
	}
	return Response{Status: "ok", Data: entries}
}

func (s *Server) getAccessStats(service string) Response {
	stats, err := accesslog.ReadStats("/app/logs/access.log", service)
	if err != nil {
		return Response{Status: "error", Data: err.Error()}
	}
	return Response{Status: "ok", Data: stats}
}
GOFILE

# ---- 10. Add meshctl access-log CLI command ----

python3 -c "
import re
content = open('cmd/meshctl/main.go').read()

# Add 'strconv' import for parsing --last flag
if '\"strconv\"' not in content:
    old_import = '\"encoding/json\"'
    new_import = '\"encoding/json\"\n\t\"strconv\"'
    content = content.replace(old_import, new_import, 1)

# Insert access-log case before default
default_pattern = re.compile(r'(\n[ \t]*default:)')
m = default_pattern.search(content)
if m:
    al_case = '''
\tcase \"access-log\":
\t\tdoAccessLog(os.Args[2:])
\tcase \"access-stats\":
\t\tdoAccessStats(os.Args[2:])
'''
    content = content[:m.start()] + al_case + content[m.start():]

open('cmd/meshctl/main.go', 'w').write(content)
"

cat >> cmd/meshctl/main.go << 'GOFILE'

func doAccessLog(args []string) {
	service := ""
	lastN := 20
	resultFilter := ""

	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--last":
			if i+1 < len(args) {
				n, err := strconv.Atoi(args[i+1])
				if err == nil {
					lastN = n
				}
				i++
			}
		case "--result":
			if i+1 < len(args) {
				resultFilter = args[i+1]
				i++
			}
		default:
			if !strings.HasPrefix(args[i], "-") {
				service = args[i]
			}
		}
	}

	reqArgs := map[string]interface{}{
		"last_n": lastN,
	}
	if service != "" {
		reqArgs["service"] = service
	}
	if resultFilter != "" {
		reqArgs["result"] = resultFilter
	}

	resp, err := sendRequest(Request{
		Cmd:  "get_access_log",
		Args: reqArgs,
	})
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
	if resp.Status != "ok" {
		fmt.Fprintf(os.Stderr, "error: %s\n", string(resp.Data))
		os.Exit(1)
	}

	// Pretty-print the JSON array
	var entries []interface{}
	json.Unmarshal(resp.Data, &entries)
	out, _ := json.MarshalIndent(entries, "", "  ")
	fmt.Println(string(out))
}
GOFILE

# ---- 10b. Add meshctl access-stats CLI command ----

cat >> cmd/meshctl/main.go << 'GOFILE'

func doAccessStats(args []string) {
	service := ""
	for _, a := range args {
		if !strings.HasPrefix(a, "-") {
			service = a
		}
	}

	reqArgs := map[string]interface{}{}
	if service != "" {
		reqArgs["service"] = service
	}

	resp, err := sendRequest(Request{
		Cmd:  "get_access_stats",
		Args: reqArgs,
	})
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
	if resp.Status != "ok" {
		fmt.Fprintf(os.Stderr, "error: %s\n", string(resp.Data))
		os.Exit(1)
	}

	var stats struct {
		TotalRequests int64 `json:"total_requests"`
		ByResult      map[string]struct {
			Count         int64 `json:"count"`
			AvgDurationMs int64 `json:"avg_duration_ms"`
			TotalBytesIn  int64 `json:"total_bytes_in"`
			TotalBytesOut int64 `json:"total_bytes_out"`
		} `json:"by_result"`
	}
	if err := json.Unmarshal(resp.Data, &stats); err != nil {
		fmt.Fprintf(os.Stderr, "error parsing stats: %v\n", err)
		os.Exit(1)
	}

	// Print table header
	fmt.Printf("%-20s%-7s%-17s%-16s%s\n", "RESULT", "COUNT", "AVG_DURATION_MS", "TOTAL_BYTES_IN", "TOTAL_BYTES_OUT")

	// Sort result types for deterministic output
	results := make([]string, 0, len(stats.ByResult))
	for r := range stats.ByResult {
		results = append(results, r)
	}
	sort.Strings(results)

	for _, r := range results {
		s := stats.ByResult[r]
		fmt.Printf("%-20s%-7d%-17d%-16d%d\n", r, s.Count, s.AvgDurationMs, s.TotalBytesIn, s.TotalBytesOut)
	}
}
GOFILE

# ---- 11. Add "strings" and "sort" imports to meshctl if not present ----

python3 -c "
content = open('cmd/meshctl/main.go').read()
if '\"strings\"' not in content:
    content = content.replace('\"strconv\"', '\"strconv\"\n\t\"strings\"', 1)
if '\"sort\"' not in content:
    content = content.replace('\"os\"', '\"os\"\n\t\"sort\"', 1)
open('cmd/meshctl/main.go', 'w').write(content)
"

# ---- 12. Fix imports — remove unused, add needed ----

python3 -c "
content = open('internal/router/router.go').read()
# Remove 'log' import if present and unused
import re
if '\"log\"' in content and 'log.' not in content:
    content = content.replace('\t\"log\"\n', '', 1)
open('internal/router/router.go', 'w').write(content)
"

# ---- 13. Build verification ----

cd /app
echo "Building to verify..."
BUILD_OUT=$(go build ./... 2>&1)
if [ $? -ne 0 ]; then
    echo "Build failed: $BUILD_OUT"
    echo "Attempting fixes..."

    # Fix unused imports
    python3 -c "
import re
for f in ['internal/router/router.go', 'internal/ipc/ipc.go', 'cmd/meshctl/main.go']:
    try:
        content = open(f).read()
        # Remove duplicate imports
        open(f, 'w').write(content)
    except:
        pass
"
    goimports -w . 2>/dev/null || true
    go build ./... 2>&1
fi

echo "Round 5 solution applied successfully"
