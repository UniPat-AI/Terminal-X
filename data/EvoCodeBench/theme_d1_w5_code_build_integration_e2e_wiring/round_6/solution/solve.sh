#!/bin/bash
set -e
cd /app

########################################
# profile.go - Critical path analysis
########################################
cat > profile.go << 'GOEOF'
package main

type BuildProfile struct {
	CriticalPath   []string `json:"critical_path"`
	CriticalPathMs int64    `json:"critical_path_ms"`
}

func ComputeProfile(results []TargetResult, dag *DAG) *BuildProfile {
	empty := &BuildProfile{CriticalPath: []string{}, CriticalPathMs: 0}

	// Build weight map for successfully executed targets
	weights := map[string]int64{}
	hasBuilt := false
	for _, r := range results {
		switch r.Status {
		case "built":
			weights[r.Name] = r.DurationMs
			hasBuilt = true
		case "cached":
			weights[r.Name] = 0
		}
	}

	if !hasBuilt {
		return empty
	}

	// Get topo order of included targets
	allTopo, err := dag.TopologicalSort()
	if err != nil {
		return empty
	}
	var topo []string
	for _, name := range allTopo {
		if _, ok := weights[name]; ok {
			topo = append(topo, name)
		}
	}

	if len(topo) == 0 {
		return empty
	}

	// Compute earliest finish time for each target
	// ef[t] = max(ef[dep] for dep in deps(t)) + weight(t)
	ef := make(map[string]int64)
	pathLen := make(map[string]int)
	parent := make(map[string]string)

	for _, name := range topo {
		target := dag.GetTarget(name)

		var bestEF int64
		bestPL := 0
		bestParent := ""

		if target != nil {
			for _, dep := range target.Dependencies {
				if _, ok := weights[dep]; !ok {
					continue
				}
				depEF := ef[dep]
				depPL := pathLen[dep]
				if depEF > bestEF ||
					(depEF == bestEF && depPL > bestPL) ||
					(depEF == bestEF && depPL == bestPL && (bestParent == "" || dep < bestParent)) {
					bestEF = depEF
					bestPL = depPL
					bestParent = dep
				}
			}
		}

		ef[name] = bestEF + weights[name]
		pathLen[name] = bestPL + 1
		parent[name] = bestParent
	}

	// Find sink (highest ef, tie-break: more path targets, then lex smaller name)
	sink := ""
	for _, name := range topo {
		if sink == "" ||
			ef[name] > ef[sink] ||
			(ef[name] == ef[sink] && pathLen[name] > pathLen[sink]) ||
			(ef[name] == ef[sink] && pathLen[name] == pathLen[sink] && name < sink) {
			sink = name
		}
	}

	// Reconstruct path from sink back to root
	var path []string
	for current := sink; current != ""; current = parent[current] {
		path = append([]string{current}, path...)
	}

	return &BuildProfile{
		CriticalPath:   path,
		CriticalPathMs: ef[sink],
	}
}
GOEOF

########################################
# main.go - Add --profile flag and profile output
########################################
python3 << 'PYEOF'
with open('main.go', 'r') as f:
    content = f.read()

if '--profile' not in content:
    # Add --profile flag after --keep-going
    content = content.replace(
        'keepGoing := fs.Bool("keep-going", false, "continue after failures")',
        'keepGoing := fs.Bool("keep-going", false, "continue after failures")\n\tprofileFlag := fs.Bool("profile", false, "include critical path analysis")'
    )

    # Add Profile field to Report struct
    content = content.replace(
        'Summary  ReportSummary  `json:"summary"`',
        'Summary  ReportSummary  `json:"summary"`\n\tProfile  *BuildProfile  `json:"profile,omitempty"`'
    )

    # Add profile computation after report generation
    content = content.replace(
        'report := makeReport(merged.PipelineName, results)',
        'report := makeReport(merged.PipelineName, results)\n\tif *profileFlag {\n\t\treport.Profile = ComputeProfile(results, dag)\n\t}'
    )

    with open('main.go', 'w') as f:
        f.write(content)
PYEOF

########################################
# Build
########################################
go build -o buildctl .
