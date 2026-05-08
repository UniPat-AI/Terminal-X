#!/bin/bash
set -e

cd /app

# ============================================================
# Round 3 Solution: Least-Connections Tie-Breaking Fix +
#                    Per-Service Idle Timeout + Connection Tracking
# This script patches the Round 1+2 code already present in /app/
# ============================================================

# ---- 1. Fix least-connections tie-breaking in router.go ----
# Old logic: tie-break by lowest address
# New logic: tie-break by highest weight first, then lowest address

python3 -c "
content = open('internal/router/router.go').read()

# Fix selectLeastConn function
old = '''func (r *Router) selectLeastConn(eligible []*health.EndpointHealth) *health.EndpointHealth {
	var best *health.EndpointHealth
	var bestConns int64 = -1
	for _, ep := range eligible {
		ep.Lock()
		conns := ep.ActiveConns
		addr := ep.Address
		ep.Unlock()
		if bestConns < 0 || conns < bestConns || (conns == bestConns && addr < best.Address) {
			best = ep
			bestConns = conns
		}
	}
	return best
}'''

new = '''func (r *Router) selectLeastConn(eligible []*health.EndpointHealth) *health.EndpointHealth {
	var best *health.EndpointHealth
	var bestConns int64 = -1
	var bestWeight int = -1
	for _, ep := range eligible {
		ep.Lock()
		conns := ep.ActiveConns
		addr := ep.Address
		weight := ep.Weight
		ep.Unlock()
		if bestConns < 0 || conns < bestConns || (conns == bestConns && (weight > bestWeight || (weight == bestWeight && addr < best.Address))) {
			best = ep
			bestConns = conns
			bestWeight = weight
		}
	}
	return best
}'''

content = content.replace(old, new)
open('internal/router/router.go', 'w').write(content)
"

# ---- 2. Fix least-connections in IPC resolve command (ipc.go) ----
# The resolve command in ipc.go has its own inline least-connections logic

python3 -c "
content = open('internal/ipc/ipc.go').read()

old = '''		case \"least-connections\":
			var best *health.EndpointHealth
			var bestConns int64 = -1
			for _, ep := range eligible {
				ep.Lock()
				conns := ep.ActiveConns
				addr := ep.Address
				ep.Unlock()
				if bestConns < 0 || conns < bestConns || (conns == bestConns && addr < best.Address) {
					best = ep
					bestConns = conns
				}
			}
			return Response{Status: \"ok\", Data: best.Address}'''

new = '''		case \"least-connections\":
			var best *health.EndpointHealth
			var bestConns int64 = -1
			var bestWeight int = -1
			for _, ep := range eligible {
				ep.Lock()
				conns := ep.ActiveConns
				addr := ep.Address
				weight := ep.Weight
				ep.Unlock()
				if bestConns < 0 || conns < bestConns || (conns == bestConns && (weight > bestWeight || (weight == bestWeight && addr < best.Address))) {
					best = ep
					bestConns = conns
					bestWeight = weight
				}
			}
			return Response{Status: \"ok\", Data: best.Address}'''

content = content.replace(old, new)
open('internal/ipc/ipc.go', 'w').write(content)
"

# ---- 3. Add IdleTimeoutMs to config struct ----

python3 -c "
content = open('internal/config/config.go').read()

old = '''	// Retry
	MaxRetries             int     \`toml:\"max_retries\"\`'''

new = '''	// Idle timeout
	IdleTimeoutMs          int     \`toml:\"idle_timeout_ms\"\`
	// Retry
	MaxRetries             int     \`toml:\"max_retries\"\`'''

content = content.replace(old, new)
open('internal/config/config.go', 'w').write(content)
"

# ---- 4. Add IdleTimeoutMs to health monitor ServiceHealth ----

python3 -c "
content = open('internal/health/health.go').read()

old = '''	// Rate limiting config
	RateLimitRPS              int'''

new = '''	// Idle timeout
	IdleTimeoutMs             int
	// Rate limiting config
	RateLimitRPS              int'''

content = content.replace(old, new)
open('internal/health/health.go', 'w').write(content)
"

# ---- 5. Wire IdleTimeoutMs into NewMonitor and ReloadConfig ----

python3 -c "
content = open('internal/health/health.go').read()

# In NewMonitor: add IdleTimeoutMs when creating ServiceHealth
old = '''			RateLimitRPS:              svc.RateLimitRPS,
			RateLimitBurst:            svc.RateLimitBurst,
			RateLimitQueueDepth:       svc.RateLimitQueueDepth,
			RateLimitQueueTimeoutMs:   svc.RateLimitQueueTimeoutMs,
			MaxRetries:                svc.MaxRetries,'''

new = '''			IdleTimeoutMs:             svc.IdleTimeoutMs,
			RateLimitRPS:              svc.RateLimitRPS,
			RateLimitBurst:            svc.RateLimitBurst,
			RateLimitQueueDepth:       svc.RateLimitQueueDepth,
			RateLimitQueueTimeoutMs:   svc.RateLimitQueueTimeoutMs,
			MaxRetries:                svc.MaxRetries,'''

content = content.replace(old, new)

# In ReloadConfig: new service creation
old2 = '''				RateLimitRPS:              svcCfg.RateLimitRPS,
				RateLimitBurst:            svcCfg.RateLimitBurst,
				RateLimitQueueDepth:       svcCfg.RateLimitQueueDepth,
				RateLimitQueueTimeoutMs:   svcCfg.RateLimitQueueTimeoutMs,
				MaxRetries:                svcCfg.MaxRetries,'''

new2 = '''				IdleTimeoutMs:             svcCfg.IdleTimeoutMs,
				RateLimitRPS:              svcCfg.RateLimitRPS,
				RateLimitBurst:            svcCfg.RateLimitBurst,
				RateLimitQueueDepth:       svcCfg.RateLimitQueueDepth,
				RateLimitQueueTimeoutMs:   svcCfg.RateLimitQueueTimeoutMs,
				MaxRetries:                svcCfg.MaxRetries,'''

content = content.replace(old2, new2)

# In ReloadConfig: existing service update
old3 = '''			existing.RateLimitRPS = svcCfg.RateLimitRPS'''
new3 = '''			existing.IdleTimeoutMs = svcCfg.IdleTimeoutMs
			existing.RateLimitRPS = svcCfg.RateLimitRPS'''

content = content.replace(old3, new3)

open('internal/health/health.go', 'w').write(content)
"

# ---- 6. Add IdleTimeouts per-endpoint stat field to health ----

python3 -c "
content = open('internal/health/health.go').read()

old = '''	// Retry stats per endpoint
	Retries        int64
	RetrySuccesses int64
	mu             sync.Mutex'''

new = '''	// Retry stats per endpoint
	Retries        int64
	RetrySuccesses int64
	IdleTimeouts   int64
	mu             sync.Mutex'''

content = content.replace(old, new)
open('internal/health/health.go', 'w').write(content)
"

# ---- 7. Add idle_timeouts to stats EndpointStats and GetStats ----

python3 -c "
content = open('internal/stats/stats.go').read()

# Add IdleTimeouts field to EndpointStats struct
old = '''	Retries             int64   \`json:\"retries\"\`
	RetrySuccesses      int64   \`json:\"retry_successes\"\`'''

new = '''	Retries             int64   \`json:\"retries\"\`
	RetrySuccesses      int64   \`json:\"retry_successes\"\`
	IdleTimeouts        int64   \`json:\"idle_timeouts\"\`'''

content = content.replace(old, new)

# Add idleTimeouts tracking map
old2 = '''	retrySuccesses map[string]map[string]int64
	windowSec      int
	mu             sync.RWMutex'''

new2 = '''	retrySuccesses map[string]map[string]int64
	idleTimeouts   map[string]map[string]int64
	windowSec      int
	mu             sync.RWMutex'''

content = content.replace(old2, new2)

# Initialize idleTimeouts in constructor
old3 = '''		retrySuccesses: make(map[string]map[string]int64),
		windowSec:      windowSec,'''

new3 = '''		retrySuccesses: make(map[string]map[string]int64),
		idleTimeouts:   make(map[string]map[string]int64),
		windowSec:      windowSec,'''

content = content.replace(old3, new3)

open('internal/stats/stats.go', 'w').write(content)
"

# Add RecordIdleTimeout method and wire it into GetStats
cat >> internal/stats/stats.go << 'GOFILE'

func (s *StatsCollector) RecordIdleTimeout(service, endpoint string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.idleTimeouts[service] == nil {
		s.idleTimeouts[service] = make(map[string]int64)
	}
	s.idleTimeouts[service][endpoint]++
}
GOFILE

# Patch GetStats to include idleTimeouts
python3 -c "
content = open('internal/stats/stats.go').read()

old = '''	// Add retry success counts
	if rsMap, ok := s.retrySuccesses[service]; ok {
		for addr, count := range rsMap {
			es, ok := epMap[addr]
			if !ok {
				es = &EndpointStats{Address: addr}
				epMap[addr] = es
			}
			es.RetrySuccesses = count
		}
	}

	var endpoints []EndpointStats'''

new = '''	// Add retry success counts
	if rsMap, ok := s.retrySuccesses[service]; ok {
		for addr, count := range rsMap {
			es, ok := epMap[addr]
			if !ok {
				es = &EndpointStats{Address: addr}
				epMap[addr] = es
			}
			es.RetrySuccesses = count
		}
	}

	// Add idle timeout counts
	if itMap, ok := s.idleTimeouts[service]; ok {
		for addr, count := range itMap {
			es, ok := epMap[addr]
			if !ok {
				es = &EndpointStats{Address: addr}
				epMap[addr] = es
			}
			es.IdleTimeouts = count
		}
	}

	var endpoints []EndpointStats'''

content = content.replace(old, new)
open('internal/stats/stats.go', 'w').write(content)
"

# ---- 8. Add connection tracking and idle timeout to router.go ----
# We need to:
# a) Add a ConnInfo struct and connTracker to Router
# b) Modify handleConnection to track activity + enforce idle timeout
# c) Add GetConnections method

python3 -c "
content = open('internal/router/router.go').read()

# Add time import if not present (it should be from Round 2)
# Add ConnInfo struct and connTracker to Router struct

old_router_struct = '''type Router struct {
	monitor      *health.Monitor
	stats        *stats.StatsCollector
	listeners    map[string]net.Listener
	rateLimiters map[string]*ratelimit.RateLimiter
	stopCh       chan struct{}
	wg           sync.WaitGroup
	connMu       sync.Mutex
	activeConns  map[net.Conn]struct{}
	rlMu         sync.RWMutex
}'''

new_router_struct = '''type ConnInfo struct {
	Endpoint     string
	Client       string
	StartTime    time.Time
	LastActivity time.Time
	BytesIn      *int64
	BytesOut     *int64
	Service      string
	mu           sync.Mutex
}

type Router struct {
	monitor      *health.Monitor
	stats        *stats.StatsCollector
	listeners    map[string]net.Listener
	rateLimiters map[string]*ratelimit.RateLimiter
	stopCh       chan struct{}
	wg           sync.WaitGroup
	connMu       sync.Mutex
	activeConns  map[net.Conn]struct{}
	rlMu         sync.RWMutex
	connTracker  map[string][]*ConnInfo
	ctMu         sync.RWMutex
}'''

content = content.replace(old_router_struct, new_router_struct)

# Initialize connTracker in NewRouter
old_new_router = '''	r := &Router{
		monitor:      mon,
		stats:        sc,
		listeners:    make(map[string]net.Listener),
		rateLimiters: make(map[string]*ratelimit.RateLimiter),
		stopCh:       make(chan struct{}),
		activeConns:  make(map[net.Conn]struct{}),
	}'''

new_new_router = '''	r := &Router{
		monitor:      mon,
		stats:        sc,
		listeners:    make(map[string]net.Listener),
		rateLimiters: make(map[string]*ratelimit.RateLimiter),
		stopCh:       make(chan struct{}),
		activeConns:  make(map[net.Conn]struct{}),
		connTracker:  make(map[string][]*ConnInfo),
	}'''

content = content.replace(old_new_router, new_new_router)

open('internal/router/router.go', 'w').write(content)
"

# Add connection tracking methods and GetConnections
cat >> internal/router/router.go << 'GOEOF'

func (r *Router) addConnInfo(svcName string, ci *ConnInfo) {
	r.ctMu.Lock()
	r.connTracker[svcName] = append(r.connTracker[svcName], ci)
	r.ctMu.Unlock()
}

func (r *Router) removeConnInfo(svcName string, ci *ConnInfo) {
	r.ctMu.Lock()
	conns := r.connTracker[svcName]
	for i, c := range conns {
		if c == ci {
			r.connTracker[svcName] = append(conns[:i], conns[i+1:]...)
			break
		}
	}
	r.ctMu.Unlock()
}

type ConnSnapshot struct {
	Endpoint string `json:"endpoint"`
	Client   string `json:"client"`
	AgeMs    int64  `json:"age_ms"`
	IdleMs   int64  `json:"idle_ms"`
	BytesIn  int64  `json:"bytes_in"`
	BytesOut int64  `json:"bytes_out"`
}

func (r *Router) GetConnections(svcName string) []ConnSnapshot {
	r.ctMu.RLock()
	conns := r.connTracker[svcName]
	r.ctMu.RUnlock()

	now := time.Now()
	var result []ConnSnapshot
	for _, ci := range conns {
		ci.mu.Lock()
		snap := ConnSnapshot{
			Endpoint: ci.Endpoint,
			Client:   ci.Client,
			AgeMs:    now.Sub(ci.StartTime).Milliseconds(),
			IdleMs:   now.Sub(ci.LastActivity).Milliseconds(),
			BytesIn:  atomic.LoadInt64(ci.BytesIn),
			BytesOut: atomic.LoadInt64(ci.BytesOut),
		}
		ci.mu.Unlock()
		result = append(result, snap)
	}
	return result
}
GOEOF

# ---- 9. Rewrite handleConnection to add idle timeout and connection tracking ----
# Replace the existing handleConnection function

python3 -c "
content = open('internal/router/router.go').read()

old_handle = '''func (r *Router) handleConnection(svcName string, svc *health.ServiceHealth, ep *health.EndpointHealth, clientConn net.Conn) {
	defer r.wg.Done()
	r.trackConn(clientConn)
	defer r.untrackConn(clientConn)
	defer clientConn.Close()

	ep.Lock()
	isProbe := ep.CircuitState == health.CircuitHalfOpen && ep.ProbeActive
	atomic.AddInt64(&ep.ActiveConns, 1)
	ep.Unlock()
	defer atomic.AddInt64(&ep.ActiveConns, -1)

	backendConn, err := net.DialTimeout(\"tcp\", ep.Address, 2*time.Second)
	if err != nil {
		// Dial failed
		if isProbe {
			// Probe failed: reopen circuit
			ep.Lock()
			ep.CircuitState = health.CircuitOpen
			ep.CircuitStateTime = time.Now()
			ep.ProbeActive = false
			ep.Unlock()
		}

		// Record failed dial toward circuit breaker
		ep.Lock()
		ep.ConsecFail++
		ep.Unlock()

		rec := &stats.ConnRecord{
			StartTime: time.Now(),
			EndTime:   time.Now(),
			Endpoint:  ep.Address,
			HasError:  true,
		}
		r.stats.RecordConnection(svcName, rec)

		// Retry logic
		svc.RLock()
		maxRetries := svc.MaxRetries
		retryDelayMs := svc.RetryDelayMs
		retryMultiplier := svc.RetryBackoffMultiplier
		retryMaxDelayMs := svc.RetryMaxDelayMs
		svc.RUnlock()

		if maxRetries > 0 {
			lastAddr := ep.Address
			for attempt := 1; attempt <= maxRetries; attempt++ {
				// Exponential backoff delay
				delay := float64(retryDelayMs) * math.Pow(retryMultiplier, float64(attempt-1))
				if delay > float64(retryMaxDelayMs) {
					delay = float64(retryMaxDelayMs)
				}
				time.Sleep(time.Duration(delay) * time.Millisecond)

				// Select a different endpoint
				retryEp := r.selectEndpointExcluding(svcName, svc, lastAddr)
				if retryEp == nil {
					// No other endpoint available, try any
					retryEp = r.selectEndpointExcluding(svcName, svc, \"\")
					if retryEp == nil {
						break
					}
				}

				r.stats.RecordRetry(svcName, retryEp.Address)
				atomic.AddInt64(&retryEp.Retries, 1)

				retryConn, retryErr := net.DialTimeout(\"tcp\", retryEp.Address, 2*time.Second)
				if retryErr != nil {
					// Retry failed — count toward circuit breaker
					retryEp.Lock()
					retryEp.ConsecFail++
					retryEp.Unlock()

					failRec := &stats.ConnRecord{
						StartTime: time.Now(),
						EndTime:   time.Now(),
						Endpoint:  retryEp.Address,
						HasError:  true,
					}
					r.stats.RecordConnection(svcName, failRec)

					lastAddr = retryEp.Address
					continue
				}

				// Retry succeeded
				r.stats.RecordRetrySuccess(svcName, retryEp.Address)
				atomic.AddInt64(&retryEp.RetrySuccesses, 1)
				atomic.AddInt64(&retryEp.ActiveConns, 1)
				r.trackConn(retryConn)

				// Proxy the connection
				retryRec := &stats.ConnRecord{
					StartTime: time.Now(),
					Endpoint:  retryEp.Address,
					Active:    true,
				}
				r.stats.RecordConnection(svcName, retryRec)

				var bytesIn, bytesOut int64
				done := make(chan struct{})

				go func() {
					n, _ := io.Copy(retryConn, clientConn)
					atomic.AddInt64(&bytesIn, n)
					if tc, ok := retryConn.(*net.TCPConn); ok {
						tc.CloseWrite()
					}
					close(done)
				}()

				n, _ := io.Copy(clientConn, retryConn)
				atomic.AddInt64(&bytesOut, n)

				<-done

				retryRec.BytesIn = atomic.LoadInt64(&bytesIn)
				retryRec.BytesOut = atomic.LoadInt64(&bytesOut)
				retryRec.EndTime = time.Now()
				retryRec.Active = false

				r.untrackConn(retryConn)
				retryConn.Close()
				atomic.AddInt64(&retryEp.ActiveConns, -1)
				return
			}
		}

		// All retries exhausted or no retries configured
		return
	}
	r.trackConn(backendConn)
	defer r.untrackConn(backendConn)
	defer backendConn.Close()

	// Dial succeeded
	if isProbe {
		// Probe succeeded: close circuit
		ep.Lock()
		ep.CircuitState = health.CircuitClosed
		ep.ProbeActive = false
		ep.CircuitStateTime = time.Now()
		ep.Unlock()
	}

	rec := &stats.ConnRecord{
		StartTime: time.Now(),
		Endpoint:  ep.Address,
		Active:    true,
	}
	r.stats.RecordConnection(svcName, rec)

	var bytesIn, bytesOut int64
	done := make(chan struct{})

	go func() {
		n, _ := io.Copy(backendConn, clientConn)
		atomic.AddInt64(&bytesIn, n)
		if tc, ok := backendConn.(*net.TCPConn); ok {
			tc.CloseWrite()
		}
		close(done)
	}()

	n, _ := io.Copy(clientConn, backendConn)
	atomic.AddInt64(&bytesOut, n)

	<-done

	rec.BytesIn = atomic.LoadInt64(&bytesIn)
	rec.BytesOut = atomic.LoadInt64(&bytesOut)
	rec.EndTime = time.Now()
	rec.Active = false
}'''

new_handle = '''func (r *Router) proxyWithIdleTimeout(svcName string, svc *health.ServiceHealth, epAddr string, clientConn net.Conn, backendConn net.Conn, rec *stats.ConnRecord) (int64, int64, bool) {
	var bytesIn, bytesOut int64

	now := time.Now()
	ci := &ConnInfo{
		Endpoint:     epAddr,
		Client:       clientConn.RemoteAddr().String(),
		StartTime:    now,
		LastActivity: now,
		BytesIn:      &bytesIn,
		BytesOut:     &bytesOut,
		Service:      svcName,
	}
	r.addConnInfo(svcName, ci)
	defer r.removeConnInfo(svcName, ci)

	// Read idle timeout from service config
	svc.RLock()
	idleTimeoutMs := svc.IdleTimeoutMs
	svc.RUnlock()

	idleTimedOut := false
	idleStopCh := make(chan struct{})

	if idleTimeoutMs > 0 {
		go func() {
			ticker := time.NewTicker(500 * time.Millisecond)
			defer ticker.Stop()
			for {
				select {
				case <-idleStopCh:
					return
				case <-ticker.C:
					ci.mu.Lock()
					lastAct := ci.LastActivity
					ci.mu.Unlock()

					// Re-read in case config was reloaded
					svc.RLock()
					curTimeout := svc.IdleTimeoutMs
					svc.RUnlock()

					if curTimeout > 0 && time.Since(lastAct).Milliseconds() >= int64(curTimeout) {
						idleTimedOut = true
						clientConn.Close()
						backendConn.Close()
						return
					}
				}
			}
		}()
	}

	done := make(chan struct{})

	go func() {
		buf := make([]byte, 32*1024)
		for {
			n, err := clientConn.Read(buf)
			if n > 0 {
				ci.mu.Lock()
				ci.LastActivity = time.Now()
				ci.mu.Unlock()
				backendConn.Write(buf[:n])
				atomic.AddInt64(&bytesIn, int64(n))
			}
			if err != nil {
				if tc, ok := backendConn.(*net.TCPConn); ok {
					tc.CloseWrite()
				}
				break
			}
		}
		close(done)
	}()

	buf := make([]byte, 32*1024)
	for {
		n, err := backendConn.Read(buf)
		if n > 0 {
			ci.mu.Lock()
			ci.LastActivity = time.Now()
			ci.mu.Unlock()
			clientConn.Write(buf[:n])
			atomic.AddInt64(&bytesOut, int64(n))
		}
		if err != nil {
			break
		}
	}

	<-done
	close(idleStopCh)

	rec.BytesIn = atomic.LoadInt64(&bytesIn)
	rec.BytesOut = atomic.LoadInt64(&bytesOut)
	rec.EndTime = time.Now()
	rec.Active = false

	return atomic.LoadInt64(&bytesIn), atomic.LoadInt64(&bytesOut), idleTimedOut
}

func (r *Router) handleConnection(svcName string, svc *health.ServiceHealth, ep *health.EndpointHealth, clientConn net.Conn) {
	defer r.wg.Done()
	r.trackConn(clientConn)
	defer r.untrackConn(clientConn)
	defer clientConn.Close()

	ep.Lock()
	isProbe := ep.CircuitState == health.CircuitHalfOpen && ep.ProbeActive
	atomic.AddInt64(&ep.ActiveConns, 1)
	ep.Unlock()
	defer atomic.AddInt64(&ep.ActiveConns, -1)

	backendConn, err := net.DialTimeout(\"tcp\", ep.Address, 2*time.Second)
	if err != nil {
		// Dial failed
		if isProbe {
			ep.Lock()
			ep.CircuitState = health.CircuitOpen
			ep.CircuitStateTime = time.Now()
			ep.ProbeActive = false
			ep.Unlock()
		}

		ep.Lock()
		ep.ConsecFail++
		ep.Unlock()

		rec := &stats.ConnRecord{
			StartTime: time.Now(),
			EndTime:   time.Now(),
			Endpoint:  ep.Address,
			HasError:  true,
		}
		r.stats.RecordConnection(svcName, rec)

		// Retry logic
		svc.RLock()
		maxRetries := svc.MaxRetries
		retryDelayMs := svc.RetryDelayMs
		retryMultiplier := svc.RetryBackoffMultiplier
		retryMaxDelayMs := svc.RetryMaxDelayMs
		svc.RUnlock()

		if maxRetries > 0 {
			lastAddr := ep.Address
			for attempt := 1; attempt <= maxRetries; attempt++ {
				delay := float64(retryDelayMs) * math.Pow(retryMultiplier, float64(attempt-1))
				if delay > float64(retryMaxDelayMs) {
					delay = float64(retryMaxDelayMs)
				}
				time.Sleep(time.Duration(delay) * time.Millisecond)

				retryEp := r.selectEndpointExcluding(svcName, svc, lastAddr)
				if retryEp == nil {
					retryEp = r.selectEndpointExcluding(svcName, svc, \"\")
					if retryEp == nil {
						break
					}
				}

				r.stats.RecordRetry(svcName, retryEp.Address)
				atomic.AddInt64(&retryEp.Retries, 1)

				retryConn, retryErr := net.DialTimeout(\"tcp\", retryEp.Address, 2*time.Second)
				if retryErr != nil {
					retryEp.Lock()
					retryEp.ConsecFail++
					retryEp.Unlock()

					failRec := &stats.ConnRecord{
						StartTime: time.Now(),
						EndTime:   time.Now(),
						Endpoint:  retryEp.Address,
						HasError:  true,
					}
					r.stats.RecordConnection(svcName, failRec)

					lastAddr = retryEp.Address
					continue
				}

				// Retry succeeded
				r.stats.RecordRetrySuccess(svcName, retryEp.Address)
				atomic.AddInt64(&retryEp.RetrySuccesses, 1)
				atomic.AddInt64(&retryEp.ActiveConns, 1)
				r.trackConn(retryConn)

				retryRec := &stats.ConnRecord{
					StartTime: time.Now(),
					Endpoint:  retryEp.Address,
					Active:    true,
				}
				r.stats.RecordConnection(svcName, retryRec)

				_, _, retryIdleTimedOut := r.proxyWithIdleTimeout(svcName, svc, retryEp.Address, clientConn, retryConn, retryRec)

				if retryIdleTimedOut {
					r.stats.RecordIdleTimeout(svcName, retryEp.Address)
					atomic.AddInt64(&retryEp.IdleTimeouts, 1)
				}

				r.untrackConn(retryConn)
				retryConn.Close()
				atomic.AddInt64(&retryEp.ActiveConns, -1)
				return
			}
		}

		return
	}
	r.trackConn(backendConn)
	defer r.untrackConn(backendConn)
	defer backendConn.Close()

	// Dial succeeded
	if isProbe {
		ep.Lock()
		ep.CircuitState = health.CircuitClosed
		ep.ProbeActive = false
		ep.CircuitStateTime = time.Now()
		ep.Unlock()
	}

	rec := &stats.ConnRecord{
		StartTime: time.Now(),
		Endpoint:  ep.Address,
		Active:    true,
	}
	r.stats.RecordConnection(svcName, rec)

	_, _, wasIdleTimeout := r.proxyWithIdleTimeout(svcName, svc, ep.Address, clientConn, backendConn, rec)

	if wasIdleTimeout {
		r.stats.RecordIdleTimeout(svcName, ep.Address)
		atomic.AddInt64(&ep.IdleTimeouts, 1)
	}
}'''

content = content.replace(old_handle, new_handle)
open('internal/router/router.go', 'w').write(content)
"

# ---- 10. Add idle_timeout_ms to IPC get_service response ----

python3 -c "
content = open('internal/ipc/ipc.go').read()

# Add IdleTimeoutMs to ServiceInfo struct
old = '''type ServiceInfo struct {
	Name       string         \`json:\"name\"\`
	ListenPort int            \`json:\"listen_port\"\`
	Mode       string         \`json:\"routing_mode\"\`
	Endpoints  []EndpointInfo \`json:\"endpoints\"\`
}'''

new = '''type ServiceInfo struct {
	Name          string         \`json:\"name\"\`
	ListenPort    int            \`json:\"listen_port\"\`
	Mode          string         \`json:\"routing_mode\"\`
	IdleTimeoutMs int            \`json:\"idle_timeout_ms\"\`
	Endpoints     []EndpointInfo \`json:\"endpoints\"\`
}'''

content = content.replace(old, new)

# In listServices, set IdleTimeoutMs
old2 = '''	si := ServiceInfo{
			Name:       svc.Name,
			ListenPort: svc.ListenPort,
			Mode:       svc.RoutingMode,
		}
		for _, ep := range svc.Endpoints {'''

# The first occurrence is in listServices
new2 = '''	si := ServiceInfo{
			Name:          svc.Name,
			ListenPort:    svc.ListenPort,
			Mode:          svc.RoutingMode,
			IdleTimeoutMs: svc.IdleTimeoutMs,
		}
		for _, ep := range svc.Endpoints {'''

content = content.replace(old2, new2, 1)

# In getService, set IdleTimeoutMs
old3 = '''	svc.RLock()
	si := ServiceInfo{
		Name:       svc.Name,
		ListenPort: svc.ListenPort,
		Mode:       svc.RoutingMode,
	}
	for _, ep := range svc.Endpoints {
		ep.Lock()
		si.Endpoints = append(si.Endpoints, EndpointInfo{'''

new3 = '''	svc.RLock()
	si := ServiceInfo{
		Name:          svc.Name,
		ListenPort:    svc.ListenPort,
		Mode:          svc.RoutingMode,
		IdleTimeoutMs: svc.IdleTimeoutMs,
	}
	for _, ep := range svc.Endpoints {
		ep.Lock()
		si.Endpoints = append(si.Endpoints, EndpointInfo{'''

content = content.replace(old3, new3)

open('internal/ipc/ipc.go', 'w').write(content)
"

# ---- 11. Add get_connections IPC handler ----
# We need to add the handler and wire it to the router's GetConnections method

python3 -c "
content = open('internal/ipc/ipc.go').read()

# Import the router package - we need a function pointer instead
# Add a getConnections callback to the Server struct

old_server = '''type Server struct {
	monitor       *health.Monitor
	stats         *stats.StatsCollector
	reloadFunc    func() error
	getRateLimiter func(string) *ratelimit.RateLimiter
	setRateLimit  func(string, int, int)
	listener      net.Listener
	sockPath      string
	stopCh        chan struct{}
	wg            sync.WaitGroup
}'''

new_server = '''type Server struct {
	monitor        *health.Monitor
	stats          *stats.StatsCollector
	reloadFunc     func() error
	getRateLimiter func(string) *ratelimit.RateLimiter
	setRateLimit   func(string, int, int)
	getConnections func(string) []ConnSnapshotInfo
	listener       net.Listener
	sockPath       string
	stopCh         chan struct{}
	wg             sync.WaitGroup
}

type ConnSnapshotInfo struct {
	Endpoint string \`json:\"endpoint\"\`
	Client   string \`json:\"client\"\`
	AgeMs    int64  \`json:\"age_ms\"\`
	IdleMs   int64  \`json:\"idle_ms\"\`
	BytesIn  int64  \`json:\"bytes_in\"\`
	BytesOut int64  \`json:\"bytes_out\"\`
}'''

content = content.replace(old_server, new_server)

# Update NewServer signature
old_new = 'func NewServer(sockPath string, mon *health.Monitor, sc *stats.StatsCollector, reloadFunc func() error, getRateLimiter func(string) *ratelimit.RateLimiter, setRateLimit func(string, int, int)) *Server {'
new_new = 'func NewServer(sockPath string, mon *health.Monitor, sc *stats.StatsCollector, reloadFunc func() error, getRateLimiter func(string) *ratelimit.RateLimiter, setRateLimit func(string, int, int), getConnections func(string) []ConnSnapshotInfo) *Server {'

content = content.replace(old_new, new_new)

# Add getConnections to server initialization
old_init = '''		setRateLimit:   setRateLimit,
		sockPath:       sockPath,'''

new_init = '''		setRateLimit:   setRateLimit,
		getConnections: getConnections,
		sockPath:       sockPath,'''

content = content.replace(old_init, new_init)

# Add get_connections case to handleRequest
old_switch = '''	case \"set_rate_limit\":
		name, _ := req.Args[\"name\"].(string)
		rpsF, _ := req.Args[\"rps\"].(float64)
		burstF, _ := req.Args[\"burst\"].(float64)
		rps := int(rpsF)
		burst := int(burstF)
		return s.setRateLimitCmd(name, rps, burst)'''

new_switch = '''	case \"get_connections\":
		name, _ := req.Args[\"name\"].(string)
		return s.getConnectionsCmd(name)
	case \"set_rate_limit\":
		name, _ := req.Args[\"name\"].(string)
		rpsF, _ := req.Args[\"rps\"].(float64)
		burstF, _ := req.Args[\"burst\"].(float64)
		rps := int(rpsF)
		burst := int(burstF)
		return s.setRateLimitCmd(name, rps, burst)'''

content = content.replace(old_switch, new_switch)

open('internal/ipc/ipc.go', 'w').write(content)
"

# Add getConnectionsCmd method
cat >> internal/ipc/ipc.go << 'GOFILE'

func (s *Server) getConnectionsCmd(name string) Response {
	s.monitor.RLock()
	_, ok := s.monitor.Services[name]
	s.monitor.RUnlock()
	if !ok {
		return Response{Status: "error", Data: "service not found"}
	}

	conns := s.getConnections(name)
	return Response{Status: "ok", Data: map[string]interface{}{
		"connections": conns,
	}}
}
GOFILE

# ---- 12. Update meshd main.go to pass getConnections callback ----

python3 -c "
content = open('cmd/meshd/main.go').read()

# Add the router import for ConnSnapshot type (it's already imported)
# Add getConnections callback

old_ipc = '''	ipcSrv := ipc.NewServer(\"/tmp/meshd.sock\", mon, sc, reloadFunc, getRateLimiter, setRateLimit)'''

new_ipc = '''	getConnections := func(name string) []ipc.ConnSnapshotInfo {
		snaps := rtr.GetConnections(name)
		result := make([]ipc.ConnSnapshotInfo, len(snaps))
		for i, s := range snaps {
			result[i] = ipc.ConnSnapshotInfo{
				Endpoint: s.Endpoint,
				Client:   s.Client,
				AgeMs:    s.AgeMs,
				IdleMs:   s.IdleMs,
				BytesIn:  s.BytesIn,
				BytesOut: s.BytesOut,
			}
		}
		return result
	}

	ipcSrv := ipc.NewServer(\"/tmp/meshd.sock\", mon, sc, reloadFunc, getRateLimiter, setRateLimit, getConnections)'''

content = content.replace(old_ipc, new_ipc)

open('cmd/meshd/main.go', 'w').write(content)
"

# ---- 13. Add meshctl connections command ----

python3 -c "
import re
content = open('cmd/meshctl/main.go').read()

# Insert 'connections' case before the 'default:' case (robust against tab/space variations)
connections_case = '''
\tcase \"connections\":
\t\tif len(os.Args) < 3 {
\t\t\tfmt.Fprintf(os.Stderr, \"Usage: meshctl connections <service>\\\\n\")
\t\t\tos.Exit(1)
\t\t}
\t\tdoConnections(os.Args[2])
'''

# Find the default: case and insert before it
default_pattern = re.compile(r'(\n[ \t]*default:)')
m = default_pattern.search(content)
if m:
    content = content[:m.start()] + connections_case + content[m.start():]

open('cmd/meshctl/main.go', 'w').write(content)
"

# Add doConnections function
cat >> cmd/meshctl/main.go << 'GOFILE'

func doConnections(service string) {
	resp, err := sendRequest(Request{
		Cmd: "get_connections",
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

	var data struct {
		Connections []struct {
			Endpoint string `json:"endpoint"`
			Client   string `json:"client"`
			AgeMs    int64  `json:"age_ms"`
			IdleMs   int64  `json:"idle_ms"`
			BytesIn  int64  `json:"bytes_in"`
			BytesOut int64  `json:"bytes_out"`
		} `json:"connections"`
	}
	json.Unmarshal(resp.Data, &data)

	fmt.Printf("%-17s %-21s %-10s %-10s %-10s %s\n", "ENDPOINT", "CLIENT", "AGE_MS", "IDLE_MS", "BYTES_IN", "BYTES_OUT")
	for _, c := range data.Connections {
		fmt.Printf("%-17s %-21s %-10d %-10d %-10d %d\n",
			c.Endpoint, c.Client, c.AgeMs, c.IdleMs, c.BytesIn, c.BytesOut)
	}
}
GOFILE

# ---- 14. Remove unused "io" import from router.go ----
# The new proxyWithIdleTimeout uses manual Read/Write loops instead of io.Copy,
# so the "io" import is no longer used.

python3 -c "
content = open('internal/router/router.go').read()
# Remove the 'io' import line (standalone or in a group)
import re
# Handle both standalone and grouped import
content = re.sub(r'\n\t\"io\"\n', '\n', content)
open('internal/router/router.go', 'w').write(content)
"

cd /app
echo "Building to verify..."
go build ./... 2>&1

echo "Round 3 solution files created successfully"
