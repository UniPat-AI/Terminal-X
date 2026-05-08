package main

import (
	"sync"
	"time"
)

// --- Model ---

type Model struct {
	ID           string            `json:"id"`
	Name         string            `json:"name"`
	Framework    string            `json:"framework"`
	Description  string            `json:"description"`
	Author       string            `json:"author"`
	InputSchema  map[string]any    `json:"input_schema"`
	OutputSchema map[string]any    `json:"output_schema"`
	Labels       map[string]string `json:"labels"`
	Lineage      ModelLineage      `json:"lineage"`
	Versions     []*ModelVersion   `json:"versions"`
	CreatedAt    time.Time         `json:"created_at"`
}

type ModelLineage struct {
	TrainingDataset string             `json:"training_dataset"`
	ParentModel     string             `json:"parent_model"`
	TrainingMetrics map[string]float64 `json:"training_metrics"`
}

type ModelVersion struct {
	Version      string    `json:"version"`
	Status       string    `json:"status"`
	BinaryPath   string    `json:"binary_path"`
	ReleaseNotes string    `json:"release_notes"`
	UploadedAt   time.Time `json:"uploaded_at"`
	Size         int64     `json:"size"`
}

// --- User ---

type User struct {
	ID        string    `json:"id"`
	Username  string    `json:"username"`
	Password  string    `json:"password"`
	Role      string    `json:"role"`
	APIKey    string    `json:"api_key"`
	CreatedAt time.Time `json:"created_at"`
}

// --- Webhook ---

type Webhook struct {
	ID        string   `json:"id"`
	URL       string   `json:"url"`
	Events    []string `json:"events"`
	CreatedAt time.Time `json:"created_at"`
}

// --- Audit ---

type AuditEntry struct {
	Timestamp    time.Time `json:"timestamp"`
	User         string    `json:"user"`
	Action       string    `json:"action"`
	ResourceType string    `json:"resource_type"`
	ResourceID   string    `json:"resource_id"`
	Details      string    `json:"details"`
	SourceIP     string    `json:"source_ip"`
}

// --- Metrics ---

type MetricsSnapshot struct {
	TotalModels        int              `json:"total_models"`
	DeployedModels     int              `json:"deployed_models"`
	TotalInferences    int64            `json:"total_inferences"`
	AvgLatencyMs       float64          `json:"avg_inference_latency_ms"`
	InferencesPerModel map[string]int64 `json:"inferences_per_model"`
	ErrorCount         int64            `json:"error_count"`
	UptimeSeconds      float64          `json:"uptime_seconds"`
}

// --- AppState ---

type AppState struct {
	mu          sync.RWMutex
	Models      map[string]*Model      `json:"models"`
	Users       map[string]*User       `json:"users"`
	UsersByName map[string]string      `json:"users_by_name"`
	UsersByKey  map[string]string      `json:"users_by_key"`
	Webhooks    map[string]*Webhook    `json:"webhooks"`
	AuditLog    []AuditEntry           `json:"audit_log"`
	Config      *AppConfig             `json:"-"`
	StartTime   time.Time              `json:"-"`

	totalInferences int64
	latencySum      float64
	latencyCount    int64
	errorCount      int64
	inferencesByModel map[string]int64
}

func NewAppState(cfg *AppConfig) *AppState {
	return &AppState{
		Models:            make(map[string]*Model),
		Users:             make(map[string]*User),
		UsersByName:       make(map[string]string),
		UsersByKey:        make(map[string]string),
		Webhooks:          make(map[string]*Webhook),
		AuditLog:          make([]AuditEntry, 0),
		Config:            cfg,
		StartTime:         time.Now(),
		inferencesByModel: make(map[string]int64),
	}
}

// --- API request/response types ---

type CreateModelRequest struct {
	Name         string            `json:"name"`
	Framework    string            `json:"framework"`
	Description  string            `json:"description"`
	Author       string            `json:"author"`
	InputSchema  map[string]any    `json:"input_schema"`
	OutputSchema map[string]any    `json:"output_schema"`
	Labels       map[string]string `json:"labels"`
	Lineage      ModelLineage      `json:"lineage"`
}

type RegisterRequest struct {
	Username string `json:"username"`
	Password string `json:"password"`
	Role     string `json:"role"`
}

type LoginRequest struct {
	Username string `json:"username"`
	Password string `json:"password"`
}

type LoginResponse struct {
	APIKey string `json:"api_key"`
	Role   string `json:"role"`
}

type CreateWebhookRequest struct {
	URL    string   `json:"url"`
	Events []string `json:"events"`
}

type InferenceResponse struct {
	Model     string    `json:"model"`
	Version   string    `json:"version"`
	LatencyMs int64     `json:"latency_ms"`
	Timestamp time.Time `json:"timestamp"`
	Result    any       `json:"result"`
}

type BatchInferenceRequest struct {
	Inputs []any `json:"inputs"`
}

type BatchInferenceResponse struct {
	Model   string   `json:"model"`
	Version string   `json:"version"`
	Results []any    `json:"results"`
	Errors  []string `json:"errors"`
}

type ErrorResponse struct {
	Error string `json:"error"`
}
