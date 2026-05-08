package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strings"
	"time"
)

func ParsePipelineConfig(data []byte) (*PipelineConfig, error) {
	var config PipelineConfig
	if err := json.Unmarshal(data, &config); err != nil {
		return nil, err
	}
	return &config, nil
}

func substituteParams(config *PipelineConfig) {
	if config.Pipeline.Params == nil {
		return
	}
	for i := range config.Stages {
		raw := string(config.Stages[i].Params)
		for k, v := range config.Pipeline.Params {
			raw = strings.ReplaceAll(raw, "${"+k+"}", v)
		}
		config.Stages[i].Params = json.RawMessage(raw)
		if config.Stages[i].Inputs != nil {
			for ik, iv := range config.Stages[i].Inputs {
				for k, v := range config.Pipeline.Params {
					iv = strings.ReplaceAll(iv, "${"+k+"}", v)
				}
				config.Stages[i].Inputs[ik] = iv
			}
		}
	}
}

var validStageTypes = map[string]bool{
	"data-source": true, "transform": true, "split": true,
	"train": true, "evaluate": true, "register": true,
}

var stageOutputPorts = map[string][]string{
	"data-source": {"data"},
	"transform":   {"data"},
	"split":       {"train", "test"},
	"train":       {"model", "predictions"},
	"evaluate":    {"report"},
	"register":    {"entry"},
}

func ValidateDAG(config *PipelineConfig) ValidationResult {
	var errs []string
	names := make(map[string]int)

	for _, s := range config.Stages {
		names[s.Name]++
	}
	for n, c := range names {
		if c > 1 {
			errs = append(errs, fmt.Sprintf("duplicate stage name: '%s'", n))
		}
	}

	for _, s := range config.Stages {
		if !validStageTypes[s.Type] {
			errs = append(errs, fmt.Sprintf("stage '%s' has unknown type '%s'", s.Name, s.Type))
		}
		for _, dep := range s.DependsOn {
			if _, ok := names[dep]; !ok {
				errs = append(errs, fmt.Sprintf("stage '%s' references unknown dependency '%s'", s.Name, dep))
			}
		}
		for port, ref := range s.Inputs {
			parts := strings.SplitN(ref, ".", 2)
			if len(parts) != 2 {
				errs = append(errs, fmt.Sprintf("stage '%s' input '%s' has invalid reference '%s'", s.Name, port, ref))
				continue
			}
			srcStage, srcPort := parts[0], parts[1]
			if _, ok := names[srcStage]; !ok {
				errs = append(errs, fmt.Sprintf("stage '%s' input '%s' references non-existent stage '%s'", s.Name, port, srcStage))
				continue
			}
			found := false
			for _, sc := range config.Stages {
				if sc.Name == srcStage {
					for _, p := range stageOutputPorts[sc.Type] {
						if p == srcPort {
							found = true
						}
					}
					break
				}
			}
			if !found {
				errs = append(errs, fmt.Sprintf("stage '%s' input '%s' references non-existent output port '%s.%s'", s.Name, port, srcStage, srcPort))
			}
		}
	}

	cycle := detectCycle(config.Stages)
	if cycle != nil {
		errs = append(errs, fmt.Sprintf("cycle detected involving stages: %s", strings.Join(cycle, ", ")))
	}

	if len(errs) == 0 {
		return ValidationResult{Valid: true, Errors: []string{}}
	}
	return ValidationResult{Valid: false, Errors: errs}
}

func detectCycle(stages []StageConfig) []string {
	adj := make(map[string][]string)
	for _, s := range stages {
		adj[s.Name] = s.DependsOn
	}
	visited := make(map[string]int) // 0=unvisited, 1=visiting, 2=done
	var cycle []string

	var dfs func(n string) bool
	dfs = func(n string) bool {
		visited[n] = 1
		for _, dep := range adj[n] {
			if visited[dep] == 1 {
				cycle = append(cycle, dep, n)
				return true
			}
			if visited[dep] == 0 {
				if dfs(dep) {
					if len(cycle) > 0 && cycle[0] != cycle[len(cycle)-1] {
						cycle = append(cycle, n)
					}
					return true
				}
			}
		}
		visited[n] = 2
		return false
	}

	for _, s := range stages {
		if visited[s.Name] == 0 {
			if dfs(s.Name) {
				seen := make(map[string]bool)
				var deduped []string
				for _, c := range cycle {
					if !seen[c] {
						seen[c] = true
						deduped = append(deduped, c)
					}
				}
				return deduped
			}
		}
	}
	return nil
}

func topoSort(stages []StageConfig) ([]StageConfig, error) {
	nameToStage := make(map[string]StageConfig)
	inDegree := make(map[string]int)
	adj := make(map[string][]string)

	for _, s := range stages {
		nameToStage[s.Name] = s
		inDegree[s.Name] = 0
	}
	for _, s := range stages {
		for _, dep := range s.DependsOn {
			adj[dep] = append(adj[dep], s.Name)
			inDegree[s.Name]++
		}
	}

	var queue []string
	for _, s := range stages {
		if inDegree[s.Name] == 0 {
			queue = append(queue, s.Name)
		}
	}

	var sorted []StageConfig
	for len(queue) > 0 {
		n := queue[0]
		queue = queue[1:]
		sorted = append(sorted, nameToStage[n])
		for _, next := range adj[n] {
			inDegree[next]--
			if inDegree[next] == 0 {
				queue = append(queue, next)
			}
		}
	}

	if len(sorted) != len(stages) {
		return nil, fmt.Errorf("cycle detected")
	}
	return sorted, nil
}

func ExecutePipeline(config *PipelineConfig) *PipelineResult {
	substituteParams(config)

	result := &PipelineResult{
		Pipeline:  config.Pipeline.Name,
		Status:    "success",
		Stages:    make(map[string]*StageResult),
		Artifacts: make(map[string]*ArtifactInfo),
	}

	sorted, err := topoSort(config.Stages)
	if err != nil {
		result.Status = "failed"
		return result
	}

	stageData := make(map[string]map[string]interface{})
	failedStages := make(map[string]bool)
	ts := time.Now().Unix()

	for _, stage := range sorted {
		sr := &StageResult{
			Outputs: make(map[string]string),
		}
		result.Stages[stage.Name] = sr

		skipped := false
		for _, dep := range stage.DependsOn {
			if failedStages[dep] {
				skipped = true
				break
			}
		}
		if skipped {
			sr.Status = "skipped"
			failedStages[stage.Name] = true
			continue
		}

		inputs := resolveInputs(stage, stageData)
		start := time.Now()
		outputs, execErr := executeStage(stage, inputs)
		sr.Duration = time.Since(start).Milliseconds()

		if execErr != nil {
			sr.Status = "failed"
			sr.Error = execErr.Error()
			failedStages[stage.Name] = true
			result.Status = "failed"
			continue
		}

		sr.Status = "success"
		stageData[stage.Name] = outputs

		for port, val := range outputs {
			artID := fmt.Sprintf("%s-%s-%s-%d", config.Pipeline.Name, stage.Name, port, ts)
			sr.Outputs[port] = artID

			artInfo := &ArtifactInfo{
				Stage: stage.Name,
				Port:  port,
			}

			var inputArtIDs []string
			for _, ref := range stage.Inputs {
				parts := strings.SplitN(ref, ".", 2)
				if len(parts) == 2 {
					if sr2, ok := result.Stages[parts[0]]; ok {
						if aid, ok := sr2.Outputs[parts[1]]; ok {
							inputArtIDs = append(inputArtIDs, aid)
						}
					}
				}
			}

			switch v := val.(type) {
			case *Dataset:
				artInfo.Type = "dataset"
				colTypes := make([]string, len(v.Columns))
				for i, c := range v.Columns {
					if t, ok := v.Types[c]; ok {
						colTypes[i] = t
					} else {
						colTypes[i] = "numeric"
					}
				}
				artInfo.Summary = map[string]interface{}{
					"rows":         len(v.Rows),
					"columns":      len(v.Columns),
					"column_names": v.Columns,
					"column_types": colTypes,
				}
			case *TrainedModel:
				artInfo.Type = "model"
				artInfo.Summary = map[string]interface{}{
					"algorithm":   v.Algorithm,
					"target":      v.Target,
					"features":    v.Features,
					"hyperparams": v.Hyperparams,
				}
			case *EvalReport:
				artInfo.Type = "report"
				artInfo.Summary = map[string]interface{}{
					"metrics": v.Metrics,
					"pass":    v.Pass,
				}
			case *RegistryEntry:
				artInfo.Type = "entry"
				artInfo.Summary = map[string]interface{}{
					"name":    v.Name,
					"version": v.Version,
					"stage":   v.Stage,
				}
			default:
				artInfo.Type = "dataset"
				artInfo.Summary = map[string]interface{}{}
			}

			result.Artifacts[artID] = artInfo
			SaveArtifactMeta(ArtifactMeta{
				ID:        artID,
				Stage:     stage.Name,
				Port:      port,
				Type:      artInfo.Type,
				Inputs:    inputArtIDs,
				Outputs:   []string{},
				Timestamp: ts,
			})
		}
	}

	for artID, art := range result.Artifacts {
		for _, otherArt := range result.Artifacts {
			_ = otherArt
		}
		_ = artID
		_ = art
	}
	updateArtifactOutputs(result)

	ensureMLPipeDir()
	runData, _ := json.MarshalIndent(result, "", "  ")
	runFile := fmt.Sprintf("/app/.mlpipe/runs/%s-%d.json", config.Pipeline.Name, ts)
	os.MkdirAll("/app/.mlpipe/runs", 0755)
	os.WriteFile(runFile, runData, 0644)

	return result
}

func updateArtifactOutputs(result *PipelineResult) {
	artMetas := LoadArtifactMetas()
	for id, meta := range artMetas {
		for _, otherMeta := range artMetas {
			for _, inp := range otherMeta.Inputs {
				if inp == id {
					found := false
					for _, o := range meta.Outputs {
						if o == otherMeta.ID {
							found = true
						}
					}
					if !found {
						meta.Outputs = append(meta.Outputs, otherMeta.ID)
						artMetas[id] = meta
					}
				}
			}
		}
	}
	SaveAllArtifactMetas(artMetas)
}

func resolveInputs(stage StageConfig, stageData map[string]map[string]interface{}) map[string]interface{} {
	inputs := make(map[string]interface{})

	explicitInputs := stage.Inputs
	if explicitInputs == nil {
		explicitInputs = make(map[string]string)
	}

	if len(explicitInputs) == 0 {
		switch stage.Type {
		case "transform", "split":
			for _, dep := range stage.DependsOn {
				if sd, ok := stageData[dep]; ok {
					if d, ok := sd["data"]; ok {
						inputs["data"] = d
						break
					}
					if d, ok := sd["train"]; ok {
						inputs["data"] = d
						break
					}
				}
			}
		case "train":
			for _, dep := range stage.DependsOn {
				if sd, ok := stageData[dep]; ok {
					if d, ok := sd["data"]; ok {
						inputs["data"] = d
						break
					}
					if d, ok := sd["train"]; ok {
						inputs["data"] = d
						break
					}
				}
			}
		case "evaluate":
			for _, dep := range stage.DependsOn {
				if sd, ok := stageData[dep]; ok {
					if m, ok := sd["model"]; ok {
						inputs["model"] = m
					}
					if d, ok := sd["test"]; ok {
						inputs["data"] = d
					} else if d, ok := sd["data"]; ok {
						if _, set := inputs["data"]; !set {
							inputs["data"] = d
						}
					}
				}
			}
		case "register":
			for _, dep := range stage.DependsOn {
				if sd, ok := stageData[dep]; ok {
					if m, ok := sd["model"]; ok {
						inputs["model"] = m
					}
					if r, ok := sd["report"]; ok {
						inputs["report"] = r
					}
					if e, ok := sd["entry"]; ok {
						inputs["entry"] = e
					}
				}
			}
		}
	} else {
		for port, ref := range explicitInputs {
			parts := strings.SplitN(ref, ".", 2)
			if len(parts) != 2 {
				continue
			}
			srcStage, srcPort := parts[0], parts[1]
			if sd, ok := stageData[srcStage]; ok {
				if val, ok := sd[srcPort]; ok {
					inputs[port] = val
				}
			}
		}
	}

	return inputs
}

func executeStage(stage StageConfig, inputs map[string]interface{}) (map[string]interface{}, error) {
	var params map[string]interface{}
	if len(stage.Params) > 0 {
		d := json.NewDecoder(strings.NewReader(string(stage.Params)))
		d.UseNumber()
		if err := d.Decode(&params); err != nil {
			return nil, fmt.Errorf("invalid params for stage '%s': %s", stage.Name, err.Error())
		}
	}
	if params == nil {
		params = make(map[string]interface{})
	}

	switch stage.Type {
	case "data-source":
		return executeDataSource(params)
	case "transform":
		ds, ok := inputs["data"].(*Dataset)
		if !ok {
			return nil, fmt.Errorf("stage '%s': missing or invalid data input", stage.Name)
		}
		return executeTransform(ds, params)
	case "split":
		ds, ok := inputs["data"].(*Dataset)
		if !ok {
			return nil, fmt.Errorf("stage '%s': missing or invalid data input", stage.Name)
		}
		return executeSplit(ds, params)
	case "train":
		ds, ok := inputs["data"].(*Dataset)
		if !ok {
			return nil, fmt.Errorf("stage '%s': missing or invalid data input", stage.Name)
		}
		return executeTrain(ds, params)
	case "evaluate":
		model, ok := inputs["model"].(*TrainedModel)
		if !ok {
			return nil, fmt.Errorf("stage '%s': missing or invalid model input", stage.Name)
		}
		ds, ok := inputs["data"].(*Dataset)
		if !ok {
			return nil, fmt.Errorf("stage '%s': missing or invalid data input", stage.Name)
		}
		return executeEvaluate(model, ds, params)
	case "register":
		model, _ := inputs["model"].(*TrainedModel)
		report, _ := inputs["report"].(*EvalReport)
		return executeRegister(model, report, params)
	default:
		return nil, fmt.Errorf("unknown stage type: %s", stage.Type)
	}
}

func executeDataSource(params map[string]interface{}) (map[string]interface{}, error) {
	path := getStringParam(params, "path", "")
	if path == "" {
		return nil, fmt.Errorf("data-source: missing 'path' param")
	}

	var schema map[string]string
	if s, ok := params["schema"]; ok {
		if sm, ok := s.(map[string]interface{}); ok {
			schema = make(map[string]string)
			for k, v := range sm {
				if vs, ok := v.(string); ok {
					schema[k] = vs
				}
			}
		}
	}

	ds, err := LoadCSV(path, schema)
	if err != nil {
		return nil, fmt.Errorf("data-source: %s", err.Error())
	}

	return map[string]interface{}{"data": ds}, nil
}

func executeTransform(ds *Dataset, params map[string]interface{}) (map[string]interface{}, error) {
	opsRaw, ok := params["operations"]
	if !ok {
		return map[string]interface{}{"data": ds}, nil
	}
	opsSlice, ok := opsRaw.([]interface{})
	if !ok {
		return nil, fmt.Errorf("transform: 'operations' must be an array")
	}

	current := ds.Copy()
	for _, opRaw := range opsSlice {
		opMap, ok := opRaw.(map[string]interface{})
		if !ok {
			return nil, fmt.Errorf("transform: each operation must be an object")
		}
		opName := getStringParam(opMap, "op", "")
		var err error
		current, err = ApplyTransform(current, opName, opMap)
		if err != nil {
			return nil, fmt.Errorf("transform op '%s': %s", opName, err.Error())
		}
	}

	return map[string]interface{}{"data": current}, nil
}

func executeSplit(ds *Dataset, params map[string]interface{}) (map[string]interface{}, error) {
	ratio := getFloatParam(params, "ratio", 0.8)
	seed := getIntParam(params, "seed", 42)
	stratify := getStringParam(params, "stratify", "")

	train, test := SplitDataset(ds, ratio, seed, stratify)
	return map[string]interface{}{"train": train, "test": test}, nil
}

func executeTrain(ds *Dataset, params map[string]interface{}) (map[string]interface{}, error) {
	algorithm := getStringParam(params, "algorithm", "")
	target := getStringParam(params, "target", "")
	if algorithm == "" || target == "" {
		return nil, fmt.Errorf("train: 'algorithm' and 'target' are required")
	}

	var features []string
	if f, ok := params["features"]; ok {
		if fs, ok := f.([]interface{}); ok {
			for _, fi := range fs {
				if s, ok := fi.(string); ok {
					features = append(features, s)
				}
			}
		}
	}

	hp := make(map[string]interface{})
	if h, ok := params["hyperparams"]; ok {
		if hm, ok := h.(map[string]interface{}); ok {
			hp = hm
		}
	}

	model, predictions, err := TrainModel(ds, algorithm, target, features, hp)
	if err != nil {
		return nil, fmt.Errorf("train: %s", err.Error())
	}

	return map[string]interface{}{"model": model, "predictions": predictions}, nil
}

func executeEvaluate(model *TrainedModel, ds *Dataset, params map[string]interface{}) (map[string]interface{}, error) {
	var metricNames []string
	if m, ok := params["metrics"]; ok {
		if ms, ok := m.([]interface{}); ok {
			for _, mi := range ms {
				if s, ok := mi.(string); ok {
					metricNames = append(metricNames, s)
				}
			}
		}
	}

	thresholds := make(map[string]float64)
	if t, ok := params["threshold"]; ok {
		if tm, ok := t.(map[string]interface{}); ok {
			for k, v := range tm {
				switch val := v.(type) {
				case float64:
					thresholds[k] = val
				case json.Number:
					f, _ := val.Float64()
					thresholds[k] = f
				}
			}
		}
	}

	predictions, scores := PredictDataset(model, ds)
	actuals := getColumnFloat(ds, model.Target)

	report := ComputeMetrics(predictions, scores, actuals, metricNames, thresholds, model.IsClassification)
	return map[string]interface{}{"report": report}, nil
}

func executeRegister(model *TrainedModel, report *EvalReport, params map[string]interface{}) (map[string]interface{}, error) {
	modelName := getStringParam(params, "model_name", "")
	if modelName == "" {
		return nil, fmt.Errorf("register: 'model_name' is required")
	}
	stage := getStringParam(params, "stage", "staging")

	var tags []string
	if t, ok := params["tags"]; ok {
		if ts, ok := t.([]interface{}); ok {
			for _, ti := range ts {
				if s, ok := ti.(string); ok {
					tags = append(tags, s)
				}
			}
		}
	}

	var promotionRules map[string]map[string]float64
	if pr, ok := params["promotion_rules"]; ok {
		if prm, ok := pr.(map[string]interface{}); ok {
			promotionRules = make(map[string]map[string]float64)
			for stg, v := range prm {
				if vm, ok := v.(map[string]interface{}); ok {
					promotionRules[stg] = make(map[string]float64)
					for mk, mv := range vm {
						switch val := mv.(type) {
						case float64:
							promotionRules[stg][mk] = val
						case json.Number:
							f, _ := val.Float64()
							promotionRules[stg][mk] = f
						}
					}
				}
			}
		}
	}

	metrics := make(map[string]interface{})
	hp := make(map[string]interface{})
	artRefs := make(map[string]string)

	if report != nil {
		metrics = report.Metrics
	}
	if model != nil {
		hp = model.Hyperparams
	}

	entry := RegisterModel(modelName, stage, tags, metrics, hp, artRefs, promotionRules)
	return map[string]interface{}{"entry": entry}, nil
}
