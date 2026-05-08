#!/bin/bash
set -e

# Round 3: Add request body size limits via http.MaxBytesReader middleware
# Modifies middleware.go to add bodySizeLimitMiddleware

cd /app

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

# Update main.go to chain the new middleware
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

	// Create data directories
	os.MkdirAll(cfg.DataDir, 0755)
	os.MkdirAll(cfg.ModelStorageDir, 0755)

	// Initialize state
	state := NewAppState(cfg)
	if err := state.LoadState(); err != nil {
		log.Printf("Warning: failed to load state: %v", err)
	}

	// Setup routes
	mux := http.NewServeMux()
	setupRoutes(mux, state)

	// Apply middleware (body size limit -> logging -> auth -> routes)
	handler := bodySizeLimitMiddleware(state, loggingMiddleware(authMiddleware(state, mux)))

	server := &http.Server{
		Addr:    fmt.Sprintf(":%d", cfg.Port),
		Handler: handler,
	}

	// Graceful shutdown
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

# Rebuild the binary
go build -o mlops-gateway .
