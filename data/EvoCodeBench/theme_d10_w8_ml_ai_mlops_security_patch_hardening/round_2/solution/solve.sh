#!/bin/bash
set -e

# Round 2: Fix plaintext password storage with SHA-256 + salt hashing
# Modifies auth.go to add password hashing functions and update RegisterUser/Login

cd /app

# Replace auth.go with the fixed version that includes password hashing
cat > auth.go << 'GOEOF'
package main

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"fmt"
	"strings"
	"time"
)

// hashPassword creates a salted SHA-256 hash of the password.
// Returns "salt_hex:hash_hex" format.
func hashPassword(password string) string {
	salt := make([]byte, 16)
	rand.Read(salt)
	saltHex := hex.EncodeToString(salt)
	hash := sha256.Sum256([]byte(saltHex + password))
	return saltHex + ":" + hex.EncodeToString(hash[:])
}

// verifyPassword checks a password against a stored "salt_hex:hash_hex" value.
// Uses constant-time comparison to prevent timing attacks.
func verifyPassword(storedHash, password string) bool {
	parts := strings.SplitN(storedHash, ":", 2)
	if len(parts) != 2 {
		return false
	}
	saltHex := parts[0]
	expectedHash := parts[1]
	hash := sha256.Sum256([]byte(saltHex + password))
	actualHash := hex.EncodeToString(hash[:])
	return subtle.ConstantTimeCompare([]byte(actualHash), []byte(expectedHash)) == 1
}

func (s *AppState) RegisterUser(username, password, role string) (*User, error) {
	s.mu.Lock()
	defer s.mu.Unlock()

	if _, exists := s.UsersByName[username]; exists {
		return nil, fmt.Errorf("user already exists")
	}
	validRoles := map[string]bool{"admin": true, "deployer": true, "viewer": true}
	if !validRoles[role] {
		return nil, fmt.Errorf("invalid role: %s", role)
	}

	id := generateID()
	apiKey := generateAPIKey()

	user := &User{
		ID:        id,
		Username:  username,
		Password:  hashPassword(password),
		Role:      role,
		APIKey:    apiKey,
		CreatedAt: time.Now(),
	}

	// First user auto-promotes to admin
	if len(s.Users) == 0 {
		user.Role = "admin"
	}

	s.Users[id] = user
	s.UsersByName[username] = id
	s.UsersByKey[apiKey] = id
	return user, nil
}

func (s *AppState) Login(username, password string) (*User, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()

	uid, exists := s.UsersByName[username]
	if !exists {
		return nil, fmt.Errorf("invalid credentials")
	}
	user := s.Users[uid]
	if !verifyPassword(user.Password, password) {
		return nil, fmt.Errorf("invalid credentials")
	}
	return user, nil
}

func (s *AppState) AuthenticateByKey(apiKey string) (*User, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()

	uid, exists := s.UsersByKey[apiKey]
	if !exists {
		return nil, fmt.Errorf("invalid api key")
	}
	return s.Users[uid], nil
}

func CheckPermission(role, method string) bool {
	switch role {
	case "admin":
		return true
	case "deployer":
		return true // deployer can do everything except admin-only
	case "viewer":
		return method == "GET"
	}
	return false
}

func IsAdminOnly(path string) bool {
	adminPaths := []string{
		"/api/v1/auth/register",
		"/api/v1/admin/",
		"/api/v1/webhooks",
	}
	for _, p := range adminPaths {
		if len(path) >= len(p) && path[:len(p)] == p {
			return true
		}
	}
	return false
}

func generateID() string {
	b := make([]byte, 16)
	rand.Read(b)
	return hex.EncodeToString(b)
}

func generateAPIKey() string {
	b := make([]byte, 32)
	rand.Read(b)
	return hex.EncodeToString(b)
}
GOEOF

# Rebuild the binary
go build -o mlops-gateway .
