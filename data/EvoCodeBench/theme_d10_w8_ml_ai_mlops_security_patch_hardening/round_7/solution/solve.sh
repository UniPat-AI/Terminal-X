#!/bin/bash
set -e

# Round 7: Add SSRF protection to webhook URL validation
# Creates validateWebhookURL in webhook.go and patches handleCreateWebhook in handlers.go

cd /app

# Replace webhook.go with the version that includes URL validation
cat > webhook.go << 'GOEOF'
package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"log"
	"net"
	"net/http"
	"net/url"
	"strings"
	"time"
)

// validateWebhookURL checks a webhook URL for SSRF risks.
// It rejects private/internal IPs, non-http(s) schemes, and localhost.
func validateWebhookURL(rawURL string) error {
	parsed, err := url.Parse(rawURL)
	if err != nil {
		return fmt.Errorf("invalid URL: %v", err)
	}

	// Only allow http and https schemes
	scheme := strings.ToLower(parsed.Scheme)
	if scheme != "http" && scheme != "https" {
		return fmt.Errorf("invalid URL scheme '%s': only http and https are allowed", parsed.Scheme)
	}

	// Extract hostname (without port)
	hostname := parsed.Hostname()
	if hostname == "" {
		return fmt.Errorf("URL must contain a valid hostname")
	}

	// Reject localhost hostnames
	lowerHost := strings.ToLower(hostname)
	if lowerHost == "localhost" || strings.HasSuffix(lowerHost, ".localhost") {
		return fmt.Errorf("localhost URLs are not allowed")
	}

	// Check if hostname is an IP address
	ip := net.ParseIP(hostname)
	if ip != nil {
		if isPrivateIP(ip) {
			return fmt.Errorf("private/internal IP addresses are not allowed: %s", hostname)
		}
	}

	return nil
}

// isPrivateIP checks if an IP address belongs to a private or reserved range.
func isPrivateIP(ip net.IP) bool {
	privateRanges := []struct {
		network string
	}{
		{"127.0.0.0/8"},
		{"10.0.0.0/8"},
		{"172.16.0.0/12"},
		{"192.168.0.0/16"},
		{"169.254.0.0/16"},
		{"0.0.0.0/8"},
		{"::1/128"},
		{"fc00::/7"},
		{"fe80::/10"},
	}

	for _, r := range privateRanges {
		_, cidr, err := net.ParseCIDR(r.network)
		if err != nil {
			continue
		}
		if cidr.Contains(ip) {
			return true
		}
	}
	return false
}

func (s *AppState) FireWebhook(event string, data map[string]any) {
	s.mu.RLock()
	var targets []*Webhook
	for _, wh := range s.Webhooks {
		for _, e := range wh.Events {
			if e == event {
				targets = append(targets, wh)
				break
			}
		}
	}
	s.mu.RUnlock()

	payload := map[string]any{
		"event":     event,
		"timestamp": time.Now().Format(time.RFC3339),
		"data":      data,
	}

	body, err := json.Marshal(payload)
	if err != nil {
		log.Printf("Failed to marshal webhook payload: %v", err)
		return
	}

	for _, wh := range targets {
		go func(url string) {
			client := &http.Client{
				Timeout: time.Duration(s.Config.WebhookTimeoutSec) * time.Second,
			}
			resp, err := client.Post(url, "application/json", bytes.NewReader(body))
			if err != nil {
				log.Printf("Webhook delivery failed to %s: %v", url, err)
				return
			}
			resp.Body.Close()
		}(wh.URL)
	}
}
GOEOF

# Patch handleCreateWebhook in handlers.go to add SSRF validation
# Use awk for a reliable multiline-aware insertion
if grep -q 'validateWebhookURL' /app/handlers.go; then
    echo "validateWebhookURL already applied in handlers.go"
else
    # Find the line with 'writeError(w, 400, "url and events are required")'
    # and insert SSRF validation after the closing block (} after 'return')
    # We use awk: when we see "url and events are required", we set a flag,
    # then after the next "}" we insert the validation code.
    awk '
    /url and events are required/ { found=1 }
    found && /^[[:space:]]*}/ {
        print
        print ""
        print "\t\t// SSRF protection: validate webhook URL"
        print "\t\tif err := validateWebhookURL(req.URL); err != nil {"
        print "\t\t\twriteError(w, 400, \"invalid webhook URL: \"+err.Error())"
        print "\t\t\treturn"
        print "\t\t}"
        found=0
        next
    }
    { print }
    ' /app/handlers.go > /app/handlers.go.tmp && mv /app/handlers.go.tmp /app/handlers.go
fi

# Rebuild
go build -o mlops-gateway .
