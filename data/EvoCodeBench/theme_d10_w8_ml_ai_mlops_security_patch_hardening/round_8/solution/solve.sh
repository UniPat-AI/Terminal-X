#!/bin/bash
set -e

# Round 8: Add audit log sanitization to prevent log injection and log flooding
# Modifies metrics.go to add sanitizeLogEntry and apply it in AddAudit

cd /app

# Replace metrics.go with the version that includes log sanitization
cat > metrics.go << 'GOEOF'
package main

import (
	"net/http"
	"strings"
	"time"
)

func (s *AppState) GetUptime() float64 {
	return time.Since(s.StartTime).Seconds()
}

func (s *AppState) GetMetrics() MetricsSnapshot {
	s.mu.RLock()
	defer s.mu.RUnlock()

	deployedCount := 0
	for _, m := range s.Models {
		for _, v := range m.Versions {
			if v.Status == "deployed" {
				deployedCount++
				break
			}
		}
	}

	var avgLatency float64
	if s.latencyCount > 0 {
		avgLatency = s.latencySum / float64(s.latencyCount)
	}

	ipm := make(map[string]int64)
	for k, v := range s.inferencesByModel {
		ipm[k] = v
	}

	return MetricsSnapshot{
		TotalModels:        len(s.Models),
		DeployedModels:     deployedCount,
		TotalInferences:    s.totalInferences,
		AvgLatencyMs:       avgLatency,
		InferencesPerModel: ipm,
		ErrorCount:         s.errorCount,
		UptimeSeconds:      s.GetUptime(),
	}
}

// sanitizeLogEntry removes control characters and truncates strings
// to prevent log injection and log flooding attacks.
// It strips all bytes below 0x20 except space (0x20).
// If the sanitized string exceeds 256 characters, it is truncated
// and "...[truncated]" is appended.
func sanitizeLogEntry(s string) string {
	// Strip control characters (anything below 0x20 except space)
	cleaned := strings.Map(func(r rune) rune {
		if r < 0x20 && r != ' ' {
			return -1 // drop the character
		}
		return r
	}, s)

	// Truncate to 256 characters
	if len(cleaned) > 256 {
		cleaned = cleaned[:256] + "...[truncated]"
	}

	return cleaned
}

func (s *AppState) AddAudit(r *http.Request, action, resourceType, resourceID, details string) {
	s.mu.Lock()
	defer s.mu.Unlock()

	username := ""
	if r != nil {
		username = r.Header.Get("X-User-Name")
	}

	sourceIP := ""
	if r != nil {
		sourceIP = r.RemoteAddr
	}

	// Sanitize the details field to prevent log injection
	sanitizedDetails := sanitizeLogEntry(details)

	entry := AuditEntry{
		Timestamp:    time.Now(),
		User:         username,
		Action:       action,
		ResourceType: resourceType,
		ResourceID:   resourceID,
		Details:      sanitizedDetails,
		SourceIP:     sourceIP,
	}

	s.AuditLog = append(s.AuditLog, entry)

	// Keep only last 10000 entries in memory
	if len(s.AuditLog) > 10000 {
		s.AuditLog = s.AuditLog[len(s.AuditLog)-10000:]
	}
}
GOEOF

# Rebuild
go build -o mlops-gateway .
