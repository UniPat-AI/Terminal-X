# gomlops API Reference (v1)

## Overview

gomlops is an ML model lifecycle management platform providing model registration, versioning, pipeline execution, experiment tracking, and model serving through a REST API.

Server starts on port 8080 by default.

## Model Registry

### POST /api/v1/models
Register a new model.

**Request:**
```json
{"name": "my-model", "framework": "pytorch", "description": "A classifier", "tags": ["nlp"]}
```

### GET /api/v1/models
List models. Optional query params: `framework`, `tag`.

### GET /api/v1/models/{name}
Get model details with all versions (sorted by version number descending).

### POST /api/v1/models/{name}/versions
Create a new version. Auto-assigns next version number; starts in `development` stage.

**Request:**
```json
{"metrics": {"accuracy": 0.95}, "tags": ["baseline"], "model_config": {"model_type": "linear", "weights": [0.5], "bias": 1.0}}
```

### GET /api/v1/models/{name}/versions/{num}
Get a specific version.

### PUT /api/v1/models/{name}/versions/{num}/promote
Promote a version to a new stage. Valid transitions: development→staging, staging→production, production→archived, development→archived, staging→archived.

**Request:**
```json
{"stage": "staging"}
```

## Pipeline Engine

### POST /api/v1/pipelines/execute
Execute a pipeline.

**Request:**
```json
{
  "pipeline": {
    "name": "my-pipeline",
    "steps": [
      {"name": "s1", "type": "transform", "config": {"mode": "scale", "factor": 2}, "dependencies": []},
      {"name": "s2", "type": "aggregate", "config": {"operation": "sum"}, "dependencies": ["s1"]}
    ]
  },
  "input": {"data": [1, 2, 3]}
}
```

**Step types:** transform, validate, aggregate, export.

**Transform modes:** scale, offset, normalize, identity, clip, log.

## Experiment Tracker

### POST /api/v1/experiments
Create an experiment. Request: `{"name": "exp1"}`

### GET /api/v1/experiments
List all experiments.

### GET /api/v1/experiments/{name}
Get experiment details including all runs.

### POST /api/v1/experiments/{name}/runs
Log a run.

**Request:**
```json
{"parameters": {"lr": 0.01, "epochs": 10}, "metrics": {"accuracy": 0.95, "loss": 0.05}, "tags": {"env": "gpu"}}
```

### GET /api/v1/experiments/{name}/metrics/{metric}/aggregate?type=mean
Aggregate a metric across runs. Types: mean, median, p95, p99, weighted_mean.
For weighted_mean, add `&weight_param=param_name`.

## Serving

### POST /api/v1/serving/load
Load a model for serving. Specify `version_num` or `stage`.

**Request:**
```json
{"model_name": "my-model", "version_num": 1}
```

### DELETE /api/v1/serving/models/{name}
Unload a model.

### GET /api/v1/serving/models
List loaded models.

### POST /api/v1/serving/infer
Run inference.

**Request:**
```json
{"model_name": "my-model", "input": [1.0, 2.0, 3.0]}
```

**Response:**
```json
{"model_name": "my-model", "version": 1, "predictions": [3.5], "latency_ms": 0.5}
```

## Health

### GET /health
Returns `{"status":"ok"}`.
