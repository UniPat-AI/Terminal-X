#!/bin/bash
set -e

cd /app

# ============================================================
# Round 2 Solution: Per-Service Rate Limiting + Connection Retry
# This script patches the Round 1 code already present in /app/
# ============================================================

mkdir -p internal/ratelimit

# ---- internal/ratelimit/ratelimit.go (NEW FILE) ----
cat > internal/ratelimit/ratelimit.go << 'GOFILE'
package ratelimit

import (
	"sync"
	"sync/atomic"
	"time"
)

type RateLimiter struct {
	mu            sync.Mutex
	tokens        float64
	maxTokens     float64
	rps           float64
	lastRefill    time.Time
	queueDepth    int
	queueTimeout  time.Duration
	currentQueue  int32 // atomic
	rateLimited   int64 // atomic
	queued        int64 // atomic
	queueTimeouts int64 // atomic
}

func NewRateLimiter(rps, burst int, queueDepth int, queueTimeoutMs int) *RateLimiter {
	if rps <= 0 {
		return &RateLimiter{
			rps:          0,
			tokens:       0,
			maxTokens:    0,
			lastRefill:   time.Now(),
			queueDepth:   0,
			queueTimeout: time.Duration(queueTimeoutMs) * time.Millisecond,
		}
	}
	b := burst
	if b <= 0 {
		b = rps
	}
	if queueTimeoutMs <= 0 {
		queueTimeoutMs = 1000
	}
	return &RateLimiter{
		rps:          float64(rps),
		tokens:       float64(b),
		maxTokens:    float64(b),
		lastRefill:   time.Now(),
		queueDepth:   queueDepth,
		queueTimeout: time.Duration(queueTimeoutMs) * time.Millisecond,
	}
}

func (rl *RateLimiter) IsUnlimited() bool {
	rl.mu.Lock()
	defer rl.mu.Unlock()
	return rl.rps <= 0
}

func (rl *RateLimiter) refill() {
	now := time.Now()
	elapsed := now.Sub(rl.lastRefill).Seconds()
	rl.lastRefill = now
	rl.tokens += elapsed * rl.rps
	if rl.tokens > rl.maxTokens {
		rl.tokens = rl.maxTokens
	}
}

func (rl *RateLimiter) Allow() bool {
	if rl.IsUnlimited() {
		return true
	}

	rl.mu.Lock()
	rl.refill()
	if rl.tokens >= 1.0 {
		rl.tokens -= 1.0
		rl.mu.Unlock()
		return true
	}
	rl.mu.Unlock()

	// No tokens available — check if we can queue
	if rl.queueDepth <= 0 {
		atomic.AddInt64(&rl.rateLimited, 1)
		return false
	}

	// Try to enter queue
	current := atomic.AddInt32(&rl.currentQueue, 1)
	if int(current) > rl.queueDepth {
		atomic.AddInt32(&rl.currentQueue, -1)
		atomic.AddInt64(&rl.rateLimited, 1)
		return false
	}

	atomic.AddInt64(&rl.queued, 1)
	defer atomic.AddInt32(&rl.currentQueue, -1)

	// Wait for token with timeout
	deadline := time.After(rl.queueTimeout)
	ticker := time.NewTicker(10 * time.Millisecond)
	defer ticker.Stop()

	for {
		select {
		case <-deadline:
			atomic.AddInt64(&rl.queueTimeouts, 1)
			return false
		case <-ticker.C:
			rl.mu.Lock()
			rl.refill()
			if rl.tokens >= 1.0 {
				rl.tokens -= 1.0
				rl.mu.Unlock()
				return true
			}
			rl.mu.Unlock()
		}
	}
}

func (rl *RateLimiter) UpdateConfig(rps, burst int) {
	rl.mu.Lock()
	defer rl.mu.Unlock()
	if rps <= 0 {
		rl.rps = 0
		rl.tokens = 0
		rl.maxTokens = 0
		return
	}
	b := burst
	if b <= 0 {
		b = rps
	}
	rl.rps = float64(rps)
	rl.maxTokens = float64(b)
	if rl.tokens > rl.maxTokens {
		rl.tokens = rl.maxTokens
	}
}

func (rl *RateLimiter) UpdateQueueConfig(depth int, timeoutMs int) {
	rl.mu.Lock()
	defer rl.mu.Unlock()
	rl.queueDepth = depth
	if timeoutMs <= 0 {
		timeoutMs = 1000
	}
	rl.queueTimeout = time.Duration(timeoutMs) * time.Millisecond
}

type RateLimitStatus struct {
	TokensAvailable float64 `json:"tokens_available"`
	QueueDepth      int     `json:"queue_depth"`
	RateLimited     int64   `json:"rate_limited"`
	Queued          int64   `json:"queued"`
	QueueTimeouts   int64   `json:"queue_timeouts"`
	RPS             float64 `json:"rps"`
	Burst           float64 `json:"burst"`
}

func (rl *RateLimiter) Status() RateLimitStatus {
	rl.mu.Lock()
	rl.refill()
	tokens := rl.tokens
	rps := rl.rps
	maxTokens := rl.maxTokens
	rl.mu.Unlock()

	return RateLimitStatus{
		TokensAvailable: tokens,
		QueueDepth:      int(atomic.LoadInt32(&rl.currentQueue)),
		RateLimited:     atomic.LoadInt64(&rl.rateLimited),
		Queued:          atomic.LoadInt64(&rl.queued),
		QueueTimeouts:   atomic.LoadInt64(&rl.queueTimeouts),
		RPS:             rps,
		Burst:           maxTokens,
	}
}
GOFILE

# ---- internal/config/config.go (REWRITE with new fields) ----
cat > internal/config/config.go << 'GOFILE'
package config

import (
	"github.com/BurntSushi/toml"
)

type GlobalConfig struct {
	HealthIntervalMs        int `toml:"health_interval_ms"`
	UnhealthyThreshold      int `toml:"unhealthy_threshold"`
	HealthyThreshold        int `toml:"healthy_threshold"`
	StatsWindowSec          int `toml:"stats_window_sec"`
	CircuitBreakerThreshold int `toml:"circuit_breaker_threshold"`
	CircuitBreakerTimeoutMs int `toml:"circuit_breaker_timeout_ms"`
}

type Endpoint struct {
	Address     string `toml:"address"`
	Weight      int    `toml:"weight"`
	HealthCheck string `toml:"health_check"`
	HealthPath  string `toml:"health_path,omitempty"`
	HealthCmd   string `toml:"health_cmd,omitempty"`
}

type Service struct {
	Name                      string     `toml:"name"`
	ListenPort                int        `toml:"listen_port"`
	RoutingMode               string     `toml:"routing_mode"`
	DrainTimeoutMs            int        `toml:"drain_timeout_ms"`
	MaxConnectionsPerEndpoint int        `toml:"max_connections_per_endpoint"`
	Endpoint                  []Endpoint `toml:"endpoint"`
	// Rate limiting
	RateLimitRPS          int     `toml:"rate_limit_rps"`
	RateLimitBurst        int     `toml:"rate_limit_burst"`
	RateLimitQueueDepth   int     `toml:"rate_limit_queue_depth"`
	RateLimitQueueTimeoutMs int   `toml:"rate_limit_queue_timeout_ms"`
	// Retry
	MaxRetries             int     `toml:"max_retries"`
	RetryDelayMs           int     `toml:"retry_delay_ms"`
	RetryBackoffMultiplier float64 `toml:"retry_backoff_multiplier"`
	RetryMaxDelayMs        int     `toml:"retry_max_delay_ms"`
}

type Config struct {
	Global  GlobalConfig `toml:"global"`
	Service []Service    `toml:"service"`
}

func LoadConfig(path string) (*Config, error) {
	var cfg Config
	_, err := toml.DecodeFile(path, &cfg)
	if err != nil {
		return nil, err
	}
	// Apply defaults
	for i := range cfg.Service {
		if cfg.Service[i].RetryDelayMs <= 0 {
			cfg.Service[i].RetryDelayMs = 100
		}
		if cfg.Service[i].RetryBackoffMultiplier <= 0 {
			cfg.Service[i].RetryBackoffMultiplier = 2.0
		}
		if cfg.Service[i].RetryMaxDelayMs <= 0 {
			cfg.Service[i].RetryMaxDelayMs = 5000
		}
		if cfg.Service[i].RateLimitQueueTimeoutMs <= 0 {
			cfg.Service[i].RateLimitQueueTimeoutMs = 1000
		}
	}
	return &cfg, nil
}
GOFILE

# ---- internal/health/health.go (REWRITE with rate limit stats + retry config fields) ----
cat > internal/health/health.go << 'GOFILE'
package health

import (
	"fmt"
	"io"
	"net"
	"net/http"
	"os/exec"
	"strings"
	"sync"
	"time"

	"meshrouter/internal/config"
)

type EndpointState string

const (
	StateUnknown   EndpointState = "unknown"
	StateHealthy   EndpointState = "healthy"
	StateUnhealthy EndpointState = "unhealthy"
	StateDraining  EndpointState = "draining"
)

type CircuitState string

const (
	CircuitClosed   CircuitState = "closed"
	CircuitOpen     CircuitState = "open"
	CircuitHalfOpen CircuitState = "half_open"
)

type HealthEvent struct {
	Timestamp   time.Time     `json:"timestamp"`
	Endpoint    string        `json:"endpoint"`
	OldState    EndpointState `json:"old_state"`
	NewState    EndpointState `json:"new_state"`
	CheckResult string        `json:"check_result"`
}

type EndpointHealth struct {
	Address          string
	State            EndpointState
	Weight           int
	OriginalWeight   int
	HealthCheck      string
	HealthPath       string
	HealthCmd        string
	ConsecSuccess    int
	ConsecFail       int
	ActiveConns      int64
	DrainStartTime   time.Time
	CircuitState     CircuitState
	CircuitStateTime time.Time
	ProbeActive      bool
	// Retry stats per endpoint
	Retries        int64
	RetrySuccesses int64
	mu             sync.Mutex
}

type ServiceHealth struct {
	Name                      string
	ListenPort                int
	RoutingMode               string
	DrainTimeoutMs            int
	MaxConnectionsPerEndpoint int
	Endpoints                 []*EndpointHealth
	HealthLog                 []HealthEvent
	RRIndex                   int
	RRCounter                 int
	// Rate limiting config
	RateLimitRPS              int
	RateLimitBurst            int
	RateLimitQueueDepth       int
	RateLimitQueueTimeoutMs   int
	// Retry config
	MaxRetries                int
	RetryDelayMs              int
	RetryBackoffMultiplier    float64
	RetryMaxDelayMs           int
	mu                        sync.RWMutex
}

type Monitor struct {
	Services   map[string]*ServiceHealth
	GlobalCfg  config.GlobalConfig
	ConfigPath string
	stopCh     chan struct{}
	mu         sync.RWMutex
}

func NewMonitor(cfg *config.Config, configPath string) *Monitor {
	m := &Monitor{
		Services:   make(map[string]*ServiceHealth),
		GlobalCfg:  cfg.Global,
		ConfigPath: configPath,
		stopCh:     make(chan struct{}),
	}
	for _, svc := range cfg.Service {
		sh := &ServiceHealth{
			Name:                      svc.Name,
			ListenPort:                svc.ListenPort,
			RoutingMode:               svc.RoutingMode,
			DrainTimeoutMs:            svc.DrainTimeoutMs,
			MaxConnectionsPerEndpoint: svc.MaxConnectionsPerEndpoint,
			HealthLog:                 make([]HealthEvent, 0),
			RateLimitRPS:              svc.RateLimitRPS,
			RateLimitBurst:            svc.RateLimitBurst,
			RateLimitQueueDepth:       svc.RateLimitQueueDepth,
			RateLimitQueueTimeoutMs:   svc.RateLimitQueueTimeoutMs,
			MaxRetries:                svc.MaxRetries,
			RetryDelayMs:              svc.RetryDelayMs,
			RetryBackoffMultiplier:    svc.RetryBackoffMultiplier,
			RetryMaxDelayMs:           svc.RetryMaxDelayMs,
		}
		for _, ep := range svc.Endpoint {
			sh.Endpoints = append(sh.Endpoints, &EndpointHealth{
				Address:          ep.Address,
				State:            StateUnknown,
				Weight:           ep.Weight,
				OriginalWeight:   ep.Weight,
				HealthCheck:      ep.HealthCheck,
				HealthPath:       ep.HealthPath,
				HealthCmd:        ep.HealthCmd,
				CircuitState:     CircuitClosed,
				CircuitStateTime: time.Now(),
			})
		}
		m.Services[svc.Name] = sh
	}
	return m
}

func (m *Monitor) Start() {
	interval := time.Duration(m.GlobalCfg.HealthIntervalMs) * time.Millisecond
	ticker := time.NewTicker(interval)
	defer ticker.Stop()

	for {
		select {
		case <-m.stopCh:
			return
		case <-ticker.C:
			m.checkAll()
			m.checkCircuitTimeouts()
		}
	}
}

func (m *Monitor) Stop() {
	close(m.stopCh)
}

func (m *Monitor) checkAll() {
	m.mu.RLock()
	defer m.mu.RUnlock()

	for _, svc := range m.Services {
		svc.mu.RLock()
		eps := make([]*EndpointHealth, len(svc.Endpoints))
		copy(eps, svc.Endpoints)
		svc.mu.RUnlock()

		for _, ep := range eps {
			ep.mu.Lock()
			if ep.State == StateDraining {
				ep.mu.Unlock()
				continue
			}
			ep.mu.Unlock()
			go m.checkEndpoint(svc, ep)
		}
	}
}

func (m *Monitor) checkEndpoint(svc *ServiceHealth, ep *EndpointHealth) {
	ep.mu.Lock()
	hc := ep.HealthCheck
	hp := ep.HealthPath
	hcmd := ep.HealthCmd
	addr := ep.Address
	ep.mu.Unlock()

	ok := false
	result := "fail"
	switch hc {
	case "tcp":
		ok = checkTCP(addr)
	case "http":
		ok = checkHTTP(addr, hp)
	case "exec":
		ok = checkExec(hcmd)
	}
	if ok {
		result = "success"
	}

	ep.mu.Lock()
	defer ep.mu.Unlock()

	oldState := ep.State

	if ok {
		ep.ConsecFail = 0
		ep.ConsecSuccess++
		if (ep.State == StateUnknown || ep.State == StateUnhealthy) && ep.ConsecSuccess >= m.GlobalCfg.HealthyThreshold {
			ep.State = StateHealthy
			ep.ConsecSuccess = 0
			svc.mu.Lock()
			svc.HealthLog = append(svc.HealthLog, HealthEvent{
				Timestamp:   time.Now(),
				Endpoint:    ep.Address,
				OldState:    oldState,
				NewState:    ep.State,
				CheckResult: result,
			})
			if len(svc.HealthLog) > 1000 {
				svc.HealthLog = svc.HealthLog[len(svc.HealthLog)-1000:]
			}
			svc.mu.Unlock()
		}
	} else {
		ep.ConsecSuccess = 0
		ep.ConsecFail++
		if ep.State == StateHealthy && ep.ConsecFail >= m.GlobalCfg.UnhealthyThreshold {
			ep.State = StateUnhealthy
			ep.ConsecFail = 0
			// Circuit breaker: open on transition to unhealthy
			ep.CircuitState = CircuitOpen
			ep.CircuitStateTime = time.Now()
			svc.mu.Lock()
			svc.HealthLog = append(svc.HealthLog, HealthEvent{
				Timestamp:   time.Now(),
				Endpoint:    ep.Address,
				OldState:    oldState,
				NewState:    ep.State,
				CheckResult: result,
			})
			if len(svc.HealthLog) > 1000 {
				svc.HealthLog = svc.HealthLog[len(svc.HealthLog)-1000:]
			}
			svc.mu.Unlock()
		}
	}
}

func (m *Monitor) checkCircuitTimeouts() {
	m.mu.RLock()
	defer m.mu.RUnlock()

	timeout := time.Duration(m.GlobalCfg.CircuitBreakerTimeoutMs) * time.Millisecond

	for _, svc := range m.Services {
		svc.mu.RLock()
		eps := make([]*EndpointHealth, len(svc.Endpoints))
		copy(eps, svc.Endpoints)
		svc.mu.RUnlock()

		for _, ep := range eps {
			ep.mu.Lock()
			if ep.CircuitState == CircuitOpen && time.Since(ep.CircuitStateTime) >= timeout {
				ep.CircuitState = CircuitHalfOpen
				ep.CircuitStateTime = time.Now()
			}
			ep.mu.Unlock()
		}
	}
}

func (m *Monitor) DrainEndpoint(svcName, addr string) error {
	m.mu.RLock()
	svc, ok := m.Services[svcName]
	m.mu.RUnlock()
	if !ok {
		return fmt.Errorf("service not found: %s", svcName)
	}

	svc.mu.RLock()
	eps := make([]*EndpointHealth, len(svc.Endpoints))
	copy(eps, svc.Endpoints)
	svc.mu.RUnlock()

	for _, ep := range eps {
		if ep.Address == addr {
			ep.mu.Lock()
			oldState := ep.State
			ep.State = StateDraining
			ep.DrainStartTime = time.Now()
			ep.mu.Unlock()

			svc.mu.Lock()
			svc.HealthLog = append(svc.HealthLog, HealthEvent{
				Timestamp:   time.Now(),
				Endpoint:    addr,
				OldState:    oldState,
				NewState:    StateDraining,
				CheckResult: "manual_drain",
			})
			if len(svc.HealthLog) > 1000 {
				svc.HealthLog = svc.HealthLog[len(svc.HealthLog)-1000:]
			}
			svc.mu.Unlock()
			return nil
		}
	}
	return fmt.Errorf("endpoint not found: %s", addr)
}

func (m *Monitor) SetWeight(svcName, addr string, weight int) error {
	m.mu.RLock()
	svc, ok := m.Services[svcName]
	m.mu.RUnlock()
	if !ok {
		return fmt.Errorf("service not found: %s", svcName)
	}

	svc.mu.RLock()
	eps := make([]*EndpointHealth, len(svc.Endpoints))
	copy(eps, svc.Endpoints)
	svc.mu.RUnlock()

	for _, ep := range eps {
		if ep.Address == addr {
			ep.mu.Lock()
			ep.Weight = weight
			ep.mu.Unlock()
			return nil
		}
	}
	return fmt.Errorf("endpoint not found: %s", addr)
}

func (m *Monitor) ResetCircuitBreaker(svcName, addr string) error {
	m.mu.RLock()
	svc, ok := m.Services[svcName]
	m.mu.RUnlock()
	if !ok {
		return fmt.Errorf("service not found: %s", svcName)
	}

	svc.mu.RLock()
	eps := make([]*EndpointHealth, len(svc.Endpoints))
	copy(eps, svc.Endpoints)
	svc.mu.RUnlock()

	for _, ep := range eps {
		if ep.Address == addr {
			ep.mu.Lock()
			ep.CircuitState = CircuitClosed
			ep.ProbeActive = false
			ep.CircuitStateTime = time.Now()
			ep.mu.Unlock()
			return nil
		}
	}
	return fmt.Errorf("endpoint not found: %s", addr)
}

func (m *Monitor) ReloadConfig() error {
	cfg, err := config.LoadConfig(m.ConfigPath)
	if err != nil {
		return fmt.Errorf("failed to load config: %v", err)
	}

	m.mu.Lock()
	defer m.mu.Unlock()

	// Update global config
	m.GlobalCfg = cfg.Global

	// Build a set of new service names
	newSvcNames := make(map[string]bool)
	for _, svc := range cfg.Service {
		newSvcNames[svc.Name] = true
	}

	// Remove services not in new config
	for name := range m.Services {
		if !newSvcNames[name] {
			delete(m.Services, name)
		}
	}

	// Add or update services
	for _, svcCfg := range cfg.Service {
		existing, ok := m.Services[svcCfg.Name]
		if !ok {
			// New service
			sh := &ServiceHealth{
				Name:                      svcCfg.Name,
				ListenPort:                svcCfg.ListenPort,
				RoutingMode:               svcCfg.RoutingMode,
				DrainTimeoutMs:            svcCfg.DrainTimeoutMs,
				MaxConnectionsPerEndpoint: svcCfg.MaxConnectionsPerEndpoint,
				HealthLog:                 make([]HealthEvent, 0),
				RateLimitRPS:              svcCfg.RateLimitRPS,
				RateLimitBurst:            svcCfg.RateLimitBurst,
				RateLimitQueueDepth:       svcCfg.RateLimitQueueDepth,
				RateLimitQueueTimeoutMs:   svcCfg.RateLimitQueueTimeoutMs,
				MaxRetries:                svcCfg.MaxRetries,
				RetryDelayMs:              svcCfg.RetryDelayMs,
				RetryBackoffMultiplier:    svcCfg.RetryBackoffMultiplier,
				RetryMaxDelayMs:           svcCfg.RetryMaxDelayMs,
			}
			for _, ep := range svcCfg.Endpoint {
				sh.Endpoints = append(sh.Endpoints, &EndpointHealth{
					Address:          ep.Address,
					State:            StateUnknown,
					Weight:           ep.Weight,
					OriginalWeight:   ep.Weight,
					HealthCheck:      ep.HealthCheck,
					HealthPath:       ep.HealthPath,
					HealthCmd:        ep.HealthCmd,
					CircuitState:     CircuitClosed,
					CircuitStateTime: time.Now(),
				})
			}
			m.Services[svcCfg.Name] = sh
		} else {
			// Update existing service
			existing.mu.Lock()
			existing.ListenPort = svcCfg.ListenPort
			existing.RoutingMode = svcCfg.RoutingMode
			existing.DrainTimeoutMs = svcCfg.DrainTimeoutMs
			existing.MaxConnectionsPerEndpoint = svcCfg.MaxConnectionsPerEndpoint
			existing.RateLimitRPS = svcCfg.RateLimitRPS
			existing.RateLimitBurst = svcCfg.RateLimitBurst
			existing.RateLimitQueueDepth = svcCfg.RateLimitQueueDepth
			existing.RateLimitQueueTimeoutMs = svcCfg.RateLimitQueueTimeoutMs
			existing.MaxRetries = svcCfg.MaxRetries
			existing.RetryDelayMs = svcCfg.RetryDelayMs
			existing.RetryBackoffMultiplier = svcCfg.RetryBackoffMultiplier
			existing.RetryMaxDelayMs = svcCfg.RetryMaxDelayMs

			// Build map of new endpoints
			newEpMap := make(map[string]config.Endpoint)
			for _, ep := range svcCfg.Endpoint {
				newEpMap[ep.Address] = ep
			}

			// Update or remove existing endpoints
			var kept []*EndpointHealth
			for _, ep := range existing.Endpoints {
				ep.mu.Lock()
				if newCfg, found := newEpMap[ep.Address]; found {
					// Update
					ep.Weight = newCfg.Weight
					ep.HealthCheck = newCfg.HealthCheck
					ep.HealthPath = newCfg.HealthPath
					ep.HealthCmd = newCfg.HealthCmd
					// Preserve State, CircuitState, ActiveConns, etc.
					ep.mu.Unlock()
					kept = append(kept, ep)
					delete(newEpMap, ep.Address)
				} else {
					// Removed
					ep.mu.Unlock()
				}
			}

			// Add new endpoints
			for _, epCfg := range newEpMap {
				kept = append(kept, &EndpointHealth{
					Address:          epCfg.Address,
					State:            StateUnknown,
					Weight:           epCfg.Weight,
					OriginalWeight:   epCfg.Weight,
					HealthCheck:      epCfg.HealthCheck,
					HealthPath:       epCfg.HealthPath,
					HealthCmd:        epCfg.HealthCmd,
					CircuitState:     CircuitClosed,
					CircuitStateTime: time.Now(),
				})
			}

			existing.Endpoints = kept
			existing.mu.Unlock()
		}
	}

	return nil
}

func checkTCP(addr string) bool {
	conn, err := net.DialTimeout("tcp", addr, 1*time.Second)
	if err != nil {
		return false
	}
	conn.Close()
	return true
}

func checkHTTP(addr, path string) bool {
	client := &http.Client{Timeout: 2 * time.Second}
	resp, err := client.Get(fmt.Sprintf("http://%s%s", addr, path))
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return false
	}
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return false
	}
	return strings.Contains(strings.ToLower(string(body)), "ok")
}

func checkExec(cmd string) bool {
	c := exec.Command("sh", "-c", cmd)
	c.Stdout = nil
	c.Stderr = nil
	err := c.Start()
	if err != nil {
		return false
	}
	done := make(chan error, 1)
	go func() { done <- c.Wait() }()
	select {
	case err := <-done:
		return err == nil
	case <-time.After(3 * time.Second):
		c.Process.Kill()
		return false
	}
}
GOFILE

# ---- internal/health/accessors.go (UNCHANGED) ----
cat > internal/health/accessors.go << 'GOFILE'
package health

func (s *ServiceHealth) RLock() {
	s.mu.RLock()
}

func (s *ServiceHealth) RUnlock() {
	s.mu.RUnlock()
}

func (s *ServiceHealth) Lock() {
	s.mu.Lock()
}

func (s *ServiceHealth) Unlock() {
	s.mu.Unlock()
}

func (e *EndpointHealth) Lock() {
	e.mu.Lock()
}

func (e *EndpointHealth) Unlock() {
	e.mu.Unlock()
}
GOFILE

# ---- internal/health/monitor_accessors.go (UNCHANGED) ----
cat > internal/health/monitor_accessors.go << 'GOFILE'
package health

func (m *Monitor) RLock() {
	m.mu.RLock()
}

func (m *Monitor) RUnlock() {
	m.mu.RUnlock()
}

func (m *Monitor) Lock() {
	m.mu.Lock()
}

func (m *Monitor) Unlock() {
	m.mu.Unlock()
}
GOFILE

# ---- internal/stats/stats.go (REWRITE with retry stats) ----
cat > internal/stats/stats.go << 'GOFILE'
package stats

import (
	"sync"
	"time"
)

type ConnRecord struct {
	StartTime time.Time
	EndTime   time.Time
	BytesIn   int64
	BytesOut  int64
	Endpoint  string
	Active    bool
	HasError  bool
}

type StatsCollector struct {
	records        map[string][]*ConnRecord
	rejections     map[string]map[string]int64
	retries        map[string]map[string]int64
	retrySuccesses map[string]map[string]int64
	windowSec      int
	mu             sync.RWMutex
}

func NewStatsCollector(windowSec int) *StatsCollector {
	return &StatsCollector{
		records:        make(map[string][]*ConnRecord),
		rejections:     make(map[string]map[string]int64),
		retries:        make(map[string]map[string]int64),
		retrySuccesses: make(map[string]map[string]int64),
		windowSec:      windowSec,
	}
}

func (s *StatsCollector) RecordConnection(service string, rec *ConnRecord) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.records[service] = append(s.records[service], rec)
}

func (s *StatsCollector) RecordRejection(service, endpoint string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.rejections[service] == nil {
		s.rejections[service] = make(map[string]int64)
	}
	s.rejections[service][endpoint]++
}

func (s *StatsCollector) RecordRetry(service, endpoint string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.retries[service] == nil {
		s.retries[service] = make(map[string]int64)
	}
	s.retries[service][endpoint]++
}

func (s *StatsCollector) RecordRetrySuccess(service, endpoint string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.retrySuccesses[service] == nil {
		s.retrySuccesses[service] = make(map[string]int64)
	}
	s.retrySuccesses[service][endpoint]++
}

type EndpointStats struct {
	Address             string  `json:"address"`
	TotalConnections    int     `json:"total_connections"`
	ActiveConnections   int     `json:"active_connections"`
	BytesIn             int64   `json:"bytes_in"`
	BytesOut            int64   `json:"bytes_out"`
	AvgLatencyMs        float64 `json:"avg_latency_ms"`
	Errors              int     `json:"errors"`
	RejectedConnections int64   `json:"rejected_connections"`
	Retries             int64   `json:"retries"`
	RetrySuccesses      int64   `json:"retry_successes"`
}

type ServiceStats struct {
	Service   string          `json:"service"`
	WindowSec int             `json:"window_sec"`
	Endpoints []EndpointStats `json:"endpoints"`
}

func (s *StatsCollector) GetStats(service string) ServiceStats {
	s.mu.RLock()
	defer s.mu.RUnlock()

	cutoff := time.Now().Add(-time.Duration(s.windowSec) * time.Second)
	epMap := make(map[string]*EndpointStats)
	epLatencies := make(map[string][]float64)

	for _, rec := range s.records[service] {
		if rec.StartTime.Before(cutoff) && !rec.Active {
			continue
		}
		es, ok := epMap[rec.Endpoint]
		if !ok {
			es = &EndpointStats{Address: rec.Endpoint}
			epMap[rec.Endpoint] = es
		}
		es.TotalConnections++
		if rec.Active {
			es.ActiveConnections++
		}
		es.BytesIn += rec.BytesIn
		es.BytesOut += rec.BytesOut
		if rec.HasError {
			es.Errors++
		}
		if !rec.Active && !rec.EndTime.IsZero() {
			lat := rec.EndTime.Sub(rec.StartTime).Seconds() * 1000
			epLatencies[rec.Endpoint] = append(epLatencies[rec.Endpoint], lat)
		}
	}

	// Add rejection counts
	if rejMap, ok := s.rejections[service]; ok {
		for addr, count := range rejMap {
			es, ok := epMap[addr]
			if !ok {
				es = &EndpointStats{Address: addr}
				epMap[addr] = es
			}
			es.RejectedConnections = count
		}
	}

	// Add retry counts
	if retryMap, ok := s.retries[service]; ok {
		for addr, count := range retryMap {
			es, ok := epMap[addr]
			if !ok {
				es = &EndpointStats{Address: addr}
				epMap[addr] = es
			}
			es.Retries = count
		}
	}

	// Add retry success counts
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

	var endpoints []EndpointStats
	for addr, es := range epMap {
		lats := epLatencies[addr]
		if len(lats) > 0 {
			sum := 0.0
			for _, l := range lats {
				sum += l
			}
			es.AvgLatencyMs = sum / float64(len(lats))
		}
		endpoints = append(endpoints, *es)
	}

	return ServiceStats{
		Service:   service,
		WindowSec: s.windowSec,
		Endpoints: endpoints,
	}
}

func (s *StatsCollector) Cleanup() {
	s.mu.Lock()
	defer s.mu.Unlock()
	cutoff := time.Now().Add(-time.Duration(s.windowSec*2) * time.Second)
	for svc, recs := range s.records {
		var kept []*ConnRecord
		for _, r := range recs {
			if r.Active || r.StartTime.After(cutoff) {
				kept = append(kept, r)
			}
		}
		s.records[svc] = kept
	}
}
GOFILE

# ---- internal/router/router.go (REWRITE with rate limiting + retry) ----
cat > internal/router/router.go << 'GOFILE'
package router

import (
	"fmt"
	"io"
	"math"
	"net"
	"sync"
	"sync/atomic"
	"time"

	"meshrouter/internal/health"
	"meshrouter/internal/ratelimit"
	"meshrouter/internal/stats"
)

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
}

func NewRouter(mon *health.Monitor, sc *stats.StatsCollector) *Router {
	r := &Router{
		monitor:      mon,
		stats:        sc,
		listeners:    make(map[string]net.Listener),
		rateLimiters: make(map[string]*ratelimit.RateLimiter),
		stopCh:       make(chan struct{}),
		activeConns:  make(map[net.Conn]struct{}),
	}
	// Initialize rate limiters from config
	mon.RLock()
	for name, svc := range mon.Services {
		svc.RLock()
		rl := ratelimit.NewRateLimiter(svc.RateLimitRPS, svc.RateLimitBurst, svc.RateLimitQueueDepth, svc.RateLimitQueueTimeoutMs)
		r.rateLimiters[name] = rl
		svc.RUnlock()
	}
	mon.RUnlock()
	return r
}

func (r *Router) GetRateLimiter(svcName string) *ratelimit.RateLimiter {
	r.rlMu.RLock()
	defer r.rlMu.RUnlock()
	return r.rateLimiters[svcName]
}

func (r *Router) SetRateLimit(svcName string, rps, burst int) {
	r.rlMu.Lock()
	defer r.rlMu.Unlock()
	rl, ok := r.rateLimiters[svcName]
	if ok {
		rl.UpdateConfig(rps, burst)
	} else {
		r.rateLimiters[svcName] = ratelimit.NewRateLimiter(rps, burst, 0, 1000)
	}
}

func (r *Router) UpdateRateLimiters() {
	r.monitor.RLock()
	defer r.monitor.RUnlock()

	r.rlMu.Lock()
	defer r.rlMu.Unlock()

	for name, svc := range r.monitor.Services {
		svc.RLock()
		rps := svc.RateLimitRPS
		burst := svc.RateLimitBurst
		qd := svc.RateLimitQueueDepth
		qt := svc.RateLimitQueueTimeoutMs
		svc.RUnlock()

		rl, ok := r.rateLimiters[name]
		if ok {
			rl.UpdateConfig(rps, burst)
			rl.UpdateQueueConfig(qd, qt)
		} else {
			r.rateLimiters[name] = ratelimit.NewRateLimiter(rps, burst, qd, qt)
		}
	}
}

func (r *Router) trackConn(c net.Conn) {
	r.connMu.Lock()
	r.activeConns[c] = struct{}{}
	r.connMu.Unlock()
}

func (r *Router) untrackConn(c net.Conn) {
	r.connMu.Lock()
	delete(r.activeConns, c)
	r.connMu.Unlock()
}

func (r *Router) Start() error {
	r.monitor.RLock()
	defer r.monitor.RUnlock()
	for name, svc := range r.monitor.Services {
		ln, err := net.Listen("tcp", fmt.Sprintf(":%d", svc.ListenPort))
		if err != nil {
			return fmt.Errorf("failed to listen on port %d for %s: %v", svc.ListenPort, name, err)
		}
		r.listeners[name] = ln
		r.wg.Add(1)
		go r.acceptLoop(name, svc, ln)
	}
	return nil
}

func (r *Router) StopAccepting() {
	close(r.stopCh)
	for _, ln := range r.listeners {
		ln.Close()
	}
}

func (r *Router) Stop() {
	// Force close all tracked connections to unblock io.Copy goroutines
	r.connMu.Lock()
	for c := range r.activeConns {
		c.Close()
	}
	r.connMu.Unlock()
	r.wg.Wait()
}

func (r *Router) UpdateListeners() {
	r.monitor.RLock()
	currentServices := make(map[string]*health.ServiceHealth)
	for name, svc := range r.monitor.Services {
		currentServices[name] = svc
	}
	r.monitor.RUnlock()

	// Close listeners for removed services
	for name, ln := range r.listeners {
		if _, ok := currentServices[name]; !ok {
			ln.Close()
			delete(r.listeners, name)
		}
	}

	// Start listeners for new services
	for name, svc := range currentServices {
		if _, ok := r.listeners[name]; !ok {
			ln, err := net.Listen("tcp", fmt.Sprintf(":%d", svc.ListenPort))
			if err != nil {
				continue
			}
			r.listeners[name] = ln
			r.wg.Add(1)
			go r.acceptLoop(name, svc, ln)
		}
	}

	// Update rate limiters
	r.UpdateRateLimiters()
}

func (r *Router) acceptLoop(svcName string, svc *health.ServiceHealth, ln net.Listener) {
	defer r.wg.Done()
	for {
		conn, err := ln.Accept()
		if err != nil {
			select {
			case <-r.stopCh:
				return
			default:
				return
			}
		}
		r.wg.Add(1)
		go r.routeConnection(svcName, svc, conn)
	}
}

func (r *Router) routeConnection(svcName string, svc *health.ServiceHealth, conn net.Conn) {
	// Rate limiting check runs in per-connection goroutine so queue
	// blocking does not stall the accept loop.
	rl := r.GetRateLimiter(svcName)
	if rl != nil && !rl.Allow() {
		conn.Close()
		r.wg.Done()
		return
	}

	ep := r.selectEndpoint(svcName, svc)
	if ep == nil {
		conn.Close()
		r.wg.Done()
		return
	}
	// handleConnection has defer r.wg.Done()
	r.handleConnection(svcName, svc, ep, conn)
}

func (r *Router) selectEndpoint(svcName string, svc *health.ServiceHealth) *health.EndpointHealth {
	svc.RLock()
	eps := make([]*health.EndpointHealth, len(svc.Endpoints))
	copy(eps, svc.Endpoints)
	mode := svc.RoutingMode
	maxConns := svc.MaxConnectionsPerEndpoint
	svc.RUnlock()

	var eligible []*health.EndpointHealth
	var halfOpen []*health.EndpointHealth
	var atCapacity []*health.EndpointHealth

	for _, ep := range eps {
		ep.Lock()
		state := ep.State
		circuit := ep.CircuitState
		weight := ep.Weight
		active := ep.ActiveConns
		probeActive := ep.ProbeActive
		ep.Unlock()

		if state != health.StateHealthy || weight <= 0 {
			continue
		}

		switch circuit {
		case health.CircuitClosed:
			if active < int64(maxConns) {
				eligible = append(eligible, ep)
			} else {
				atCapacity = append(atCapacity, ep)
			}
		case health.CircuitHalfOpen:
			if !probeActive && active < int64(maxConns) {
				halfOpen = append(halfOpen, ep)
			}
		}
		// CircuitOpen endpoints are excluded entirely
	}

	if len(eligible) > 0 {
		switch mode {
		case "weighted-round-robin":
			return r.selectWRR(svc, eligible)
		case "least-connections":
			return r.selectLeastConn(eligible)
		default:
			return eligible[0]
		}
	}

	if len(halfOpen) > 0 {
		// Atomically select first half-open endpoint for probe
		for _, ep := range halfOpen {
			ep.Lock()
			if ep.CircuitState == health.CircuitHalfOpen && !ep.ProbeActive &&
				ep.State == health.StateHealthy && ep.Weight > 0 &&
				ep.ActiveConns < int64(maxConns) {
				ep.ProbeActive = true
				ep.Unlock()
				return ep
			}
			ep.Unlock()
		}
	}

	// No eligible or half-open endpoints available
	if len(atCapacity) > 0 {
		r.stats.RecordRejection(svcName, atCapacity[0].Address)
	}
	return nil
}

func (r *Router) selectEndpointExcluding(svcName string, svc *health.ServiceHealth, exclude string) *health.EndpointHealth {
	svc.RLock()
	eps := make([]*health.EndpointHealth, len(svc.Endpoints))
	copy(eps, svc.Endpoints)
	mode := svc.RoutingMode
	maxConns := svc.MaxConnectionsPerEndpoint
	svc.RUnlock()

	var eligible []*health.EndpointHealth

	for _, ep := range eps {
		ep.Lock()
		state := ep.State
		circuit := ep.CircuitState
		weight := ep.Weight
		active := ep.ActiveConns
		addr := ep.Address
		ep.Unlock()

		if addr == exclude {
			continue
		}

		if weight <= 0 {
			continue
		}

		// For retry, we allow healthy+closed endpoints, and also allow
		// endpoints that are not fully healthy but circuit is closed
		// (the router will test connectivity via dial)
		if (state == health.StateHealthy || state == health.StateUnknown) && circuit == health.CircuitClosed {
			if active < int64(maxConns) {
				eligible = append(eligible, ep)
			}
		}
	}

	if len(eligible) == 0 {
		return nil
	}

	switch mode {
	case "weighted-round-robin":
		// Simple pick for retry: just pick first eligible different from exclude
		return eligible[0]
	case "least-connections":
		return r.selectLeastConn(eligible)
	default:
		return eligible[0]
	}
}

func (r *Router) selectWRR(svc *health.ServiceHealth, eligible []*health.EndpointHealth) *health.EndpointHealth {
	svc.Lock()
	defer svc.Unlock()

	totalWeight := 0
	for _, ep := range eligible {
		ep.Lock()
		totalWeight += ep.Weight
		ep.Unlock()
	}
	if totalWeight == 0 {
		return nil
	}

	for i := 0; i < totalWeight; i++ {
		idx := svc.RRIndex % len(eligible)
		ep := eligible[idx]
		ep.Lock()
		w := ep.Weight
		ep.Unlock()
		svc.RRCounter++
		if svc.RRCounter >= w {
			svc.RRCounter = 0
			svc.RRIndex++
		}
		return ep
	}
	return eligible[0]
}

func (r *Router) selectLeastConn(eligible []*health.EndpointHealth) *health.EndpointHealth {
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

	backendConn, err := net.DialTimeout("tcp", ep.Address, 2*time.Second)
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
					retryEp = r.selectEndpointExcluding(svcName, svc, "")
					if retryEp == nil {
						break
					}
				}

				r.stats.RecordRetry(svcName, retryEp.Address)
				atomic.AddInt64(&retryEp.Retries, 1)

				retryConn, retryErr := net.DialTimeout("tcp", retryEp.Address, 2*time.Second)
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
}
GOFILE

# ---- internal/ipc/ipc.go (REWRITE with new commands) ----
cat > internal/ipc/ipc.go << 'GOFILE'
package ipc

import (
	"bufio"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"sync"
	"time"

	"meshrouter/internal/health"
	"meshrouter/internal/ratelimit"
	"meshrouter/internal/stats"
)

type Request struct {
	Cmd  string                 `json:"cmd"`
	Args map[string]interface{} `json:"args,omitempty"`
}

type Response struct {
	Status string      `json:"status"`
	Data   interface{} `json:"data,omitempty"`
}

type Server struct {
	monitor       *health.Monitor
	stats         *stats.StatsCollector
	reloadFunc    func() error
	getRateLimiter func(string) *ratelimit.RateLimiter
	setRateLimit  func(string, int, int)
	listener      net.Listener
	sockPath      string
	stopCh        chan struct{}
	wg            sync.WaitGroup
}

func NewServer(sockPath string, mon *health.Monitor, sc *stats.StatsCollector, reloadFunc func() error, getRateLimiter func(string) *ratelimit.RateLimiter, setRateLimit func(string, int, int)) *Server {
	return &Server{
		monitor:        mon,
		stats:          sc,
		reloadFunc:     reloadFunc,
		getRateLimiter: getRateLimiter,
		setRateLimit:   setRateLimit,
		sockPath:       sockPath,
		stopCh:         make(chan struct{}),
	}
}

func (s *Server) Start() error {
	os.Remove(s.sockPath)
	ln, err := net.Listen("unix", s.sockPath)
	if err != nil {
		return err
	}
	s.listener = ln
	s.wg.Add(1)
	go s.acceptLoop()
	return nil
}

func (s *Server) Stop() {
	close(s.stopCh)
	s.listener.Close()
	s.wg.Wait()
	os.Remove(s.sockPath)
}

func (s *Server) acceptLoop() {
	defer s.wg.Done()
	for {
		conn, err := s.listener.Accept()
		if err != nil {
			select {
			case <-s.stopCh:
				return
			default:
				continue
			}
		}
		s.wg.Add(1)
		go s.handleConn(conn)
	}
}

func (s *Server) handleConn(conn net.Conn) {
	defer s.wg.Done()
	defer conn.Close()

	scanner := bufio.NewScanner(conn)
	for scanner.Scan() {
		line := scanner.Text()
		var req Request
		if err := json.Unmarshal([]byte(line), &req); err != nil {
			s.sendResponse(conn, Response{Status: "error", Data: "invalid request"})
			continue
		}
		resp := s.handleRequest(req)
		s.sendResponse(conn, resp)
	}
}

func (s *Server) sendResponse(conn net.Conn, resp Response) {
	data, _ := json.Marshal(resp)
	data = append(data, '\n')
	conn.Write(data)
}

type EndpointInfo struct {
	Address      string `json:"address"`
	State        string `json:"state"`
	Weight       int    `json:"weight"`
	ActiveConns  int64  `json:"active_connections"`
	CircuitState string `json:"circuit_state"`
}

type ServiceInfo struct {
	Name       string         `json:"name"`
	ListenPort int            `json:"listen_port"`
	Mode       string         `json:"routing_mode"`
	Endpoints  []EndpointInfo `json:"endpoints"`
}

func (s *Server) handleRequest(req Request) Response {
	switch req.Cmd {
	case "list_services":
		return s.listServices()
	case "get_service":
		name, _ := req.Args["name"].(string)
		return s.getService(name)
	case "get_stats":
		name, _ := req.Args["name"].(string)
		return s.getStats(name)
	case "set_weight":
		name, _ := req.Args["name"].(string)
		addr, _ := req.Args["address"].(string)
		weightF, _ := req.Args["weight"].(float64)
		weight := int(weightF)
		return s.setWeight(name, addr, weight)
	case "drain_endpoint":
		name, _ := req.Args["name"].(string)
		addr, _ := req.Args["address"].(string)
		return s.drainEndpoint(name, addr)
	case "get_health_log":
		name, _ := req.Args["name"].(string)
		lastNF, _ := req.Args["last_n"].(float64)
		lastN := int(lastNF)
		if lastN <= 0 {
			lastN = 20
		}
		return s.getHealthLog(name, lastN)
	case "resolve":
		name, _ := req.Args["name"].(string)
		return s.resolve(name)
	case "get_circuit_breakers":
		name, _ := req.Args["name"].(string)
		return s.getCircuitBreakers(name)
	case "reset_circuit_breaker":
		name, _ := req.Args["name"].(string)
		addr, _ := req.Args["address"].(string)
		return s.resetCircuitBreaker(name, addr)
	case "reload_config":
		return s.reloadConfig()
	case "get_rate_limit_status":
		name, _ := req.Args["name"].(string)
		return s.getRateLimitStatus(name)
	case "set_rate_limit":
		name, _ := req.Args["name"].(string)
		rpsF, _ := req.Args["rps"].(float64)
		burstF, _ := req.Args["burst"].(float64)
		rps := int(rpsF)
		burst := int(burstF)
		return s.setRateLimitCmd(name, rps, burst)
	default:
		return Response{Status: "error", Data: fmt.Sprintf("unknown command: %s", req.Cmd)}
	}
}

func (s *Server) listServices() Response {
	s.monitor.RLock()
	svcs := make(map[string]*health.ServiceHealth)
	for name, svc := range s.monitor.Services {
		svcs[name] = svc
	}
	s.monitor.RUnlock()

	var services []ServiceInfo
	for _, svc := range svcs {
		svc.RLock()
		si := ServiceInfo{
			Name:       svc.Name,
			ListenPort: svc.ListenPort,
			Mode:       svc.RoutingMode,
		}
		for _, ep := range svc.Endpoints {
			ep.Lock()
			si.Endpoints = append(si.Endpoints, EndpointInfo{
				Address:      ep.Address,
				State:        string(ep.State),
				Weight:       ep.Weight,
				ActiveConns:  ep.ActiveConns,
				CircuitState: string(ep.CircuitState),
			})
			ep.Unlock()
		}
		svc.RUnlock()
		services = append(services, si)
	}
	return Response{Status: "ok", Data: services}
}

func (s *Server) getService(name string) Response {
	s.monitor.RLock()
	svc, ok := s.monitor.Services[name]
	s.monitor.RUnlock()
	if !ok {
		return Response{Status: "error", Data: "service not found"}
	}
	svc.RLock()
	si := ServiceInfo{
		Name:       svc.Name,
		ListenPort: svc.ListenPort,
		Mode:       svc.RoutingMode,
	}
	for _, ep := range svc.Endpoints {
		ep.Lock()
		si.Endpoints = append(si.Endpoints, EndpointInfo{
			Address:      ep.Address,
			State:        string(ep.State),
			Weight:       ep.Weight,
			ActiveConns:  ep.ActiveConns,
			CircuitState: string(ep.CircuitState),
		})
		ep.Unlock()
	}
	svc.RUnlock()
	return Response{Status: "ok", Data: si}
}

func (s *Server) getStats(name string) Response {
	s.monitor.RLock()
	svc, ok := s.monitor.Services[name]
	s.monitor.RUnlock()
	if !ok {
		return Response{Status: "error", Data: "service not found"}
	}
	st := s.stats.GetStats(name)
	if st.Endpoints == nil {
		st.Endpoints = []stats.EndpointStats{}
	}
	seen := make(map[string]struct{}, len(st.Endpoints))
	for _, epStats := range st.Endpoints {
		seen[epStats.Address] = struct{}{}
	}
	svc.RLock()
	for _, ep := range svc.Endpoints {
		if _, ok := seen[ep.Address]; ok {
			continue
		}
		st.Endpoints = append(st.Endpoints, stats.EndpointStats{
			Address: ep.Address,
		})
	}
	svc.RUnlock()
	return Response{Status: "ok", Data: st}
}

func (s *Server) setWeight(name, addr string, weight int) Response {
	err := s.monitor.SetWeight(name, addr, weight)
	if err != nil {
		return Response{Status: "error", Data: err.Error()}
	}
	return Response{Status: "ok"}
}

func (s *Server) drainEndpoint(name, addr string) Response {
	err := s.monitor.DrainEndpoint(name, addr)
	if err != nil {
		return Response{Status: "error", Data: err.Error()}
	}
	return Response{Status: "ok"}
}

func (s *Server) getHealthLog(name string, lastN int) Response {
	s.monitor.RLock()
	svc, ok := s.monitor.Services[name]
	s.monitor.RUnlock()
	if !ok {
		return Response{Status: "error", Data: "service not found"}
	}
	svc.RLock()
	defer svc.RUnlock()
	log := svc.HealthLog
	if len(log) > lastN {
		log = log[len(log)-lastN:]
	}
	// Return a copy
	result := make([]health.HealthEvent, len(log))
	copy(result, log)
	return Response{Status: "ok", Data: result}
}

func (s *Server) resolve(name string) Response {
	s.monitor.RLock()
	svc, ok := s.monitor.Services[name]
	s.monitor.RUnlock()
	if !ok {
		return Response{Status: "error", Data: "service not found"}
	}

	svc.RLock()
	eps := make([]*health.EndpointHealth, len(svc.Endpoints))
	copy(eps, svc.Endpoints)
	mode := svc.RoutingMode
	maxConns := svc.MaxConnectionsPerEndpoint
	svc.RUnlock()

	var eligible []*health.EndpointHealth
	var halfOpen []*health.EndpointHealth

	for _, ep := range eps {
		ep.Lock()
		state := ep.State
		circuit := ep.CircuitState
		weight := ep.Weight
		active := ep.ActiveConns
		ep.Unlock()

		if state != health.StateHealthy || weight <= 0 {
			continue
		}

		switch circuit {
		case health.CircuitClosed:
			if active < int64(maxConns) {
				eligible = append(eligible, ep)
			}
		case health.CircuitHalfOpen:
			if active < int64(maxConns) {
				halfOpen = append(halfOpen, ep)
			}
		}
	}

	if len(eligible) > 0 {
		switch mode {
		case "least-connections":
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
			return Response{Status: "ok", Data: best.Address}
		default:
			// Read-only: pick based on current RR state without advancing
			svc.RLock()
			idx := svc.RRIndex % len(eligible)
			svc.RUnlock()
			ep := eligible[idx]
			ep.Lock()
			addr := ep.Address
			ep.Unlock()
			return Response{Status: "ok", Data: addr}
		}
	}

	if len(halfOpen) > 0 {
		ep := halfOpen[0]
		ep.Lock()
		addr := ep.Address
		ep.Unlock()
		return Response{Status: "ok", Data: addr}
	}

	return Response{Status: "error", Data: "no healthy endpoints"}
}

type CircuitBreakerInfo struct {
	Address        string `json:"address"`
	CircuitState   string `json:"circuit_state"`
	ConsecFailures int    `json:"consecutive_failures"`
	TimeInStateMs  int64  `json:"time_in_state_ms"`
	ProbeActive    bool   `json:"probe_active"`
}

func (s *Server) getCircuitBreakers(name string) Response {
	s.monitor.RLock()
	svc, ok := s.monitor.Services[name]
	s.monitor.RUnlock()
	if !ok {
		return Response{Status: "error", Data: "service not found"}
	}

	svc.RLock()
	eps := make([]*health.EndpointHealth, len(svc.Endpoints))
	copy(eps, svc.Endpoints)
	svc.RUnlock()

	var result []CircuitBreakerInfo
	for _, ep := range eps {
		ep.Lock()
		info := CircuitBreakerInfo{
			Address:        ep.Address,
			CircuitState:   string(ep.CircuitState),
			ConsecFailures: ep.ConsecFail,
			TimeInStateMs:  time.Since(ep.CircuitStateTime).Milliseconds(),
			ProbeActive:    ep.ProbeActive,
		}
		ep.Unlock()
		result = append(result, info)
	}
	return Response{Status: "ok", Data: result}
}

func (s *Server) resetCircuitBreaker(name, addr string) Response {
	err := s.monitor.ResetCircuitBreaker(name, addr)
	if err != nil {
		return Response{Status: "error", Data: err.Error()}
	}
	return Response{Status: "ok"}
}

func (s *Server) reloadConfig() Response {
	if s.reloadFunc == nil {
		return Response{Status: "error", Data: "reload not configured"}
	}
	err := s.reloadFunc()
	if err != nil {
		return Response{Status: "error", Data: err.Error()}
	}
	return Response{Status: "ok"}
}

func (s *Server) getRateLimitStatus(name string) Response {
	s.monitor.RLock()
	_, ok := s.monitor.Services[name]
	s.monitor.RUnlock()
	if !ok {
		return Response{Status: "error", Data: "service not found"}
	}

	rl := s.getRateLimiter(name)
	if rl == nil {
		return Response{Status: "ok", Data: map[string]interface{}{
			"tokens_available": 0,
			"queue_depth":      0,
			"rate_limited":     0,
			"queued":           0,
			"queue_timeouts":   0,
		}}
	}
	status := rl.Status()
	return Response{Status: "ok", Data: status}
}

func (s *Server) setRateLimitCmd(name string, rps, burst int) Response {
	s.monitor.RLock()
	_, ok := s.monitor.Services[name]
	s.monitor.RUnlock()
	if !ok {
		return Response{Status: "error", Data: "service not found"}
	}

	s.setRateLimit(name, rps, burst)
	return Response{Status: "ok"}
}
GOFILE

# ---- cmd/meshd/main.go (REWRITE with rate limiter integration) ----
cat > cmd/meshd/main.go << 'GOFILE'
package main

import (
	"flag"
	"fmt"
	"os"
	"os/signal"
	"syscall"
	"time"

	"meshrouter/internal/config"
	"meshrouter/internal/health"
	"meshrouter/internal/ipc"
	"meshrouter/internal/router"
	"meshrouter/internal/stats"
)

func main() {
	configPath := flag.String("config", "/app/config/services.toml", "path to services config")
	flag.Parse()

	cfg, err := config.LoadConfig(*configPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "failed to load config: %v\n", err)
		os.Exit(1)
	}

	mon := health.NewMonitor(cfg, *configPath)
	sc := stats.NewStatsCollector(cfg.Global.StatsWindowSec)
	rtr := router.NewRouter(mon, sc)

	reloadFunc := func() error {
		err := mon.ReloadConfig()
		if err != nil {
			return err
		}
		rtr.UpdateListeners()
		return nil
	}

	getRateLimiter := func(name string) *ratelimit.RateLimiter {
		return rtr.GetRateLimiter(name)
	}

	setRateLimit := func(name string, rps, burst int) {
		rtr.SetRateLimit(name, rps, burst)
	}

	ipcSrv := ipc.NewServer("/tmp/meshd.sock", mon, sc, reloadFunc, getRateLimiter, setRateLimit)

	// Start IPC server
	if err := ipcSrv.Start(); err != nil {
		fmt.Fprintf(os.Stderr, "failed to start IPC server: %v\n", err)
		os.Exit(1)
	}

	// Start router
	if err := rtr.Start(); err != nil {
		fmt.Fprintf(os.Stderr, "failed to start router: %v\n", err)
		os.Exit(1)
	}

	// Start health monitor
	go mon.Start()

	fmt.Println("meshd started")

	// Wait for signal
	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP)

	for {
		sig := <-sigCh
		if sig == syscall.SIGHUP {
			fmt.Println("reloading configuration...")
			if err := reloadFunc(); err != nil {
				fmt.Fprintf(os.Stderr, "reload failed: %v\n", err)
			} else {
				fmt.Println("configuration reloaded")
			}
			continue
		}
		// SIGTERM or SIGINT
		break
	}

	fmt.Println("shutting down...")

	// Graceful shutdown: stop accepting new connections
	mon.Stop()
	rtr.StopAccepting()

	// Wait for drain timeouts
	maxDrain := 0
	for _, svc := range cfg.Service {
		if svc.DrainTimeoutMs > maxDrain {
			maxDrain = svc.DrainTimeoutMs
		}
	}
	time.Sleep(time.Duration(maxDrain) * time.Millisecond)

	// Force close remaining connections
	rtr.Stop()

	ipcSrv.Stop()
	fmt.Println("meshd stopped")
}
GOFILE

# Fix: cmd/meshd/main.go needs ratelimit import
cat > cmd/meshd/main.go << 'GOFILE'
package main

import (
	"flag"
	"fmt"
	"os"
	"os/signal"
	"syscall"
	"time"

	"meshrouter/internal/config"
	"meshrouter/internal/health"
	"meshrouter/internal/ipc"
	"meshrouter/internal/ratelimit"
	"meshrouter/internal/router"
	"meshrouter/internal/stats"
)

func main() {
	configPath := flag.String("config", "/app/config/services.toml", "path to services config")
	flag.Parse()

	cfg, err := config.LoadConfig(*configPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "failed to load config: %v\n", err)
		os.Exit(1)
	}

	mon := health.NewMonitor(cfg, *configPath)
	sc := stats.NewStatsCollector(cfg.Global.StatsWindowSec)
	rtr := router.NewRouter(mon, sc)

	reloadFunc := func() error {
		err := mon.ReloadConfig()
		if err != nil {
			return err
		}
		rtr.UpdateListeners()
		return nil
	}

	getRateLimiter := func(name string) *ratelimit.RateLimiter {
		return rtr.GetRateLimiter(name)
	}

	setRateLimit := func(name string, rps, burst int) {
		rtr.SetRateLimit(name, rps, burst)
	}

	ipcSrv := ipc.NewServer("/tmp/meshd.sock", mon, sc, reloadFunc, getRateLimiter, setRateLimit)

	// Start IPC server
	if err := ipcSrv.Start(); err != nil {
		fmt.Fprintf(os.Stderr, "failed to start IPC server: %v\n", err)
		os.Exit(1)
	}

	// Start router
	if err := rtr.Start(); err != nil {
		fmt.Fprintf(os.Stderr, "failed to start router: %v\n", err)
		os.Exit(1)
	}

	// Start health monitor
	go mon.Start()

	fmt.Println("meshd started")

	// Wait for signal
	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP)

	for {
		sig := <-sigCh
		if sig == syscall.SIGHUP {
			fmt.Println("reloading configuration...")
			if err := reloadFunc(); err != nil {
				fmt.Fprintf(os.Stderr, "reload failed: %v\n", err)
			} else {
				fmt.Println("configuration reloaded")
			}
			continue
		}
		// SIGTERM or SIGINT
		break
	}

	fmt.Println("shutting down...")

	// Graceful shutdown: stop accepting new connections
	mon.Stop()
	rtr.StopAccepting()

	// Wait for drain timeouts
	maxDrain := 0
	for _, svc := range cfg.Service {
		if svc.DrainTimeoutMs > maxDrain {
			maxDrain = svc.DrainTimeoutMs
		}
	}
	time.Sleep(time.Duration(maxDrain) * time.Millisecond)

	// Force close remaining connections
	rtr.Stop()

	ipcSrv.Stop()
	fmt.Println("meshd stopped")
}
GOFILE

# Suppress unused import warnings - health and config are used transitively
# but we need the explicit import for ratelimit
# Actually the _ import is not needed since we use ratelimit.RateLimiter directly

# ---- cmd/meshctl/main.go (REWRITE with new commands) ----
cat > cmd/meshctl/main.go << 'GOFILE'
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"strconv"
)

const sockPath = "/tmp/meshd.sock"

type Request struct {
	Cmd  string                 `json:"cmd"`
	Args map[string]interface{} `json:"args,omitempty"`
}

type Response struct {
	Status string          `json:"status"`
	Data   json.RawMessage `json:"data,omitempty"`
}

func sendRequest(req Request) (*Response, error) {
	conn, err := net.Dial("unix", sockPath)
	if err != nil {
		return nil, fmt.Errorf("cannot connect to meshd: %v", err)
	}
	defer conn.Close()

	data, _ := json.Marshal(req)
	data = append(data, '\n')
	conn.Write(data)

	scanner := bufio.NewScanner(conn)
	if scanner.Scan() {
		var resp Response
		if err := json.Unmarshal(scanner.Bytes(), &resp); err != nil {
			return nil, fmt.Errorf("invalid response: %v", err)
		}
		return &resp, nil
	}
	return nil, fmt.Errorf("no response from meshd")
}

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintf(os.Stderr, "Usage: meshctl <command> [args]\n")
		os.Exit(1)
	}

	cmd := os.Args[1]
	switch cmd {
	case "status":
		doStatus()
	case "stats":
		if len(os.Args) < 3 {
			fmt.Fprintf(os.Stderr, "Usage: meshctl stats <service>\n")
			os.Exit(1)
		}
		doStats(os.Args[2])
	case "set-weight":
		if len(os.Args) < 5 {
			fmt.Fprintf(os.Stderr, "Usage: meshctl set-weight <service> <endpoint> <weight>\n")
			os.Exit(1)
		}
		w, err := strconv.Atoi(os.Args[4])
		if err != nil {
			fmt.Fprintf(os.Stderr, "invalid weight: %s\n", os.Args[4])
			os.Exit(1)
		}
		doSetWeight(os.Args[2], os.Args[3], w)
	case "drain":
		if len(os.Args) < 4 {
			fmt.Fprintf(os.Stderr, "Usage: meshctl drain <service> <endpoint>\n")
			os.Exit(1)
		}
		doDrain(os.Args[2], os.Args[3])
	case "health-log":
		if len(os.Args) < 3 {
			fmt.Fprintf(os.Stderr, "Usage: meshctl health-log <service> [--last N]\n")
			os.Exit(1)
		}
		lastN := 20
		svc := os.Args[2]
		for i := 3; i < len(os.Args); i++ {
			if os.Args[i] == "--last" && i+1 < len(os.Args) {
				n, err := strconv.Atoi(os.Args[i+1])
				if err == nil {
					lastN = n
				}
			}
		}
		doHealthLog(svc, lastN)
	case "resolve":
		if len(os.Args) < 3 {
			fmt.Fprintf(os.Stderr, "Usage: meshctl resolve <service>\n")
			os.Exit(1)
		}
		doResolve(os.Args[2])
	case "circuits":
		if len(os.Args) < 3 {
			fmt.Fprintf(os.Stderr, "Usage: meshctl circuits <service>\n")
			os.Exit(1)
		}
		doCircuits(os.Args[2])
	case "reset-circuit":
		if len(os.Args) < 4 {
			fmt.Fprintf(os.Stderr, "Usage: meshctl reset-circuit <service> <endpoint>\n")
			os.Exit(1)
		}
		doResetCircuit(os.Args[2], os.Args[3])
	case "reload":
		doReload()
	case "rate-limit":
		if len(os.Args) < 3 {
			fmt.Fprintf(os.Stderr, "Usage: meshctl rate-limit <service>\n")
			os.Exit(1)
		}
		doRateLimit(os.Args[2])
	case "set-rate-limit":
		if len(os.Args) < 5 {
			fmt.Fprintf(os.Stderr, "Usage: meshctl set-rate-limit <service> <rps> <burst>\n")
			os.Exit(1)
		}
		rps, err := strconv.Atoi(os.Args[3])
		if err != nil {
			fmt.Fprintf(os.Stderr, "invalid rps: %s\n", os.Args[3])
			os.Exit(1)
		}
		burst, err := strconv.Atoi(os.Args[4])
		if err != nil {
			fmt.Fprintf(os.Stderr, "invalid burst: %s\n", os.Args[4])
			os.Exit(1)
		}
		doSetRateLimit(os.Args[2], rps, burst)
	default:
		fmt.Fprintf(os.Stderr, "unknown command: %s\n", cmd)
		os.Exit(1)
	}
}

func doStatus() {
	resp, err := sendRequest(Request{Cmd: "list_services"})
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
	if resp.Status != "ok" {
		fmt.Fprintf(os.Stderr, "error: %s\n", string(resp.Data))
		os.Exit(1)
	}

	var services []struct {
		Name      string `json:"name"`
		Endpoints []struct {
			Address      string `json:"address"`
			State        string `json:"state"`
			Weight       int    `json:"weight"`
			ActiveConns  int64  `json:"active_connections"`
			CircuitState string `json:"circuit_state"`
		} `json:"endpoints"`
	}
	json.Unmarshal(resp.Data, &services)

	fmt.Printf("%-14s %-17s %-10s %-7s %-11s %s\n", "SERVICE", "ENDPOINT", "STATE", "WEIGHT", "CIRCUIT", "ACTIVE")
	for _, svc := range services {
		for _, ep := range svc.Endpoints {
			fmt.Printf("%-14s %-17s %-10s %-7d %-11s %d\n",
				svc.Name, ep.Address, ep.State, ep.Weight, ep.CircuitState, ep.ActiveConns)
		}
	}
}

func doStats(service string) {
	resp, err := sendRequest(Request{Cmd: "get_stats", Args: map[string]interface{}{"name": service}})
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
	if resp.Status != "ok" {
		fmt.Fprintf(os.Stderr, "error: %s\n", string(resp.Data))
		os.Exit(1)
	}

	var formatted interface{}
	json.Unmarshal(resp.Data, &formatted)
	out, _ := json.MarshalIndent(formatted, "", "  ")
	fmt.Println(string(out))
}

func doSetWeight(service, endpoint string, weight int) {
	resp, err := sendRequest(Request{
		Cmd: "set_weight",
		Args: map[string]interface{}{
			"name":    service,
			"address": endpoint,
			"weight":  weight,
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
	fmt.Println("OK")
}

func doDrain(service, endpoint string) {
	resp, err := sendRequest(Request{
		Cmd: "drain_endpoint",
		Args: map[string]interface{}{
			"name":    service,
			"address": endpoint,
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
	fmt.Println("OK")
}

func doHealthLog(service string, lastN int) {
	resp, err := sendRequest(Request{
		Cmd: "get_health_log",
		Args: map[string]interface{}{
			"name":   service,
			"last_n": lastN,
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

	var events interface{}
	json.Unmarshal(resp.Data, &events)
	out, _ := json.MarshalIndent(events, "", "  ")
	fmt.Println(string(out))
}

func doResolve(service string) {
	resp, err := sendRequest(Request{
		Cmd: "resolve",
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

	var addr string
	json.Unmarshal(resp.Data, &addr)
	fmt.Println(addr)
}

func doCircuits(service string) {
	resp, err := sendRequest(Request{
		Cmd: "get_circuit_breakers",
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

	var breakers []struct {
		Address        string `json:"address"`
		CircuitState   string `json:"circuit_state"`
		ConsecFailures int    `json:"consecutive_failures"`
		TimeInStateMs  int64  `json:"time_in_state_ms"`
		ProbeActive    bool   `json:"probe_active"`
	}
	json.Unmarshal(resp.Data, &breakers)

	fmt.Printf("%-17s %-11s %-9s %-17s %s\n", "ENDPOINT", "CIRCUIT", "FAILURES", "TIME_IN_STATE_MS", "PROBE")
	for _, cb := range breakers {
		fmt.Printf("%-17s %-11s %-9d %-17d %v\n",
			cb.Address, cb.CircuitState, cb.ConsecFailures, cb.TimeInStateMs, cb.ProbeActive)
	}
}

func doResetCircuit(service, endpoint string) {
	resp, err := sendRequest(Request{
		Cmd: "reset_circuit_breaker",
		Args: map[string]interface{}{
			"name":    service,
			"address": endpoint,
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
	fmt.Println("OK")
}

func doReload() {
	resp, err := sendRequest(Request{Cmd: "reload_config"})
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
	if resp.Status != "ok" {
		fmt.Fprintf(os.Stderr, "error: %s\n", string(resp.Data))
		os.Exit(1)
	}
	fmt.Println("OK")
}

func doRateLimit(service string) {
	resp, err := sendRequest(Request{
		Cmd: "get_rate_limit_status",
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
		TokensAvailable float64 `json:"tokens_available"`
		QueueDepth      int     `json:"queue_depth"`
		RateLimited     int64   `json:"rate_limited"`
		Queued          int64   `json:"queued"`
		QueueTimeouts   int64   `json:"queue_timeouts"`
		RPS             float64 `json:"rps"`
		Burst           float64 `json:"burst"`
	}
	json.Unmarshal(resp.Data, &data)

	fmt.Printf("%-14s %-7s %-7s %-10s %-8s %-14s %s\n", "SERVICE", "RPS", "BURST", "TOKENS", "QUEUED", "RATE_LIMITED", "QUEUE_TIMEOUTS")
	fmt.Printf("%-14s %-7.0f %-7.0f %-10.1f %-8d %-14d %d\n",
		service, data.RPS, data.Burst, data.TokensAvailable, data.QueueDepth, data.RateLimited, data.QueueTimeouts)
}

func doSetRateLimit(service string, rps, burst int) {
	resp, err := sendRequest(Request{
		Cmd: "set_rate_limit",
		Args: map[string]interface{}{
			"name":  service,
			"rps":   rps,
			"burst": burst,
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
	fmt.Println("OK")
}
GOFILE

# Build to verify
cd /app
go build ./... 2>&1 || true

echo "Round 2 solution files created successfully"
