package main

import (
	"net/http"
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

	entry := AuditEntry{
		Timestamp:    time.Now(),
		User:         username,
		Action:       action,
		ResourceType: resourceType,
		ResourceID:   resourceID,
		Details:      details,
		SourceIP:     sourceIP,
	}

	s.AuditLog = append(s.AuditLog, entry)

	// Keep only last 10000 entries in memory
	if len(s.AuditLog) > 10000 {
		s.AuditLog = s.AuditLog[len(s.AuditLog)-10000:]
	}
}
