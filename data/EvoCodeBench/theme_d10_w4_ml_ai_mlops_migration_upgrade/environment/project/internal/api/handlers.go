package api

import (
	"encoding/json"
	"fmt"
	"net/http"
	"strconv"

	"gomlops/internal/pipeline"
	"gomlops/internal/registry"
	"gomlops/internal/serving"
)

// --- Model Registry Handlers ---

func (h *Handlers) RegisterModel(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Name        string   `json:"name"`
		Framework   string   `json:"framework"`
		Description string   `json:"description"`
		Tags        []string `json:"tags"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid request body: %v", err)
		return
	}
	if req.Name == "" {
		writeError(w, http.StatusBadRequest, "name is required")
		return
	}

	model, err := h.Registry.RegisterModel(req.Name, req.Framework, req.Description, req.Tags)
	if err != nil {
		writeError(w, http.StatusConflict, "%v", err)
		return
	}
	writeJSON(w, http.StatusCreated, model)
}

func (h *Handlers) ListModels(w http.ResponseWriter, r *http.Request) {
	var filter *registry.ModelFilter
	framework := r.URL.Query().Get("framework")
	tag := r.URL.Query().Get("tag")
	if framework != "" || tag != "" {
		filter = &registry.ModelFilter{Framework: framework, Tag: tag}
	}

	models, err := h.Registry.ListModels(filter)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "%v", err)
		return
	}
	writeJSON(w, http.StatusOK, models)
}

func (h *Handlers) DeleteModel(w http.ResponseWriter, r *http.Request) {
	name := r.PathValue("name")
	if err := h.Registry.DeleteModel(name); err != nil {
		writeError(w, http.StatusNotFound, "%v", err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
}

func (h *Handlers) GetModel(w http.ResponseWriter, r *http.Request) {
	name := r.PathValue("name")
	model, err := h.Registry.GetModel(name)
	if err != nil {
		writeError(w, http.StatusNotFound, "%v", err)
		return
	}
	writeJSON(w, http.StatusOK, model)
}

func (h *Handlers) CreateVersion(w http.ResponseWriter, r *http.Request) {
	modelName := r.PathValue("name")

	var req struct {
		Metrics     map[string]float64     `json:"metrics"`
		Tags        []string               `json:"tags"`
		ModelConfig map[string]interface{} `json:"model_config"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid request body: %v", err)
		return
	}

	version, err := h.Registry.CreateVersion(modelName, req.Metrics, req.Tags, req.ModelConfig)
	if err != nil {
		writeError(w, http.StatusNotFound, "%v", err)
		return
	}
	writeJSON(w, http.StatusCreated, version)
}

func (h *Handlers) GetVersion(w http.ResponseWriter, r *http.Request) {
	modelName := r.PathValue("name")
	numStr := r.PathValue("num")
	num, err := strconv.Atoi(numStr)
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid version number: %v", err)
		return
	}

	version, err := h.Registry.GetVersion(modelName, num)
	if err != nil {
		writeError(w, http.StatusNotFound, "%v", err)
		return
	}
	writeJSON(w, http.StatusOK, version)
}

func (h *Handlers) PromoteVersion(w http.ResponseWriter, r *http.Request) {
	modelName := r.PathValue("name")
	numStr := r.PathValue("num")
	num, err := strconv.Atoi(numStr)
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid version number: %v", err)
		return
	}

	var req struct {
		Stage string `json:"stage"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid request body: %v", err)
		return
	}
	if req.Stage == "" {
		writeError(w, http.StatusBadRequest, "stage is required")
		return
	}

	if err := h.Registry.PromoteVersion(modelName, num, registry.Stage(req.Stage)); err != nil {
		writeError(w, http.StatusBadRequest, "%v", err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "promoted"})
}

// --- Pipeline Handlers ---

func (h *Handlers) ExecutePipeline(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Pipeline *pipeline.Pipeline     `json:"pipeline"`
		Input    map[string]interface{} `json:"input"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid request body: %v", err)
		return
	}
	if req.Pipeline == nil || len(req.Pipeline.Steps) == 0 {
		writeError(w, http.StatusBadRequest, "pipeline with at least one step is required")
		return
	}
	if req.Input == nil {
		req.Input = make(map[string]interface{})
	}

	result, err := h.Pipeline.Execute(req.Pipeline, req.Input)
	if err != nil {
		writeError(w, http.StatusBadRequest, "%v", err)
		return
	}
	writeJSON(w, http.StatusOK, result)
}

// --- Experiment Handlers ---

func (h *Handlers) CreateExperiment(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Name string `json:"name"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid request body: %v", err)
		return
	}
	if req.Name == "" {
		writeError(w, http.StatusBadRequest, "name is required")
		return
	}

	exp, err := h.Experiment.CreateExperiment(req.Name)
	if err != nil {
		writeError(w, http.StatusConflict, "%v", err)
		return
	}
	writeJSON(w, http.StatusCreated, exp)
}

func (h *Handlers) ListExperiments(w http.ResponseWriter, r *http.Request) {
	exps := h.Experiment.ListExperiments()
	writeJSON(w, http.StatusOK, exps)
}

func (h *Handlers) GetExperiment(w http.ResponseWriter, r *http.Request) {
	name := r.PathValue("name")
	exp, err := h.Experiment.GetExperiment(name)
	if err != nil {
		writeError(w, http.StatusNotFound, "%v", err)
		return
	}
	writeJSON(w, http.StatusOK, exp)
}

func (h *Handlers) LogRun(w http.ResponseWriter, r *http.Request) {
	expName := r.PathValue("name")

	var req struct {
		Parameters map[string]float64 `json:"parameters"`
		Metrics    map[string]float64 `json:"metrics"`
		Tags       map[string]string  `json:"tags"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid request body: %v", err)
		return
	}

	run, err := h.Experiment.LogRun(expName, req.Parameters, req.Metrics, req.Tags)
	if err != nil {
		writeError(w, http.StatusNotFound, "%v", err)
		return
	}
	writeJSON(w, http.StatusCreated, run)
}

func (h *Handlers) AggregateMetric(w http.ResponseWriter, r *http.Request) {
	expName := r.PathValue("name")
	metricName := r.PathValue("metric")
	aggType := r.URL.Query().Get("type")
	weightParam := r.URL.Query().Get("weight_param")

	if aggType == "" {
		writeError(w, http.StatusBadRequest, "query parameter 'type' is required")
		return
	}

	result, err := h.Experiment.AggregateMetric(expName, metricName, aggType, weightParam)
	if err != nil {
		writeError(w, http.StatusBadRequest, "%v", err)
		return
	}

	exp, _ := h.Experiment.GetExperiment(expName)
	runCount := 0
	if exp != nil {
		runCount = len(exp.Runs)
	}
	writeJSON(w, http.StatusOK, map[string]interface{}{
		"experiment": expName,
		"metric":     metricName,
		"type":       aggType,
		"value":      result,
		"count":      runCount,
	})
}

// --- Serving Handlers ---

func (h *Handlers) LoadModel(w http.ResponseWriter, r *http.Request) {
	var req struct {
		ModelName  string `json:"model_name"`
		VersionNum int    `json:"version_num"`
		Stage      string `json:"stage"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid request body: %v", err)
		return
	}
	if req.ModelName == "" {
		writeError(w, http.StatusBadRequest, "model_name is required")
		return
	}

	if err := h.Serving.LoadModel(req.ModelName, req.VersionNum, req.Stage); err != nil {
		writeError(w, http.StatusBadRequest, "%v", err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "loaded"})
}

func (h *Handlers) UnloadModel(w http.ResponseWriter, r *http.Request) {
	name := r.PathValue("name")
	if err := h.Serving.UnloadModel(name); err != nil {
		writeError(w, http.StatusNotFound, "%v", err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "unloaded"})
}

func (h *Handlers) ListLoadedModels(w http.ResponseWriter, r *http.Request) {
	models := h.Serving.ListLoaded()
	writeJSON(w, http.StatusOK, models)
}

func (h *Handlers) Infer(w http.ResponseWriter, r *http.Request) {
	var req serving.InferenceRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, "invalid request body: %v", err)
		return
	}
	if req.ModelName == "" {
		writeError(w, http.StatusBadRequest, "model_name is required")
		return
	}

	resp, err := h.Serving.Infer(&req)
	if err != nil {
		writeError(w, http.StatusNotFound, "%v", err)
		return
	}
	writeJSON(w, http.StatusOK, resp)
}

// --- Helpers ---

func writeJSON(w http.ResponseWriter, status int, data interface{}) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(data)
}

func writeError(w http.ResponseWriter, status int, format string, args ...interface{}) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	msg := fmt.Sprintf(format, args...)
	json.NewEncoder(w).Encode(map[string]string{"error": msg})
}
