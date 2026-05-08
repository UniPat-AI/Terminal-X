#!/bin/bash
set -e

# Round 5: Add security response headers middleware
# This is a CONFLICT round - adds securityHeadersMiddleware that wraps responses
# Modifies middleware.go and main.go

cd /app

# Rewrite middleware.go to include ALL accumulated changes:
# - Round 3: bodySizeLimitMiddleware
# - Round 5: securityHeadersMiddleware (NEW)
# - Original: authMiddleware, loggingMiddleware
cat > middleware.go << 'GOEOF'
package main

import (
	"log"
	"net/http"
	"strings"
	"time"
)

const defaultMaxBodySize = 10 << 20 // 10 MB

// bodySizeLimitMiddleware enforces request body size limits.
func bodySizeLimitMiddleware(state *AppState, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Body != nil && r.ContentLength != 0 {
			limit := int64(defaultMaxBodySize)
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
		if path == "/api/v1/health" || path == "/api/v1/auth/login" {
			next.ServeHTTP(w, r)
			return
		}

		// Registration: allow unauthenticated if no users exist
		if path == "/api/v1/auth/register" {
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

		if IsAdminOnly(path) && user.Role != "admin" {
			writeError(w, 403, "admin access required")
			return
		}

		if !CheckPermission(user.Role, r.Method) {
			writeError(w, 403, "insufficient permissions")
			return
		}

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

# Update main.go to chain securityHeadersMiddleware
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
