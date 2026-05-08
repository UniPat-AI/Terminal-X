package main

import (
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"time"
)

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
		Password:  password,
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
	if user.Password != password {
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
