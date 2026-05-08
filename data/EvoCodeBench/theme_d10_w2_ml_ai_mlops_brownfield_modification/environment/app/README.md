# Nexus - ML Model & Experiment Management

Nexus is a command-line tool for managing ML models, experiments, and datasets.

## Features

- **Model Registry**: Register, version, and manage ML model lifecycle
- **Experiment Tracking**: Create experiments, log metrics and parameters
- **Dataset Catalog**: Track dataset versions and metadata
- **Tag-based Search**: Find entities across the registry using tags

## Usage

```bash
# Model management
nexus model register my-model --version 1.0.0 --framework tensorflow
nexus model list
nexus model promote my-model 1.0.0 production

# Experiment tracking
nexus experiment create training-run-1 --params lr=0.001,epochs=100
nexus experiment log-metric exp-0001 accuracy 0.95
nexus experiment complete exp-0001

# Dataset management
nexus dataset register my-dataset 1.0 csv /data/train.csv --rows 10000
```

## Architecture

Data is stored as JSON in `/tmp/nexus/`. The storage layer provides thread-safe
read/write access with atomic file operations (write-to-temp then rename).

Models follow a lifecycle: registered -> staging -> production -> archived.
Only one model version per name can be in production at a time; promoting a new
version auto-demotes the previous production version to staging.

Experiments can reference models and datasets for lineage tracking. The store
enforces referential integrity: you cannot delete a model that is referenced by
an experiment, and you cannot create an experiment referencing a non-existent
model or dataset.

Tags are indexed globally across all entity types (models, experiments). A tag
search returns keys from any entity type that carries that tag.
