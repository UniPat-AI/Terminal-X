#!/bin/bash
set -e

cd /app

# ============================================================
# Round 6 Solution: Access Log Fixes
# This script patches the Round 5 code already present in /app/
# ============================================================

# ---- Fix 1: Queue timeout should also increment rate_limited ----

python3 -c "
path = 'internal/ratelimit/ratelimit.go'
content = open(path).read()

old = 'atomic.AddInt64(&rl.queueTimeouts, 1)\n\t\t\t\treturn false'
new = 'atomic.AddInt64(&rl.queueTimeouts, 1)\n\t\t\t\tatomic.AddInt64(&rl.rateLimited, 1)\n\t\t\t\treturn false'

if new not in content:
    content = content.replace(old, new, 1)

open(path, 'w').write(content)
"

# ---- Fix 2 & 3: Add Retried, RetryCount, QueueWaitMs to accesslog.Entry ----

python3 -c "
content = open('internal/accesslog/accesslog.go').read()

# Add Retried, RetryCount, QueueWaitMs fields after Result field
old_result = 'Result     string \x60json:\"result\"\x60'
new_result = 'Result       string  \x60json:\"result\"\x60\n\tRetried      bool    \x60json:\"retried\"\x60\n\tRetryCount   int     \x60json:\"retry_count\"\x60\n\tQueueWaitMs  *int64  \x60json:\"queue_wait_ms,omitempty\"\x60'

content = content.replace(old_result, new_result, 1)

open('internal/accesslog/accesslog.go', 'w').write(content)
"

# ---- Fix 2: Wire retry fields into retry success path in handleConnection ----

python3 -c "
content = open('internal/router/router.go').read()

# Replace retry success logAccess with direct Entry construction including retry fields.
# After R5 step 5, the retry success path has this logAccess call at 4-tab indent:
old_retry_log = '\t\t\t\tr.logAccess(svcName, clientConn.RemoteAddr().String(), retryEp.Address, retryBytesIn, retryBytesOut, time.Since(startTime).Milliseconds(), retryAccessResult)'
new_retry_log = '''\t\t\t\tif r.accessLog != nil {
\t\t\t\t\tr.accessLog.Log(accesslog.Entry{
\t\t\t\t\t\tService:    svcName,
\t\t\t\t\t\tClient:     clientConn.RemoteAddr().String(),
\t\t\t\t\t\tEndpoint:   retryEp.Address,
\t\t\t\t\t\tBytesIn:    retryBytesIn,
\t\t\t\t\t\tBytesOut:   retryBytesOut,
\t\t\t\t\t\tDurationMs: time.Since(startTime).Milliseconds(),
\t\t\t\t\t\tResult:     retryAccessResult,
\t\t\t\t\t\tRetried:    true,
\t\t\t\t\t\tRetryCount: attempt,
\t\t\t\t\t})
\t\t\t\t}'''

content = content.replace(old_retry_log, new_retry_log, 1)

open('internal/router/router.go', 'w').write(content)
"

# ---- Fix 3: Wire queue_wait_ms into rate-limit rejection path ----

python3 -c "
content = open('internal/router/router.go').read()

# After R5 step 6, the rate-limit check in routeConnection is:
#   if rl != nil && !rl.Allow() {
#       r.logAccess(svcName, conn.RemoteAddr().String(), \"\", 0, 0, 0, \"rejected_rate_limit\")
#       conn.Close()
#       r.wg.Done()
#       return
#   }
# We break this into nested ifs to time the Allow() call and add queue_wait_ms.

old_rl = 'if rl != nil && !rl.Allow() {\n\t\tr.logAccess(svcName, conn.RemoteAddr().String(), \"\", 0, 0, 0, \"rejected_rate_limit\")\n\t\tconn.Close()\n\t\tr.wg.Done()\n\t\treturn\n\t}'

new_rl = '''if rl != nil {
\t\trlStart := time.Now()
\t\tif !rl.Allow() {
\t\t\tqwms := time.Since(rlStart).Milliseconds()
\t\t\tif r.accessLog != nil {
\t\t\t\tr.accessLog.Log(accesslog.Entry{
\t\t\t\t\tService:     svcName,
\t\t\t\t\tClient:      conn.RemoteAddr().String(),
\t\t\t\t\tResult:      \"rejected_rate_limit\",
\t\t\t\t\tQueueWaitMs: &qwms,
\t\t\t\t})
\t\t\t}
\t\t\tconn.Close()
\t\t\tr.wg.Done()
\t\t\treturn
\t\t}
\t}'''

content = content.replace(old_rl, new_rl, 1)

open('internal/router/router.go', 'w').write(content)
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

echo "Round 6 solution applied successfully"
