#!/bin/bash
set -e

# Round 6: Add rate limiting to authentication endpoints
# Creates ratelimit.go and modifies middleware.go + main.go
# Preserves ALL prior middleware: bodySizeLimitMiddleware (R3),
# securityHeadersMiddleware (R5), authMiddleware (R1), loggingMiddleware (R1)

cd /app

# Create the new ratelimit.go file
cat > ratelimit.go << 'GOEOF'
package main

import (
	"net"
	"sync"
	"time"
)

// RateLimiter implements a simple in-memory sliding window rate limiter.
// It tracks request timestamps per IP and rejects requests that exceed
// the configured limit within the window duration.
type RateLimiter struct {
	mu      sync.Mutex
	windows map[string][]time.Time
	limit   int
	window  time.Duration
}

// NewRateLimiter creates a rate limiter that allows `limit` requests
// per `window` duration per unique key (IP address).
func NewRateLimiter(limit int, window time.Duration) *RateLimiter {
	return &RateLimiter{
		windows: make(map[string][]time.Time),
		limit:   limit,
		window:  window,
	}
}

// Allow checks whether a request from the given IP is within the rate limit.
// It cleans up expired entries and returns true if the request is allowed.
func (rl *RateLimiter) Allow(ip string) bool {
	rl.mu.Lock()
	defer rl.mu.Unlock()

	now := time.Now()
	cutoff := now.Add(-rl.window)

	// Clean up expired timestamps
	timestamps := rl.windows[ip]
	valid := make([]time.Time, 0, len(timestamps))
	for _, t := range timestamps {
		if t.After(cutoff) {
			valid = append(valid, t)
		}
	}

	if len(valid) >= rl.limit {
		rl.windows[ip] = valid
		return false
	}

	rl.windows[ip] = append(valid, now)
	return true
}

// extractIP extracts the IP address from a RemoteAddr string,
// stripping the port portion.
func extractIP(remoteAddr string) string {
	host, _, err := net.SplitHostPort(remoteAddr)
	if err != nil {
		return remoteAddr
	}
	return host
}
GOEOF

# Rewrite middleware.go with ALL prior changes preserved:
# - Round 3: bodySizeLimitMiddleware (10 MB default, MaxModelSizeMB for uploads)
# - Round 5: securityHeadersMiddleware (nosniff, DENY, HSTS, conditional Cache-Control)
# - Original: authMiddleware, loggingMiddleware
# - Round 6 (this): rate limiting singletons + rate limit checks in authMiddleware
cat > middleware.go << 'GOEOF'
package main

import (
	"log"
	"net/http"
	"strings"
	"time"
)

const defaultMaxBodySize = 10 << 20 // 10 MB

// Rate limiters for auth endpoints (package-level singletons)
var (
	loginRateLimiter    = NewRateLimiter(5, 60*time.Second)
	registerRateLimiter = NewRateLimiter(3, 60*time.Second)
)

// bodySizeLimitMiddleware enforces request body size limits.
// The multipart upload endpoint gets the configured max_model_size_mb limit;
// all other endpoints get a 10 MB default.
func bodySizeLimitMiddleware(state *AppState, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Body != nil && r.ContentLength != 0 {
			limit := int64(defaultMaxBodySize)
			// Allow larger bodies for the multipart version upload endpoint
			if strings.HasSuffix(r.URL.Path, "/versions") && r.Method == "POST" &&
				strings.HasPrefix(r.URL.Path, "/api/v1/models/") {
				limit = int64(state.Config.MaxModelSizeMB) << 20
			}
			r.Body = http.MaxBytesReader(w, r.Body, limit)
		}
		next.ServeHTTP(w, r)
	})
}

// securityHeadersMiddleware adds security response headers to every response.
func securityHeadersMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("X-Frame-Options", "DENY")
		w.Header().Set("Strict-Transport-Security", "max-age=63072000; includeSubDomains")

		// Add Cache-Control: no-store for auth and admin endpoints
		if strings.HasPrefix(r.URL.Path, "/api/v1/auth/") || strings.HasPrefix(r.URL.Path, "/api/v1/admin/") {
			w.Header().Set("Cache-Control", "no-store")
		}

		next.ServeHTTP(w, r)
	})
}

func authMiddleware(state *AppState, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		path := r.URL.Path

		// Skip auth for health and login
		if path == "/api/v1/health" {
			next.ServeHTTP(w, r)
			return
		}

		// Rate limit and skip auth for login
		if path == "/api/v1/auth/login" {
			clientIP := extractIP(r.RemoteAddr)
			if !loginRateLimiter.Allow(clientIP) {
				writeError(w, 429, "rate limit exceeded")
				return
			}
			next.ServeHTTP(w, r)
			return
		}

		// Registration: rate limit, then allow unauthenticated if no users exist
		if path == "/api/v1/auth/register" {
			clientIP := extractIP(r.RemoteAddr)
			if !registerRateLimiter.Allow(clientIP) {
				writeError(w, 429, "rate limit exceeded")
				return
			}
			state.mu.RLock()
			hasUsers := len(state.Users) > 0
			state.mu.RUnlock()
			if !hasUsers {
				next.ServeHTTP(w, r)
				return
			}
		}

		authHeader := r.Header.Get("Authorization")
		if authHeader == "" {
			writeError(w, 401, "authorization required")
			return
		}

		parts := strings.SplitN(authHeader, " ", 2)
		if len(parts) != 2 || parts[0] != "Bearer" {
			writeError(w, 401, "invalid authorization format")
			return
		}

		user, err := state.AuthenticateByKey(parts[1])
		if err != nil {
			writeError(w, 401, "invalid api key")
			return
		}

		// Check role permissions
		if IsAdminOnly(path) && user.Role != "admin" {
			writeError(w, 403, "admin access required")
			return
		}

		if !CheckPermission(user.Role, r.Method) {
			writeError(w, 403, "insufficient permissions")
			return
		}

		// Store user info in request context via header (simple approach)
		r.Header.Set("X-User-ID", user.ID)
		r.Header.Set("X-User-Name", user.Username)
		r.Header.Set("X-User-Role", user.Role)

		next.ServeHTTP(w, r)
	})
}

func loggingMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		next.ServeHTTP(w, r)
		log.Printf("%s %s %s %v", r.Method, r.URL.Path, r.RemoteAddr, time.Since(start))
	})
}
GOEOF

# Update main.go to chain ALL middleware including bodySizeLimitMiddleware
cat > main.go << 'GOEOF'
package main

import (
	"context"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"
)

func main() {
	configPath := "/app/data/config.json"
	cfg, err := LoadConfig(configPath)
	if err != nil {
		log.Fatalf("Failed to load config: %v", err)
	}

	os.MkdirAll(cfg.DataDir, 0755)
	os.MkdirAll(cfg.ModelStorageDir, 0755)

	state := NewAppState(cfg)
	if err := state.LoadState(); err != nil {
		log.Printf("Warning: failed to load state: %v", err)
	}

	mux := http.NewServeMux()
	setupRoutes(mux, state)

	// Middleware chain: security headers -> body size limit -> logging -> auth -> routes
	handler := securityHeadersMiddleware(bodySizeLimitMiddleware(state, loggingMiddleware(authMiddleware(state, mux))))

	server := &http.Server{
		Addr:    fmt.Sprintf(":%d", cfg.Port),
		Handler: handler,
	}

	go func() {
		sigCh := make(chan os.Signal, 1)
		signal.Notify(sigCh, syscall.SIGTERM, syscall.SIGINT)
		<-sigCh
		log.Println("Shutting down...")
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		state.SaveState()
		server.Shutdown(ctx)
	}()

	log.Printf("Starting ML Model Serving Gateway on port %d", cfg.Port)
	if err := server.ListenAndServe(); err != nil && err != http.ErrServerClosed {
		log.Fatalf("Server error: %v", err)
	}
}
GOEOF

# Rebuild
go build -o mlops-gateway .
