package main

import (
	"log"
	"net/http"
	"strings"
	"time"
)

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
