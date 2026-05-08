#!/bin/bash
set -e
cd /app

# Add compare command to main.go
sed -i 's/case "artifacts":/case "compare":\n\t\terr = cmdCompare(args)\n\tcase "artifacts":/' main.go

# Create compare.go
cat > compare.go << 'GOEOF'
package main

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

type CompareResult struct {
	Pipelines      []string                     `json:"pipelines"`
	SharedMetrics  []string                     `json:"shared_metrics"`
	Experiments    []CompareExperiment          `json:"experiments"`
	ParetoFrontier []string                     `json:"pareto_frontier"`
	Correlations   map[string]CorrelationResult `json:"correlations"`
	Summary        CompareSummary               `json:"summary"`
}

type CompareExperiment struct {
	ID              string             `json:"id"`
	Pipeline        string             `json:"pipeline"`
	Metrics         map[string]float64 `json:"metrics"`
	Normalized      map[string]float64 `json:"normalized"`
	CompositeScore  float64            `json:"composite_score"`
	Rank            int                `json:"rank"`
	IsParetoOptimal bool               `json:"is_pareto_optimal"`
	DominanceDepth  int                `json:"dominance_depth"`
}

type CorrelationResult struct {
	SpearmanRho *float64 `json:"spearman_rho"`
	KendallTau  *float64 `json:"kendall_tau"`
	N           int      `json:"n"`
}

type CompareSummary struct {
	TotalExperiments  int            `json:"total_experiments"`
	ParetoCount       int            `json:"pareto_count"`
	MaxDominanceDepth int            `json:"max_dominance_depth"`
	BestExperiment    BestExpSummary `json:"best_experiment"`
}

type BestExpSummary struct {
	ID             string  `json:"id"`
	Pipeline       string  `json:"pipeline"`
	CompositeScore float64 `json:"composite_score"`
}

type normalizedExp struct {
	id         string
	pipeline   string
	metrics    map[string]float64
	normalized map[string]float64
	composite  float64
}

func cmdCompare(args []string) error {
	if len(args) < 2 {
		return fmt.Errorf("usage: mlpipe compare <pipeline1.yaml> <pipeline2.yaml> ...")
	}

	type pipelineInfo struct {
		pipeline *Pipeline
		name     string
	}
	var pipelines []pipelineInfo
	pipelineNames := []string{}

	for _, path := range args {
		p, err := loadPipeline(path)
		if err != nil {
			return fmt.Errorf("loading %s: %w", path, err)
		}
		pipelines = append(pipelines, pipelineInfo{pipeline: p, name: p.Name})
		pipelineNames = append(pipelineNames, p.Name)
	}

	// Generate expected experiment IDs for each pipeline
	type expRef struct {
		id       string
		pipeline string
	}
	allExpRefs := make(map[string]expRef)

	for _, pi := range pipelines {
		combos := expandParameters(pi.pipeline.Parameters)
		if len(combos) == 0 {
			combos = []map[string]interface{}{{}}
		}
		foundAny := false
		for _, combo := range combos {
			eid := experimentID(combo)
			if existing, ok := allExpRefs[eid]; ok && existing.pipeline != pi.name {
				return fmt.Errorf("experiment ID collision: %q appears in both %q and %q", eid, existing.pipeline, pi.name)
			}
			stateDir := filepath.Join(".mlpipe", "state", eid)
			if _, err := os.Stat(stateDir); err == nil {
				allExpRefs[eid] = expRef{id: eid, pipeline: pi.name}
				foundAny = true
			}
		}
		if !foundAny {
			return fmt.Errorf("no completed experiments found for pipeline %q", pi.name)
		}
	}

	// Find shared objective metrics
	type metricObj struct {
		objective string
	}
	pipelineMetrics := make([]map[string]metricObj, len(pipelines))
	for i, pi := range pipelines {
		m := make(map[string]metricObj)
		for _, stage := range pi.pipeline.Stages {
			for _, met := range stage.Metrics {
				if met.Objective == "minimize" || met.Objective == "maximize" {
					m[met.Name] = metricObj{objective: met.Objective}
				}
			}
		}
		pipelineMetrics[i] = m
	}

	sharedMetrics := []string{}
	sharedObj := make(map[string]string)
	for name, info := range pipelineMetrics[0] {
		shared := true
		for i := 1; i < len(pipelineMetrics); i++ {
			if _, ok := pipelineMetrics[i][name]; !ok {
				shared = false
				break
			}
		}
		if shared {
			sharedMetrics = append(sharedMetrics, name)
			sharedObj[name] = info.objective
		}
	}
	sort.Strings(sharedMetrics)

	if len(sharedMetrics) == 0 {
		return fmt.Errorf("no shared objective metrics found across pipelines")
	}

	// Collect experiment data
	type expData struct {
		id       string
		pipeline string
		metrics  map[string]float64
	}
	var experiments []expData

	for eid, ref := range allExpRefs {
		stateDir := filepath.Join(".mlpipe", "state", eid)
		entries, err := os.ReadDir(stateDir)
		if err != nil {
			continue
		}
		metrics := make(map[string]float64)
		for _, entry := range entries {
			if !strings.HasSuffix(entry.Name(), ".json") {
				continue
			}
			data, err := os.ReadFile(filepath.Join(stateDir, entry.Name()))
			if err != nil {
				continue
			}
			var status StageStatus
			if err := json.Unmarshal(data, &status); err != nil {
				continue
			}
			for _, m := range status.Metrics {
				metrics[m.Name] = m.Value
			}
		}
		// Check if experiment has all shared metrics
		hasAll := true
		for _, sm := range sharedMetrics {
			if _, ok := metrics[sm]; !ok {
				hasAll = false
				break
			}
		}
		if hasAll {
			experiments = append(experiments, expData{
				id:       eid,
				pipeline: ref.pipeline,
				metrics:  metrics,
			})
		}
	}

	if len(experiments) == 0 {
		return fmt.Errorf("no experiments have all shared metrics")
	}

	// Sort experiments by ID for deterministic processing
	sort.Slice(experiments, func(i, j int) bool {
		return experiments[i].id < experiments[j].id
	})

	// Min-max normalization
	mins := make(map[string]float64)
	maxs := make(map[string]float64)
	for _, m := range sharedMetrics {
		mins[m] = math.Inf(1)
		maxs[m] = math.Inf(-1)
	}
	for _, exp := range experiments {
		for _, m := range sharedMetrics {
			v := exp.metrics[m]
			if v < mins[m] {
				mins[m] = v
			}
			if v > maxs[m] {
				maxs[m] = v
			}
		}
	}

	var normExps []normalizedExp
	for _, exp := range experiments {
		norm := make(map[string]float64)
		sum := 0.0
		for _, m := range sharedMetrics {
			v := exp.metrics[m]
			rng := maxs[m] - mins[m]
			var nv float64
			if rng == 0 {
				nv = 0.5
			} else {
				nv = (v - mins[m]) / rng
			}
			if sharedObj[m] == "minimize" {
				nv = 1 - nv
			}
			norm[m] = nv
			sum += nv
		}
		composite := sum / float64(len(sharedMetrics))
		normExps = append(normExps, normalizedExp{
			id:         exp.id,
			pipeline:   exp.pipeline,
			metrics:    exp.metrics,
			normalized: norm,
			composite:  composite,
		})
	}

	// Sort by composite score descending, then ID alphabetically
	sort.Slice(normExps, func(i, j int) bool {
		if normExps[i].composite != normExps[j].composite {
			return normExps[i].composite > normExps[j].composite
		}
		return normExps[i].id < normExps[j].id
	})

	// Assign ranks (dense ranking - no gaps)
	ranks := make(map[string]int)
	currentRank := 1
	for i, exp := range normExps {
		if i > 0 && exp.composite != normExps[i-1].composite {
			currentRank++
		}
		ranks[exp.id] = currentRank
	}

	// Pareto frontier
	paretoSet := make(map[string]bool)
	for i, a := range normExps {
		dominated := false
		for j, b := range normExps {
			if i == j {
				continue
			}
			if dominates(b.normalized, a.normalized, sharedMetrics) {
				dominated = true
				break
			}
		}
		if !dominated {
			paretoSet[a.id] = true
		}
	}
	var paretoFrontier []string
	for id := range paretoSet {
		paretoFrontier = append(paretoFrontier, id)
	}
	sort.Strings(paretoFrontier)

	// Dominance depth (iterative Pareto peeling)
	depthMap := computeDominanceDepth(normExps, sharedMetrics)
	maxDepth := 0
	for _, d := range depthMap {
		if d > maxDepth {
			maxDepth = d
		}
	}

	// Spearman and Kendall correlations
	correlations := make(map[string]CorrelationResult)
	n := len(normExps)
	for i := 0; i < len(sharedMetrics); i++ {
		for j := i + 1; j < len(sharedMetrics); j++ {
			m1 := sharedMetrics[i]
			m2 := sharedMetrics[j]
			key := m1 + "_vs_" + m2
			if n < 3 {
				correlations[key] = CorrelationResult{SpearmanRho: nil, KendallTau: nil, N: n}
			} else {
				rho := spearmanCorrelation(normExps, m1, m2)
				rhoR := math.Round(rho*10000) / 10000
				tau := kendallTauB(normExps, m1, m2)
				correlations[key] = CorrelationResult{SpearmanRho: &rhoR, KendallTau: tau, N: n}
			}
		}
	}

	// Build output
	var outExps []CompareExperiment
	for _, exp := range normExps {
		outExps = append(outExps, CompareExperiment{
			ID:              exp.id,
			Pipeline:        exp.pipeline,
			Metrics:         exp.metrics,
			Normalized:      exp.normalized,
			CompositeScore:  exp.composite,
			Rank:            ranks[exp.id],
			IsParetoOptimal: paretoSet[exp.id],
			DominanceDepth:  depthMap[exp.id],
		})
	}

	// Sort by rank ascending, then ID
	sort.Slice(outExps, func(i, j int) bool {
		if outExps[i].Rank != outExps[j].Rank {
			return outExps[i].Rank < outExps[j].Rank
		}
		return outExps[i].ID < outExps[j].ID
	})

	best := outExps[0]
	result := CompareResult{
		Pipelines:      pipelineNames,
		SharedMetrics:  sharedMetrics,
		Experiments:    outExps,
		ParetoFrontier: paretoFrontier,
		Correlations:   correlations,
		Summary: CompareSummary{
			TotalExperiments:  len(outExps),
			ParetoCount:       len(paretoFrontier),
			MaxDominanceDepth: maxDepth,
			BestExperiment: BestExpSummary{
				ID:             best.ID,
				Pipeline:       best.Pipeline,
				CompositeScore: best.CompositeScore,
			},
		},
	}

	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	return enc.Encode(result)
}

func dominates(a, b map[string]float64, metrics []string) bool {
	allGE := true
	anyGT := false
	for _, m := range metrics {
		if a[m] < b[m] {
			allGE = false
			break
		}
		if a[m] > b[m] {
			anyGT = true
		}
	}
	return allGE && anyGT
}

func computeDominanceDepth(exps []normalizedExp, metrics []string) map[string]int {
	depths := make(map[string]int)
	remaining := make([]int, len(exps))
	for i := range remaining {
		remaining[i] = i
	}
	depth := 0
	for len(remaining) > 0 {
		nonDominated := []int{}
		for _, i := range remaining {
			dominated := false
			for _, j := range remaining {
				if i == j {
					continue
				}
				if dominates(exps[j].normalized, exps[i].normalized, metrics) {
					dominated = true
					break
				}
			}
			if !dominated {
				nonDominated = append(nonDominated, i)
			}
		}
		for _, i := range nonDominated {
			depths[exps[i].id] = depth
		}
		ndSet := make(map[int]bool)
		for _, i := range nonDominated {
			ndSet[i] = true
		}
		newRemaining := []int{}
		for _, i := range remaining {
			if !ndSet[i] {
				newRemaining = append(newRemaining, i)
			}
		}
		remaining = newRemaining
		depth++
	}
	return depths
}

func sign(x float64) int {
	if x > 0 {
		return 1
	}
	if x < 0 {
		return -1
	}
	return 0
}

func kendallTauB(exps []normalizedExp, m1, m2 string) *float64 {
	n := len(exps)
	if n < 3 {
		return nil
	}
	concordant := 0
	discordant := 0
	tiedFirst := 0
	tiedSecond := 0
	// tiedBoth not counted in any bucket
	for i := 0; i < n; i++ {
		for j := i + 1; j < n; j++ {
			a1 := exps[i].metrics[m1]
			a2 := exps[j].metrics[m1]
			b1 := exps[i].metrics[m2]
			b2 := exps[j].metrics[m2]
			sa := sign(a1 - a2)
			sb := sign(b1 - b2)
			if sa == 0 && sb == 0 {
				// tied on both, skip
				continue
			} else if sa == 0 {
				tiedFirst++
			} else if sb == 0 {
				tiedSecond++
			} else if sa == sb {
				concordant++
			} else {
				discordant++
			}
		}
	}
	denom1 := float64(concordant + discordant + tiedFirst)
	denom2 := float64(concordant + discordant + tiedSecond)
	if denom1 == 0 || denom2 == 0 {
		return nil
	}
	tau := float64(concordant-discordant) / math.Sqrt(denom1*denom2)
	rounded := math.Round(tau*10000) / 10000
	return &rounded
}

func spearmanCorrelation(exps []normalizedExp, m1, m2 string) float64 {
	n := len(exps)
	vals1 := make([]float64, n)
	vals2 := make([]float64, n)
	for i, exp := range exps {
		vals1[i] = exp.metrics[m1]
		vals2[i] = exp.metrics[m2]
	}
	ranks1 := fractionalRanks(vals1)
	ranks2 := fractionalRanks(vals2)
	sumD2 := 0.0
	for i := 0; i < n; i++ {
		d := ranks1[i] - ranks2[i]
		sumD2 += d * d
	}
	nf := float64(n)
	return 1 - (6*sumD2)/(nf*(nf*nf-1))
}

func fractionalRanks(vals []float64) []float64 {
	n := len(vals)
	type indexedVal struct {
		val float64
		idx int
	}
	sorted := make([]indexedVal, n)
	for i, v := range vals {
		sorted[i] = indexedVal{val: v, idx: i}
	}
	sort.Slice(sorted, func(i, j int) bool {
		return sorted[i].val < sorted[j].val
	})
	ranks := make([]float64, n)
	i := 0
	for i < n {
		j := i + 1
		for j < n && sorted[j].val == sorted[i].val {
			j++
		}
		avgRank := 0.0
		for k := i; k < j; k++ {
			avgRank += float64(k + 1)
		}
		avgRank /= float64(j - i)
		for k := i; k < j; k++ {
			ranks[sorted[k].idx] = avgRank
		}
		i = j
	}
	return ranks
}
GOEOF

go build -o mlpipe .
