#!/bin/bash
set -e
cd /app

# Round 5 runs on top of rounds 1-4 state. Only R5-specific changes needed.

# === R5 Change 1: Add export command to main.go ===
sed -i 's/default:/case "export":\
		err = cmdExport(args)\
	default:/' main.go

# === R5 Change 2: Create export.go ===
cat > export.go << 'GOEOF'
package main

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
)

func cmdExport(args []string) error {
	if len(args) < 1 {
		return fmt.Errorf("usage: mlpipe export <pipeline.yaml> [flags]")
	}

	pipelinePath := args[0]
	sortBy := "experiment_id"
	descending := false
	format := "csv"
	var filters []string

	for i := 1; i < len(args); i++ {
		switch args[i] {
		case "--sort-by":
			if i+1 >= len(args) {
				return fmt.Errorf("--sort-by requires a column name")
			}
			i++
			sortBy = args[i]
		case "--descending":
			descending = true
		case "--format":
			if i+1 >= len(args) {
				return fmt.Errorf("--format requires a format name")
			}
			i++
			format = args[i]
			if format != "csv" && format != "json" && format != "markdown" {
				return fmt.Errorf("unknown format: %s", format)
			}
		case "--filter":
			if i+1 >= len(args) {
				return fmt.Errorf("--filter requires an expression")
			}
			i++
			filters = append(filters, args[i])
		}
	}

	pipeline, err := loadPipeline(pipelinePath)
	if err != nil {
		return err
	}

	paramNames := make([]string, 0, len(pipeline.Parameters))
	for name := range pipeline.Parameters {
		paramNames = append(paramNames, name)
	}
	sort.Strings(paramNames)

	metricSet := map[string]bool{}
	var metricNames []string
	for _, stage := range pipeline.Stages {
		for _, m := range stage.Metrics {
			if !metricSet[m.Name] {
				metricSet[m.Name] = true
				metricNames = append(metricNames, m.Name)
			}
		}
	}
	sort.Strings(metricNames)

	objectives := make(map[string]string)
	for _, stage := range pipeline.Stages {
		for _, m := range stage.Metrics {
			if m.Objective != "" && m.Objective != "report" {
				objectives[m.Name] = m.Objective
			}
		}
	}

	metricObjective := make(map[string]string)
	for _, stage := range pipeline.Stages {
		for _, m := range stage.Metrics {
			metricObjective[m.Name] = m.Objective
		}
	}

	stateDir := filepath.Join(".mlpipe", "state")
	entries, err := os.ReadDir(stateDir)
	if err != nil {
		return fmt.Errorf("pipeline has not been run: %v", err)
	}

	var experiments []ExperimentResult
	for _, entry := range entries {
		if !entry.IsDir() || !strings.HasPrefix(entry.Name(), "exp_") {
			continue
		}
		expDir := filepath.Join(stateDir, entry.Name())
		files, err := os.ReadDir(expDir)
		if err != nil {
			continue
		}
		metrics := make(map[string]float64)
		for _, f := range files {
			if !strings.HasSuffix(f.Name(), ".json") {
				continue
			}
			data, err := os.ReadFile(filepath.Join(expDir, f.Name()))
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
		if len(metrics) > 0 {
			experiments = append(experiments, ExperimentResult{
				ID:      entry.Name(),
				Metrics: metrics,
			})
		}
	}

	if len(experiments) == 0 {
		return fmt.Errorf("no experiments found")
	}

	compositeScores, normalizedMetrics, _, _, _ := computeCompositeScores(experiments, objectives)

	paretoFlags := computePareto(experiments, objectives)

	// Build header
	header := []string{"experiment_id"}
	header = append(header, paramNames...)
	for _, mn := range metricNames {
		header = append(header, mn)
		header = append(header, mn+"_norm")
	}
	header = append(header, "composite_score")
	header = append(header, "pareto_optimal")

	// Validate sort column
	validCol := false
	for _, h := range header {
		if h == sortBy {
			validCol = true
			break
		}
	}
	if !validCol {
		return fmt.Errorf("unknown column: %s", sortBy)
	}

	// Validate filter columns
	filterColNames := buildFilterableColumns(header)
	for _, f := range filters {
		col, _, _, err := parseFilter(f)
		if err != nil {
			return err
		}
		if !filterColNames[col] {
			return fmt.Errorf("unknown column in filter: %s", col)
		}
	}

	type csvRow struct {
		expID  string
		fields map[string]string
	}
	var rows []csvRow

	for _, exp := range experiments {
		fields := make(map[string]string)
		fields["experiment_id"] = exp.ID

		pvals := parseExpParams(exp.ID, paramNames)
		for _, pn := range paramNames {
			fields[pn] = pvals[pn]
		}

		for _, mn := range metricNames {
			if val, ok := exp.Metrics[mn]; ok {
				fields[mn] = strconv.FormatFloat(val, 'f', -1, 64)
			}
			obj := metricObjective[mn]
			if obj != "" && obj != "report" {
				if nm, ok := normalizedMetrics[exp.ID]; ok {
					if nv, ok2 := nm[mn]; ok2 {
						fields[mn+"_norm"] = strconv.FormatFloat(nv, 'f', 4, 64)
					}
				}
			}
			// report metrics: _norm is empty (default "")
		}

		if cs, ok := compositeScores[exp.ID]; ok {
			fields["composite_score"] = strconv.FormatFloat(cs, 'f', 4, 64)
		}

		if paretoFlags[exp.ID] {
			fields["pareto_optimal"] = "yes"
		} else {
			fields["pareto_optimal"] = "no"
		}

		rows = append(rows, csvRow{expID: exp.ID, fields: fields})
	}

	// Apply filters
	var filteredRows []csvRow
	for _, row := range rows {
		if matchFilters(row.fields, filters) {
			filteredRows = append(filteredRows, row)
		}
	}
	rows = filteredRows

	// Sort
	sort.Slice(rows, func(i, j int) bool {
		vi := rows[i].fields[sortBy]
		vj := rows[j].fields[sortBy]

		ni, errI := strconv.ParseFloat(vi, 64)
		nj, errJ := strconv.ParseFloat(vj, 64)

		if errI == nil && errJ == nil {
			if ni != nj {
				if descending {
					return ni > nj
				}
				return ni < nj
			}
			return rows[i].expID < rows[j].expID
		}

		if vi != vj {
			if descending {
				return vi > vj
			}
			return vi < vj
		}
		return rows[i].expID < rows[j].expID
	})

	switch format {
	case "csv":
		fmt.Println(strings.Join(header, ","))
		for _, row := range rows {
			var out []string
			for _, h := range header {
				out = append(out, row.fields[h])
			}
			fmt.Println(strings.Join(out, ","))
		}
	case "json":
		var jsonRows []map[string]interface{}
		for _, row := range rows {
			obj := make(map[string]interface{})
			for _, h := range header {
				val := row.fields[h]
				if val == "" {
					obj[h] = nil
				} else if num, err := strconv.ParseFloat(val, 64); err == nil && h != "experiment_id" && !isParamCol(h, paramNames) && h != "pareto_optimal" {
					obj[h] = num
				} else {
					obj[h] = val
				}
			}
			jsonRows = append(jsonRows, obj)
		}
		enc := json.NewEncoder(os.Stdout)
		enc.SetIndent("", "  ")
		enc.Encode(jsonRows)
	case "markdown":
		// Header row
		fmt.Println("| " + strings.Join(header, " | ") + " |")
		// Separator row
		var seps []string
		for _, h := range header {
			if h == "experiment_id" || isParamCol(h, paramNames) {
				seps = append(seps, "---")
			} else {
				seps = append(seps, "---:")
			}
		}
		fmt.Println("| " + strings.Join(seps, " | ") + " |")
		// Data rows
		for _, row := range rows {
			var vals []string
			for _, h := range header {
				vals = append(vals, row.fields[h])
			}
			fmt.Println("| " + strings.Join(vals, " | ") + " |")
		}
	}

	return nil
}

func isParamCol(col string, paramNames []string) bool {
	for _, p := range paramNames {
		if col == p {
			return true
		}
	}
	return false
}

func computePareto(experiments []ExperimentResult, objectives map[string]string) map[string]bool {
	result := make(map[string]bool)

	if len(objectives) == 0 {
		for _, exp := range experiments {
			result[exp.ID] = true
		}
		return result
	}

	objMetrics := make([]string, 0, len(objectives))
	for m := range objectives {
		objMetrics = append(objMetrics, m)
	}
	sort.Strings(objMetrics)

	for _, exp := range experiments {
		dominated := false
		for _, other := range experiments {
			if exp.ID == other.ID {
				continue
			}
			allGE := true
			anyBetter := false
			for _, m := range objMetrics {
				ev := directedValue(exp.Metrics[m], objectives[m])
				ov := directedValue(other.Metrics[m], objectives[m])
				if ov < ev {
					allGE = false
					break
				}
				if ov > ev {
					anyBetter = true
				}
			}
			if allGE && anyBetter {
				dominated = true
				break
			}
		}
		result[exp.ID] = !dominated
	}
	return result
}

func directedValue(val float64, objective string) float64 {
	if objective == "minimize" {
		return -val
	}
	return val
}

func parseFilter(expr string) (col string, op string, val string, err error) {
	ops := []string{">=", "<=", "!=", ">", "<", "="}
	for _, o := range ops {
		idx := strings.Index(expr, o)
		if idx > 0 {
			return expr[:idx], o, expr[idx+len(o):], nil
		}
	}
	return "", "", "", fmt.Errorf("invalid filter expression: %s", expr)
}

func buildFilterableColumns(header []string) map[string]bool {
	m := make(map[string]bool)
	for _, h := range header {
		if !strings.HasSuffix(h, "_norm") {
			m[h] = true
		}
	}
	return m
}

func matchFilters(fields map[string]string, filters []string) bool {
	for _, f := range filters {
		col, op, val, err := parseFilter(f)
		if err != nil {
			return false
		}
		fieldVal := fields[col]
		switch op {
		case "=":
			if fieldVal != val {
				return false
			}
		case "!=":
			if fieldVal == val {
				return false
			}
		case ">":
			fv, e1 := strconv.ParseFloat(fieldVal, 64)
			tv, e2 := strconv.ParseFloat(val, 64)
			if e1 != nil || e2 != nil || fv <= tv {
				return false
			}
		case "<":
			fv, e1 := strconv.ParseFloat(fieldVal, 64)
			tv, e2 := strconv.ParseFloat(val, 64)
			if e1 != nil || e2 != nil || fv >= tv {
				return false
			}
		case ">=":
			fv, e1 := strconv.ParseFloat(fieldVal, 64)
			tv, e2 := strconv.ParseFloat(val, 64)
			if e1 != nil || e2 != nil || fv < tv {
				return false
			}
		case "<=":
			fv, e1 := strconv.ParseFloat(fieldVal, 64)
			tv, e2 := strconv.ParseFloat(val, 64)
			if e1 != nil || e2 != nil || fv > tv {
				return false
			}
		}
	}
	return true
}

func parseExpParams(expID string, paramNames []string) map[string]string {
	params := make(map[string]string)
	s := strings.TrimPrefix(expID, "exp_")

	type pp struct {
		name string
		pos  int
	}
	var positions []pp
	for _, name := range paramNames {
		idx := strings.Index(s, name+"=")
		if idx >= 0 {
			positions = append(positions, pp{name, idx})
		}
	}
	sort.Slice(positions, func(i, j int) bool {
		return positions[i].pos < positions[j].pos
	})

	for i, p := range positions {
		valStart := p.pos + len(p.name) + 1
		var valEnd int
		if i+1 < len(positions) {
			valEnd = positions[i+1].pos - 1
		} else {
			valEnd = len(s)
		}
		if valStart <= valEnd {
			params[p.name] = s[valStart:valEnd]
		}
	}
	return params
}

// isNumericColumn returns false for known non-numeric columns
func isNumericColumn(col string, paramNames []string) bool {
	if col == "experiment_id" || col == "pareto_optimal" {
		return false
	}
	for _, p := range paramNames {
		if col == p {
			return false
		}
	}
	return true
}

// Ensure math import is used
var _ = math.NaN
GOEOF

go build -o mlpipe .
