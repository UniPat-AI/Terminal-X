#!/bin/bash
set -e
cd /app

cat > compliance.go << 'GOEOF'
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"sort"
	"strings"
)

func cmdCompliance() {
	maxRisk := 300.0
	maxThreats := 20
	minSnapshots := 1

	for i := 2; i < len(os.Args); i++ {
		switch os.Args[i] {
		case "--max-risk":
			i++
			fmt.Sscanf(os.Args[i], "%f", &maxRisk)
		case "--max-threats":
			i++
			fmt.Sscanf(os.Args[i], "%d", &maxThreats)
		case "--min-snapshots":
			i++
			fmt.Sscanf(os.Args[i], "%d", &minSnapshots)
		}
	}

	if maxRisk <= 0 {
		fmt.Fprintf(os.Stderr, "Error: --max-risk must be > 0\n")
		os.Exit(1)
	}
	if maxThreats <= 0 {
		fmt.Fprintf(os.Stderr, "Error: --max-threats must be > 0\n")
		os.Exit(1)
	}

	type aggSnapshot struct {
		GlobalMeanRisk float64 `json:"global_mean_risk"`
		TotalThreats   int     `json:"total_threats"`
	}

	var snaps []aggSnapshot
	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 1024*1024), 1024*1024)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" {
			continue
		}
		var s aggSnapshot
		if err := json.Unmarshal([]byte(line), &s); err != nil {
			fmt.Fprintf(os.Stderr, "Error: malformed JSON input: %v\n", err)
			os.Exit(2)
		}
		snaps = append(snaps, s)
	}

	if len(snaps) < minSnapshots {
		fmt.Fprintf(os.Stderr, "Error: need at least %d snapshots, got %d\n", minSnapshots, len(snaps))
		os.Exit(1)
	}

	round4 := func(v float64) float64 {
		return math.Round(v*10000) / 10000
	}

	type violation struct {
		Index          int      `json:"index"`
		GlobalMeanRisk float64  `json:"global_mean_risk"`
		TotalThreats   int      `json:"total_threats"`
		Reasons        []string `json:"reasons"`
	}

	var violations []violation
	compliantCount := 0

	var worstRisk float64
	var worstThreats int
	sumRisk := 0.0
	sumThreats := 0

	for i, s := range snaps {
		if s.GlobalMeanRisk > worstRisk {
			worstRisk = s.GlobalMeanRisk
		}
		if s.TotalThreats > worstThreats {
			worstThreats = s.TotalThreats
		}
		sumRisk += s.GlobalMeanRisk
		sumThreats += s.TotalThreats

		var reasons []string
		if s.GlobalMeanRisk > maxRisk {
			reasons = append(reasons, "risk_exceeded")
		}
		if float64(s.TotalThreats) > float64(maxThreats) {
			reasons = append(reasons, "threats_exceeded")
		}

		if len(reasons) == 0 {
			compliantCount++
		} else {
			sort.Strings(reasons)
			violations = append(violations, violation{
				Index:          i,
				GlobalMeanRisk: s.GlobalMeanRisk,
				TotalThreats:   s.TotalThreats,
				Reasons:        reasons,
			})
		}
	}

	n := float64(len(snaps))
	compPct := round4(float64(compliantCount) / n * 100)

	var status string
	if compPct == 100.0 {
		status = "full"
	} else if compPct == 0.0 {
		status = "none"
	} else {
		status = "partial"
	}

	if violations == nil {
		violations = []violation{}
	}

	type policyOut struct {
		MaxRisk    float64 `json:"max_risk"`
		MaxThreats int     `json:"max_threats"`
	}

	type summaryOut struct {
		WorstRisk    float64 `json:"worst_risk"`
		WorstThreats int     `json:"worst_threats"`
		MeanRisk     float64 `json:"mean_risk"`
		MeanThreats  float64 `json:"mean_threats"`
	}

	type output struct {
		TotalSnapshots       int         `json:"total_snapshots"`
		CompliantCount       int         `json:"compliant_count"`
		ViolationCount       int         `json:"violation_count"`
		CompliancePercentage float64     `json:"compliance_percentage"`
		Status               string      `json:"status"`
		Policy               policyOut   `json:"policy"`
		Violations           []violation `json:"violations"`
		Summary              summaryOut  `json:"summary"`
	}

	result := output{
		TotalSnapshots:       len(snaps),
		CompliantCount:       compliantCount,
		ViolationCount:       len(violations),
		CompliancePercentage: compPct,
		Status:               status,
		Policy: policyOut{
			MaxRisk:    maxRisk,
			MaxThreats: maxThreats,
		},
		Violations: violations,
		Summary: summaryOut{
			WorstRisk:    worstRisk,
			WorstThreats: worstThreats,
			MeanRisk:     round4(sumRisk / n),
			MeanThreats:  round4(float64(sumThreats) / n),
		},
	}

	b, _ := json.Marshal(result)
	fmt.Println(string(b))
}
GOEOF

# Register compliance subcommand
sed -i '/case "histogram"/a\	case "compliance": cmdCompliance()' main.go

go build -o secsentinel .
