#!/bin/bash
set -e
cd /app

########################################
# matrix.go - Matrix expansion for targets
########################################
cat > matrix.go << 'GOEOF'
package main

import (
	"fmt"
	"sort"
	"strings"
)

// cartesianProduct generates all combinations of matrix values.
// Keys are sorted for deterministic ordering.
func cartesianProduct(matrix map[string][]string) []map[string]string {
	if len(matrix) == 0 {
		return nil
	}

	keys := make([]string, 0, len(matrix))
	for k := range matrix {
		keys = append(keys, k)
	}
	sort.Strings(keys)

	combos := []map[string]string{{}}
	for _, key := range keys {
		vals := matrix[key]
		var next []map[string]string
		for _, combo := range combos {
			for _, val := range vals {
				c := make(map[string]string)
				for k, v := range combo {
					c[k] = v
				}
				c[key] = val
				next = append(next, c)
			}
		}
		combos = next
	}

	return combos
}

// substituteMatrixVars replaces ${key} with value for matrix keys only.
func substituteMatrixVars(s string, vars map[string]string) string {
	for k, v := range vars {
		s = strings.ReplaceAll(s, "${"+k+"}", v)
	}
	return s
}

// comboEqual checks if two combination maps are identical.
func comboEqual(a, b map[string]string) bool {
	if len(a) != len(b) {
		return false
	}
	for k, v := range a {
		if b[k] != v {
			return false
		}
	}
	return true
}

// comboInSlice checks if a combo already exists in a slice.
func comboInSlice(combo map[string]string, slice []map[string]string) bool {
	for _, existing := range slice {
		if comboEqual(combo, existing) {
			return true
		}
	}
	return false
}

// isExcluded checks if a combination matches any exclude entry.
// An exclude entry is a partial match: all keys in the entry must match.
func isExcluded(combo map[string]string, excludes []map[string]string) bool {
	for _, exc := range excludes {
		matched := true
		for k, v := range exc {
			if combo[k] != v {
				matched = false
				break
			}
		}
		if matched {
			return true
		}
	}
	return false
}

// validateIncludeKeys checks that every include entry has exactly
// the same keys as the matrix definition.
func validateIncludeKeys(matrix map[string][]string, includes []map[string]string) error {
	matrixKeys := make(map[string]bool)
	for k := range matrix {
		matrixKeys[k] = true
	}

	for i, inc := range includes {
		if len(inc) != len(matrixKeys) {
			var expected []string
			for k := range matrixKeys {
				expected = append(expected, k)
			}
			sort.Strings(expected)
			return fmt.Errorf("matrix_include[%d] has %d keys, expected %d (%s)",
				i, len(inc), len(matrixKeys), strings.Join(expected, ", "))
		}
		for k := range inc {
			if !matrixKeys[k] {
				return fmt.Errorf("matrix_include[%d] has unexpected key %q", i, k)
			}
		}
	}
	return nil
}

// expandMatrixTargets expands targets with matrix definitions into
// concrete targets. Order: cartesian product, merge includes (dedup),
// apply excludes.
func expandMatrixTargets(targets []Target) ([]Target, error) {
	var result []Target
	seen := make(map[string]bool)

	for _, t := range targets {
		if len(t.Matrix) == 0 {
			if seen[t.Name] {
				return nil, fmt.Errorf("duplicate target name after matrix expansion: %s", t.Name)
			}
			seen[t.Name] = true
			result = append(result, t)
			continue
		}

		// Validate include keys
		if err := validateIncludeKeys(t.Matrix, t.MatrixInclude); err != nil {
			return nil, err
		}

		// Phase 1: Cartesian product
		combos := cartesianProduct(t.Matrix)

		// Phase 2: Merge includes (skip duplicates already in product)
		for _, inc := range t.MatrixInclude {
			if !comboInSlice(inc, combos) {
				combos = append(combos, inc)
			}
		}

		// Phase 3: Apply excludes
		var filtered []map[string]string
		for _, combo := range combos {
			if !isExcluded(combo, t.MatrixExclude) {
				filtered = append(filtered, combo)
			}
		}

		for _, combo := range filtered {
			expanded := Target{
				Name:         substituteMatrixVars(t.Name, combo),
				Command:      substituteMatrixVars(t.Command, combo),
				Dependencies: make([]string, len(t.Dependencies)),
				Inputs:       make([]string, len(t.Inputs)),
				Outputs:      make([]string, len(t.Outputs)),
				Env:          make(map[string]string),
				Timeout:      t.Timeout,
				PreBuild:     make([]string, len(t.PreBuild)),
				PostBuild:    make([]string, len(t.PostBuild)),
			}

			for i, dep := range t.Dependencies {
				expanded.Dependencies[i] = substituteMatrixVars(dep, combo)
			}
			for i, inp := range t.Inputs {
				expanded.Inputs[i] = substituteMatrixVars(inp, combo)
			}
			for i, out := range t.Outputs {
				expanded.Outputs[i] = substituteMatrixVars(out, combo)
			}
			for k, v := range t.Env {
				expanded.Env[k] = substituteMatrixVars(v, combo)
			}
			copy(expanded.PreBuild, t.PreBuild)
			copy(expanded.PostBuild, t.PostBuild)

			if seen[expanded.Name] {
				return nil, fmt.Errorf("duplicate target name after matrix expansion: %s", expanded.Name)
			}
			seen[expanded.Name] = true
			result = append(result, expanded)
		}
	}

	return result, nil
}
GOEOF

########################################
# config.go - Add Matrix/MatrixInclude/MatrixExclude fields and expansion call
########################################
python3 << 'PYEOF'
with open('config.go', 'r') as f:
    content = f.read()

if 'Matrix' not in content:
    # Add Matrix, MatrixInclude, MatrixExclude fields to Target struct after Env field
    content = content.replace(
        'Env          map[string]string `toml:"env"`',
        'Env           map[string]string   `toml:"env"`\n\tMatrix        map[string][]string `toml:"matrix"`\n\tMatrixInclude []map[string]string  `toml:"matrix_include"`\n\tMatrixExclude []map[string]string  `toml:"matrix_exclude"`'
    )

    # Add matrix expansion between loadRecursive and variable expansion
    content = content.replace(
        '\tfinalVars := mergeVarMaps(cliVars, allVars)',
        '\tallTargets, err = expandMatrixTargets(allTargets)\n\tif err != nil {\n\t\treturn nil, err\n\t}\n\n\tfinalVars := mergeVarMaps(cliVars, allVars)'
    )

    with open('config.go', 'w') as f:
        f.write(content)
PYEOF

########################################
# Build
########################################
go build -o buildctl .
