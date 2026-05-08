package main

import (
	"encoding/json"
	"fmt"
	"os"
)

const artifactsPath = "/app/.mlpipe/artifacts.json"

func LoadArtifactMetas() map[string]ArtifactMeta {
	data, err := os.ReadFile(artifactsPath)
	if err != nil {
		return make(map[string]ArtifactMeta)
	}
	var metas map[string]ArtifactMeta
	if err := json.Unmarshal(data, &metas); err != nil {
		return make(map[string]ArtifactMeta)
	}
	return metas
}

func SaveAllArtifactMetas(metas map[string]ArtifactMeta) {
	ensureMLPipeDir()
	data, _ := json.MarshalIndent(metas, "", "  ")
	os.WriteFile(artifactsPath, data, 0644)
}

func SaveArtifactMeta(meta ArtifactMeta) {
	metas := LoadArtifactMetas()
	metas[meta.ID] = meta
	SaveAllArtifactMetas(metas)
}

type LineageResult struct {
	ArtifactID string         `json:"artifact_id"`
	Lineage    []LineageNode  `json:"lineage"`
}

type LineageNode struct {
	ID      string   `json:"id"`
	Stage   string   `json:"stage"`
	Port    string   `json:"port"`
	Type    string   `json:"type"`
	Inputs  []string `json:"inputs"`
	Outputs []string `json:"outputs"`
}

func QueryLineage(artifactID, direction string) (*LineageResult, error) {
	metas := LoadArtifactMetas()
	if _, ok := metas[artifactID]; !ok {
		return nil, fmt.Errorf("artifact not found: %s", artifactID)
	}

	visited := make(map[string]bool)
	var nodes []LineageNode

	switch direction {
	case "up":
		collectUpstream(artifactID, metas, visited, &nodes)
	case "down":
		collectDownstream(artifactID, metas, visited, &nodes)
	case "both", "":
		collectUpstream(artifactID, metas, visited, &nodes)
		collectDownstream(artifactID, metas, visited, &nodes)
	default:
		return nil, fmt.Errorf("invalid direction: %s (expected up, down, or both)", direction)
	}

	if nodes == nil {
		nodes = []LineageNode{}
	}

	return &LineageResult{
		ArtifactID: artifactID,
		Lineage:    nodes,
	}, nil
}

func collectUpstream(id string, metas map[string]ArtifactMeta, visited map[string]bool, nodes *[]LineageNode) {
	if visited[id] {
		return
	}
	visited[id] = true

	meta, ok := metas[id]
	if !ok {
		return
	}

	inputs := meta.Inputs
	if inputs == nil {
		inputs = []string{}
	}
	outputs := meta.Outputs
	if outputs == nil {
		outputs = []string{}
	}

	*nodes = append(*nodes, LineageNode{
		ID:      meta.ID,
		Stage:   meta.Stage,
		Port:    meta.Port,
		Type:    meta.Type,
		Inputs:  inputs,
		Outputs: outputs,
	})

	for _, inp := range meta.Inputs {
		collectUpstream(inp, metas, visited, nodes)
	}
}

func collectDownstream(id string, metas map[string]ArtifactMeta, visited map[string]bool, nodes *[]LineageNode) {
	if visited[id] {
		return
	}
	visited[id] = true

	meta, ok := metas[id]
	if !ok {
		return
	}

	inputs := meta.Inputs
	if inputs == nil {
		inputs = []string{}
	}
	outputs := meta.Outputs
	if outputs == nil {
		outputs = []string{}
	}

	*nodes = append(*nodes, LineageNode{
		ID:      meta.ID,
		Stage:   meta.Stage,
		Port:    meta.Port,
		Type:    meta.Type,
		Inputs:  inputs,
		Outputs: outputs,
	})

	for _, out := range meta.Outputs {
		collectDownstream(out, metas, visited, nodes)
	}
}
