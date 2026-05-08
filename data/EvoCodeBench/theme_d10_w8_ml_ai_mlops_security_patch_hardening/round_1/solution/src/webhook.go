package main

import (
	"bytes"
	"encoding/json"
	"log"
	"net/http"
	"time"
)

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
