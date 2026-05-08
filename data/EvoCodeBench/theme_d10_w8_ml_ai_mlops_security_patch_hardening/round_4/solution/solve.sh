#!/bin/bash
set -e

# Round 4: Add input validation on model names
# Modifies handlers.go to add validateModelName and apply it in handleCreateModel

cd /app

cat > handlers.go << 'GOEOF'
package main

import (
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"strings"
	"time"
)

// validateModelName checks that a model name is safe and well-formed.
// Returns an error string if invalid, or empty string if valid.
func validateModelName(name string) string {
	if name == "" {
		return "name is required"
	}
	if len(name) > 128 {
		return "name must be 128 characters or fewer"
	}
	// Reject path separators
	if strings.ContainsAny(name, "/\\") {
		return "name must not contain path separators (/ or \\)"
	}
	// Reject shell metacharacters
	if strings.ContainsAny(name, ";|&$`") {
		return "name must not contain shell metacharacters"
	}
	// Reject path traversal patterns
	if strings.Contains(name, "..") {
		return "name must not contain path traversal sequences"
	}
	return ""
}

func setupRoutes(mux *http.ServeMux, state *AppState) {
	// Health
	mux.HandleFunc("GET /api/v1/health", handleHealth(state))

	// Auth
	mux.HandleFunc("POST /api/v1/auth/register", handleRegister(state))
	mux.HandleFunc("POST /api/v1/auth/login", handleLogin(state))

	// Models
	mux.HandleFunc("POST /api/v1/models", handleCreateModel(state))
	mux.HandleFunc("GET /api/v1/models", handleListModels(state))
	mux.HandleFunc("GET /api/v1/models/{id}", handleGetModel(state))
	mux.HandleFunc("DELETE /api/v1/models/{id}", handleDeleteModel(state))

	// Versions
	mux.HandleFunc("POST /api/v1/models/{id}/versions", handleUploadVersion(state))
	mux.HandleFunc("GET /api/v1/models/{id}/versions", handleListVersions(state))
	mux.HandleFunc("GET /api/v1/models/{id}/versions/{version}/download", handleDownloadVersion(state))
	mux.HandleFunc("POST /api/v1/models/{id}/versions/{version}/deploy", handleDeployVersion(state))
	mux.HandleFunc("POST /api/v1/models/{id}/versions/{version}/undeploy", handleUndeployVersion(state))

	// Inference
	mux.HandleFunc("POST /api/v1/infer/{model_name}", handleInference(state))
	mux.HandleFunc("POST /api/v1/infer/{model_name}/batch", handleBatchInference(state))

	// Webhooks
	mux.HandleFunc("POST /api/v1/webhooks", handleCreateWebhook(state))
	mux.HandleFunc("GET /api/v1/webhooks", handleListWebhooks(state))
	mux.HandleFunc("DELETE /api/v1/webhooks/{id}", handleDeleteWebhook(state))

	// Admin
	mux.HandleFunc("GET /api/v1/admin/metrics", handleGetMetrics(state))
	mux.HandleFunc("GET /api/v1/admin/audit", handleGetAudit(state))
	mux.HandleFunc("GET /api/v1/admin/config", handleGetConfig(state))
	mux.HandleFunc("POST /api/v1/admin/config", handleUpdateConfig(state))
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, ErrorResponse{Error: msg})
}

func readJSON(r *http.Request, v any) error {
	defer r.Body.Close()
	return json.NewDecoder(r.Body).Decode(v)
}

// --- Handlers ---

func handleHealth(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, 200, map[string]any{
			"status":         "healthy",
			"uptime_seconds": state.GetUptime(),
		})
	}
}

func handleRegister(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var req RegisterRequest
		if err := readJSON(r, &req); err != nil {
			writeError(w, 400, "invalid request body")
			return
		}
		if req.Username == "" || req.Password == "" {
			writeError(w, 400, "username and password are required")
			return
		}

		user, err := state.RegisterUser(req.Username, req.Password, req.Role)
		if err != nil {
			writeError(w, 409, err.Error())
			return
		}

		state.AddAudit(r, "user.created", "user", user.ID, fmt.Sprintf("user=%s role=%s", user.Username, user.Role))
		writeJSON(w, 201, user)
	}
}

func handleLogin(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var req LoginRequest
		if err := readJSON(r, &req); err != nil {
			writeError(w, 400, "invalid request body")
			return
		}

		user, err := state.Login(req.Username, req.Password)
		if err != nil {
			writeError(w, 401, "invalid credentials")
			return
		}

		writeJSON(w, 200, LoginResponse{APIKey: user.APIKey, Role: user.Role})
	}
}

func handleCreateModel(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var req CreateModelRequest
		if err := readJSON(r, &req); err != nil {
			writeError(w, 400, "invalid request body")
			return
		}

		// Validate model name
		if errMsg := validateModelName(req.Name); errMsg != "" {
			writeError(w, 400, errMsg)
			return
		}

		model, err := state.CreateModel(req)
		if err != nil {
			writeError(w, 409, err.Error())
			return
		}

		state.AddAudit(r, "model.created", "model", model.ID, fmt.Sprintf("name=%s framework=%s", model.Name, model.Framework))
		state.FireWebhook("model.created", map[string]any{"model_id": model.ID, "name": model.Name})
		state.SaveState()
		writeJSON(w, 201, model)
	}
}

func handleListModels(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		name := q.Get("name")
		framework := q.Get("framework")
		labelKey := q.Get("label_key")
		labelValue := q.Get("label_value")
		var deployed *bool
		if d := q.Get("deployed"); d != "" {
			v := d == "true"
			deployed = &v
		}
		models := state.ListModels(name, framework, labelKey, labelValue, deployed)
		writeJSON(w, 200, models)
	}
}

func handleGetModel(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id := r.PathValue("id")
		model, err := state.GetModel(id)
		if err != nil {
			writeError(w, 404, err.Error())
			return
		}
		writeJSON(w, 200, model)
	}
}

func handleDeleteModel(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id := r.PathValue("id")
		err := state.DeleteModel(id)
		if err != nil {
			if strings.Contains(err.Error(), "deployed") {
				writeError(w, 409, err.Error())
			} else {
				writeError(w, 404, err.Error())
			}
			return
		}
		state.AddAudit(r, "model.deleted", "model", id, "")
		state.FireWebhook("model.deleted", map[string]any{"model_id": id})
		state.SaveState()
		writeJSON(w, 200, map[string]string{"status": "deleted"})
	}
}

func handleUploadVersion(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id := r.PathValue("id")

		err := r.ParseMultipartForm(int64(state.Config.MaxModelSizeMB) << 20)
		if err != nil {
			writeError(w, 400, "failed to parse multipart form: "+err.Error())
			return
		}

		version := r.FormValue("version")
		releaseNotes := r.FormValue("release_notes")
		if version == "" {
			writeError(w, 400, "version is required")
			return
		}

		file, header, err := r.FormFile("binary")
		if err != nil {
			writeError(w, 400, "binary file is required")
			return
		}
		defer file.Close()

		mv, err := state.UploadVersion(id, version, releaseNotes, file, header.Size)
		if err != nil {
			if strings.Contains(err.Error(), "not found") {
				writeError(w, 404, err.Error())
			} else {
				writeError(w, 409, err.Error())
			}
			return
		}

		state.AddAudit(r, "version.uploaded", "model_version", id+"/"+version, fmt.Sprintf("size=%d", mv.Size))
		state.FireWebhook("version.uploaded", map[string]any{"model_id": id, "version": version})
		state.SaveState()
		writeJSON(w, 201, mv)
	}
}

func handleListVersions(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id := r.PathValue("id")
		versions, err := state.ListVersions(id)
		if err != nil {
			writeError(w, 404, err.Error())
			return
		}
		writeJSON(w, 200, versions)
	}
}

func handleDownloadVersion(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id := r.PathValue("id")
		version := r.PathValue("version")

		binaryPath, err := state.GetVersionBinaryPath(id, version)
		if err != nil {
			writeError(w, 404, err.Error())
			return
		}

		w.Header().Set("Content-Type", "application/octet-stream")
		w.Header().Set("Content-Disposition", fmt.Sprintf("attachment; filename=model-%s-%s.bin", id, version))
		http.ServeFile(w, r, binaryPath)
	}
}

func handleDeployVersion(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id := r.PathValue("id")
		version := r.PathValue("version")

		err := state.DeployVersion(id, version)
		if err != nil {
			if strings.Contains(err.Error(), "not found") {
				writeError(w, 404, err.Error())
			} else {
				writeError(w, 400, err.Error())
			}
			return
		}

		state.AddAudit(r, "version.deployed", "model_version", id+"/"+version, "")
		state.FireWebhook("version.deployed", map[string]any{"model_id": id, "version": version})
		state.SaveState()
		writeJSON(w, 200, map[string]string{"status": "deployed"})
	}
}

func handleUndeployVersion(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id := r.PathValue("id")
		version := r.PathValue("version")

		err := state.UndeployVersion(id, version)
		if err != nil {
			if strings.Contains(err.Error(), "not found") {
				writeError(w, 404, err.Error())
			} else {
				writeError(w, 400, err.Error())
			}
			return
		}

		state.AddAudit(r, "version.undeployed", "model_version", id+"/"+version, "")
		state.FireWebhook("version.undeployed", map[string]any{"model_id": id, "version": version})
		state.SaveState()
		writeJSON(w, 200, map[string]string{"status": "undeployed"})
	}
}

func handleInference(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		modelName := r.PathValue("model_name")

		var input any
		if err := readJSON(r, &input); err != nil {
			writeError(w, 400, "invalid request body")
			return
		}

		result, err := state.RunInference(modelName, input)
		if err != nil {
			log.Printf("Inference error for model %s: %v", modelName, err)
			writeError(w, 500, err.Error())
			return
		}

		state.AddAudit(r, "inference.completed", "model", modelName, fmt.Sprintf("version=%s latency=%dms", result.Version, result.LatencyMs))
		state.FireWebhook("inference.completed", map[string]any{"model": modelName, "version": result.Version, "latency_ms": result.LatencyMs})
		state.SaveState()
		writeJSON(w, 200, result)
	}
}

func handleBatchInference(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		modelName := r.PathValue("model_name")

		var req BatchInferenceRequest
		if err := readJSON(r, &req); err != nil {
			writeError(w, 400, "invalid request body")
			return
		}

		if len(req.Inputs) == 0 {
			writeError(w, 400, "inputs array is required")
			return
		}

		result, err := state.RunBatchInference(modelName, req.Inputs)
		if err != nil {
			writeError(w, 500, err.Error())
			return
		}

		state.SaveState()
		writeJSON(w, 200, result)
	}
}

func handleCreateWebhook(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var req CreateWebhookRequest
		if err := readJSON(r, &req); err != nil {
			writeError(w, 400, "invalid request body")
			return
		}
		if req.URL == "" || len(req.Events) == 0 {
			writeError(w, 400, "url and events are required")
			return
		}

		state.mu.Lock()
		wh := &Webhook{
			ID:        generateID(),
			URL:       req.URL,
			Events:    req.Events,
			CreatedAt: time.Now(),
		}
		state.Webhooks[wh.ID] = wh
		state.mu.Unlock()

		state.AddAudit(r, "webhook.created", "webhook", wh.ID, fmt.Sprintf("url=%s", req.URL))
		state.SaveState()
		writeJSON(w, 201, wh)
	}
}

func handleListWebhooks(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		state.mu.RLock()
		webhooks := make([]*Webhook, 0)
		for _, wh := range state.Webhooks {
			webhooks = append(webhooks, wh)
		}
		state.mu.RUnlock()
		writeJSON(w, 200, webhooks)
	}
}

func handleDeleteWebhook(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id := r.PathValue("id")
		state.mu.Lock()
		_, exists := state.Webhooks[id]
		if !exists {
			state.mu.Unlock()
			writeError(w, 404, "webhook not found")
			return
		}
		delete(state.Webhooks, id)
		state.mu.Unlock()

		state.AddAudit(r, "webhook.deleted", "webhook", id, "")
		state.SaveState()
		writeJSON(w, 200, map[string]string{"status": "deleted"})
	}
}

func handleGetMetrics(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		metrics := state.GetMetrics()
		writeJSON(w, 200, metrics)
	}
}

func handleGetAudit(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		state.mu.RLock()
		entries := state.AuditLog
		if len(entries) > 1000 {
			entries = entries[len(entries)-1000:]
		}
		state.mu.RUnlock()
		writeJSON(w, 200, entries)
	}
}

func handleGetConfig(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, 200, state.Config)
	}
}

func handleUpdateConfig(state *AppState) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		body, err := io.ReadAll(r.Body)
		if err != nil {
			writeError(w, 400, "failed to read body")
			return
		}
		defer r.Body.Close()

		var updates map[string]any
		if err := json.Unmarshal(body, &updates); err != nil {
			writeError(w, 400, "invalid JSON")
			return
		}

		if v, ok := updates["inference_timeout_sec"]; ok {
			if f, ok := v.(float64); ok {
				state.Config.InferenceTimeoutSec = int(f)
			}
		}
		if v, ok := updates["max_batch_size"]; ok {
			if f, ok := v.(float64); ok {
				state.Config.MaxBatchSize = int(f)
			}
		}
		if v, ok := updates["log_level"]; ok {
			if s, ok := v.(string); ok {
				state.Config.LogLevel = s
			}
		}
		if v, ok := updates["webhook_timeout_sec"]; ok {
			if f, ok := v.(float64); ok {
				state.Config.WebhookTimeoutSec = int(f)
			}
		}
		if v, ok := updates["max_model_size_mb"]; ok {
			if f, ok := v.(float64); ok {
				state.Config.MaxModelSizeMB = int(f)
			}
		}

		configPath := state.Config.DataDir + "/config.json"
		SaveConfig(state.Config, configPath)

		state.AddAudit(r, "config.updated", "config", "", fmt.Sprintf("%v", updates))
		writeJSON(w, 200, state.Config)
	}
}
GOEOF

# Rebuild the binary
go build -o mlops-gateway .
