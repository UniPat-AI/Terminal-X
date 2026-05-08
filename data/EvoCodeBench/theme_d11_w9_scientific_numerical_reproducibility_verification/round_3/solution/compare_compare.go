package compare

import (
	"fmt"
	"math"
	"strings"

	"numeriforge/storage"
)

// ComparisonMode determines how results are compared.
type ComparisonMode int

const (
	// ModeExact uses exact float equality (legacy).
	ModeExact ComparisonMode = iota
	// ModeTolerance uses configurable absolute and relative tolerance.
	ModeTolerance
)

// Tolerance defines comparison thresholds.
type Tolerance struct {
	Absolute float64
	Relative float64
}

// DefaultTolerance returns a reasonable default for scientific comparisons.
func DefaultTolerance() Tolerance {
	return Tolerance{
		Absolute: 1e-10,
		Relative: 1e-8,
	}
}

// ComparisonResult holds the outcome of comparing two experiment results.
type ComparisonResult struct {
	Match        bool
	TotalPairs   int
	MatchedPairs int
	Mismatches   []Mismatch
	Mode         ComparisonMode
	Tol          Tolerance
	Summary      string
}

// Mismatch records a single value pair that didn't match.
type Mismatch struct {
	Index   int
	Label   string
	ValueA  float64
	ValueB  float64
	AbsDiff float64
	RelDiff float64
}

// Compare compares two stored results.
func Compare(a, b *storage.StoredResult, mode ComparisonMode, tol Tolerance) *ComparisonResult {
	result := &ComparisonResult{
		Mode: mode,
		Tol:  tol,
	}

	if a.ExperimentName != b.ExperimentName {
		result.Match = false
		result.Summary = fmt.Sprintf("experiment name mismatch: %s vs %s", a.ExperimentName, b.ExperimentName)
		return result
	}

	if len(a.Values) != len(b.Values) {
		result.Match = false
		result.Summary = fmt.Sprintf("value count mismatch: %d vs %d", len(a.Values), len(b.Values))
		return result
	}

	minLen := len(a.Values)
	result.TotalPairs = minLen

	switch mode {
	case ModeExact:
		result.Match = true
		for i := 0; i < minLen; i++ {
			label := fmt.Sprintf("value[%d]", i)
			if i < len(a.Labels) {
				label = a.Labels[i]
			}
			if a.Values[i] != b.Values[i] {
				result.Match = false
				result.Mismatches = append(result.Mismatches, Mismatch{
					Index:   i,
					Label:   label,
					ValueA:  a.Values[i],
					ValueB:  b.Values[i],
					AbsDiff: math.Abs(a.Values[i] - b.Values[i]),
					RelDiff: relDiff(a.Values[i], b.Values[i]),
				})
			} else {
				result.MatchedPairs++
			}
		}

	case ModeTolerance:
		result.Match = true
		for i := 0; i < minLen; i++ {
			label := fmt.Sprintf("value[%d]", i)
			if i < len(a.Labels) {
				label = a.Labels[i]
			}
			va, vb := a.Values[i], b.Values[i]
			matched := false

			// NaN handling
			if math.IsNaN(va) && math.IsNaN(vb) {
				matched = true
			} else if math.IsNaN(va) || math.IsNaN(vb) {
				matched = false
			} else if math.IsInf(va, 0) || math.IsInf(vb, 0) {
				// Inf handling: must match sign
				matched = va == vb
			} else if math.Abs(va) < tol.Absolute && math.Abs(vb) < tol.Absolute {
				// Zero handling
				matched = true
			} else {
				// General case: match if either absolute or relative tolerance satisfied
				absDiff := math.Abs(va - vb)
				relativeDiff := relDiff(va, vb)
				matched = absDiff <= tol.Absolute || relativeDiff <= tol.Relative
			}

			if matched {
				result.MatchedPairs++
			} else {
				result.Match = false
				result.Mismatches = append(result.Mismatches, Mismatch{
					Index:   i,
					Label:   label,
					ValueA:  va,
					ValueB:  vb,
					AbsDiff: math.Abs(va - vb),
					RelDiff: relDiff(va, vb),
				})
			}
		}
	}

	if result.Summary == "" {
		if result.Match {
			result.Summary = fmt.Sprintf("all %d value pairs match", result.TotalPairs)
		} else {
			result.Summary = fmt.Sprintf("%d of %d value pairs mismatch", len(result.Mismatches), result.TotalPairs)
		}
	}

	return result
}

// FormatReport generates a human-readable comparison report.
func FormatReport(cr *ComparisonResult) string {
	var sb strings.Builder
	sb.WriteString("=== Comparison Report ===\n")
	sb.WriteString(fmt.Sprintf("Mode: %s\n", modeString(cr.Mode)))
	if cr.Mode == ModeTolerance {
		sb.WriteString(fmt.Sprintf("Tolerances: abs=%.2e, rel=%.2e\n", cr.Tol.Absolute, cr.Tol.Relative))
	}
	sb.WriteString(fmt.Sprintf("Match: %v\n", cr.Match))
	sb.WriteString(fmt.Sprintf("Total pairs: %d\n", cr.TotalPairs))
	sb.WriteString(fmt.Sprintf("Matched: %d\n", cr.MatchedPairs))
	sb.WriteString(fmt.Sprintf("Summary: %s\n", cr.Summary))

	if len(cr.Mismatches) > 0 {
		sb.WriteString("\nMismatches:\n")
		for _, m := range cr.Mismatches {
			sb.WriteString(fmt.Sprintf("  [%d] %s: %.15e vs %.15e (abs=%.6e, rel=%.6e)\n",
				m.Index, m.Label, m.ValueA, m.ValueB, m.AbsDiff, m.RelDiff))
		}
	}

	return sb.String()
}

func relDiff(a, b float64) float64 {
	denom := math.Max(math.Abs(a), math.Abs(b))
	if denom < 1e-300 {
		return 0
	}
	return math.Abs(a-b) / denom
}

func modeString(m ComparisonMode) string {
	switch m {
	case ModeExact:
		return "exact"
	case ModeTolerance:
		return "tolerance"
	default:
		return "unknown"
	}
}
