#!/bin/bash
set -e

###############################################################################
# Round 4: Two changes
# 1. Conflict resolution: latest timestamp -> earliest timestamp
# 2. New diff command comparing two checkpoint files
###############################################################################

#######################################
# 1. Update docs/analysis_rules.md
#######################################
sed -i 's/keep the entry with the \*\*latest\*\* `ts` timestamp/keep the entry with the **earliest** `ts` timestamp/' /app/docs/analysis_rules.md
sed -i 's/Resolution: keep the entry with the \*\*latest\*\*/Resolution: keep the entry with the **earliest**/' /app/docs/analysis_rules.md

#######################################
# 2. Update docs/spec.md - add diff command
#######################################
cat >> /app/docs/spec.md << 'SPECEOF'

#### `diff`

```
mlforge diff <evidence-dir> <file1> <file2>
```

Compare two checkpoint files from the evidence directory tensor by tensor.

For each tensor present in both files with matching shapes, compute:
- Maximum absolute difference across all float32 elements
- Mean absolute difference across all float32 elements

For tensors with mismatched shapes, report the shape mismatch.
For tensors present in only one file, list them in `only_in_a` or `only_in_b`.

Output (JSON to stdout): see `/app/docs/output_schema.md` section "Diff Output".
SPECEOF

#######################################
# 3. Update docs/output_schema.md - add diff output
#######################################
cat >> /app/docs/output_schema.md << 'SCHEMAEOF'

---

## 8. Diff Output

```json
{
  "status": "ok",
  "file_a": "model_epoch1.mlck",
  "file_b": "model_epoch2.mlck",
  "tensor_diffs": [
    {
      "name": "layer1.weight",
      "shape_match": true,
      "shape_a": [4, 3],
      "shape_b": [4, 3],
      "max_abs_diff": 1.234,
      "mean_abs_diff": 0.567
    }
  ],
  "summary": {
    "total_tensors_a": 2,
    "total_tensors_b": 2,
    "common_tensors": 2,
    "shape_mismatches": 0,
    "only_in_a": [],
    "only_in_b": []
  }
}
```

**Field rules:**
- `file_a`, `file_b`: basenames of the two checkpoint files.
- `tensor_diffs`: one entry per tensor name found in either file. Sorted by `name` lexicographically.
- `shape_match`: `true` if both tensors have the same shape, `false` otherwise.
- `max_abs_diff`, `mean_abs_diff`: present only when `shape_match` is `true`. Computed over float32 element-wise differences.
- `shape_a`, `shape_b`: shapes from each file. If the tensor is absent from one file, the shape is `null`.
- `summary.only_in_a`, `summary.only_in_b`: tensor names present in only one file.
SCHEMAEOF

#######################################
# 4. Patch timeline conflict resolution
#######################################
# Change t.After(bestT) to t.Before(bestT) in timeline.go
sed -i 's/if t\.After(bestT)/if t.Before(bestT)/' /app/internal/timeline/timeline.go

#######################################
# 5. Create internal/diff/diff.go
#######################################
mkdir -p /app/internal/diff
cat > /app/internal/diff/diff.go << 'GOEOF'
package diff

import (
	"encoding/binary"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"sort"
)

type TensorData struct {
	Name  string
	Shape []uint32
	Data  []float32
}

type TensorDiff struct {
	Name       string    `json:"name"`
	ShapeMatch bool      `json:"shape_match"`
	ShapeA     []uint32  `json:"shape_a"`
	ShapeB     []uint32  `json:"shape_b"`
	MaxAbsDiff *float64  `json:"max_abs_diff,omitempty"`
	MeanAbsDiff *float64 `json:"mean_abs_diff,omitempty"`
}

type DiffSummary struct {
	TotalTensorsA  int      `json:"total_tensors_a"`
	TotalTensorsB  int      `json:"total_tensors_b"`
	CommonTensors  int      `json:"common_tensors"`
	ShapeMismatches int    `json:"shape_mismatches"`
	OnlyInA        []string `json:"only_in_a"`
	OnlyInB        []string `json:"only_in_b"`
}

type DiffResult struct {
	Status      string      `json:"status"`
	FileA       string      `json:"file_a"`
	FileB       string      `json:"file_b"`
	TensorDiffs []TensorDiff `json:"tensor_diffs"`
	Summary     DiffSummary  `json:"summary"`
}

func readTensors(path string) ([]TensorData, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("read file: %w", err)
	}
	if len(data) < 56 {
		return nil, fmt.Errorf("file too small")
	}
	magic := string(data[0:4])
	if magic != "MLCK" {
		return nil, fmt.Errorf("invalid magic: %q", magic)
	}
	numTensors := binary.LittleEndian.Uint32(data[8:12])

	off := 56
	var tensors []TensorData
	for i := 0; i < int(numTensors); i++ {
		if off+2 > len(data) {
			return nil, fmt.Errorf("truncated at tensor %d", i)
		}
		nameLen := int(binary.LittleEndian.Uint16(data[off : off+2]))
		off += 2
		if off+nameLen > len(data) {
			return nil, fmt.Errorf("truncated tensor name %d", i)
		}
		name := string(data[off : off+nameLen])
		off += nameLen
		if off+2 > len(data) {
			return nil, fmt.Errorf("truncated tensor header %d", i)
		}
		_ = data[off] // dtype
		off++
		numDims := int(data[off])
		off++
		if off+4*numDims > len(data) {
			return nil, fmt.Errorf("truncated tensor shape %d", i)
		}
		shape := make([]uint32, numDims)
		for d := 0; d < numDims; d++ {
			shape[d] = binary.LittleEndian.Uint32(data[off : off+4])
			off += 4
		}
		if off+8 > len(data) {
			return nil, fmt.Errorf("truncated tensor data size %d", i)
		}
		dataSize := binary.LittleEndian.Uint64(data[off : off+8])
		off += 8
		if off+int(dataSize)+32 > len(data) {
			return nil, fmt.Errorf("truncated tensor data %d", i)
		}
		tensorBytes := data[off : off+int(dataSize)]
		off += int(dataSize)
		off += 32 // skip stored hash

		numFloats := int(dataSize) / 4
		floats := make([]float32, numFloats)
		for fi := 0; fi < numFloats; fi++ {
			bits := binary.LittleEndian.Uint32(tensorBytes[fi*4 : fi*4+4])
			floats[fi] = math.Float32frombits(bits)
		}
		tensors = append(tensors, TensorData{Name: name, Shape: shape, Data: floats})
	}
	return tensors, nil
}

func Compare(dir, fileA, fileB string) (*DiffResult, error) {
	pathA := filepath.Join(dir, fileA)
	pathB := filepath.Join(dir, fileB)

	tensorsA, err := readTensors(pathA)
	if err != nil {
		return nil, fmt.Errorf("reading %s: %w", fileA, err)
	}
	tensorsB, err := readTensors(pathB)
	if err != nil {
		return nil, fmt.Errorf("reading %s: %w", fileB, err)
	}

	mapA := make(map[string]TensorData)
	for _, t := range tensorsA {
		mapA[t.Name] = t
	}
	mapB := make(map[string]TensorData)
	for _, t := range tensorsB {
		mapB[t.Name] = t
	}

	allNames := make(map[string]bool)
	for n := range mapA {
		allNames[n] = true
	}
	for n := range mapB {
		allNames[n] = true
	}
	sortedNames := make([]string, 0, len(allNames))
	for n := range allNames {
		sortedNames = append(sortedNames, n)
	}
	sort.Strings(sortedNames)

	var diffs []TensorDiff
	var onlyA, onlyB []string
	common := 0
	shapeMismatches := 0

	for _, name := range sortedNames {
		tA, inA := mapA[name]
		tB, inB := mapB[name]

		if inA && !inB {
			onlyA = append(onlyA, name)
			diffs = append(diffs, TensorDiff{
				Name: name, ShapeMatch: false,
				ShapeA: tA.Shape, ShapeB: nil,
			})
			continue
		}
		if !inA && inB {
			onlyB = append(onlyB, name)
			diffs = append(diffs, TensorDiff{
				Name: name, ShapeMatch: false,
				ShapeA: nil, ShapeB: tB.Shape,
			})
			continue
		}

		common++
		shapeMatch := len(tA.Shape) == len(tB.Shape)
		if shapeMatch {
			for d := 0; d < len(tA.Shape); d++ {
				if tA.Shape[d] != tB.Shape[d] {
					shapeMatch = false
					break
				}
			}
		}

		td := TensorDiff{
			Name: name, ShapeMatch: shapeMatch,
			ShapeA: tA.Shape, ShapeB: tB.Shape,
		}

		if shapeMatch && len(tA.Data) == len(tB.Data) {
			maxD := 0.0
			sumD := 0.0
			for i := 0; i < len(tA.Data); i++ {
				d := math.Abs(float64(tA.Data[i]) - float64(tB.Data[i]))
				if d > maxD {
					maxD = d
				}
				sumD += d
			}
			meanD := 0.0
			if len(tA.Data) > 0 {
				meanD = sumD / float64(len(tA.Data))
			}
			td.MaxAbsDiff = &maxD
			td.MeanAbsDiff = &meanD
		} else if !shapeMatch {
			shapeMismatches++
		}

		diffs = append(diffs, td)
	}

	if onlyA == nil {
		onlyA = []string{}
	}
	if onlyB == nil {
		onlyB = []string{}
	}

	return &DiffResult{
		Status: "ok",
		FileA:  fileA,
		FileB:  fileB,
		TensorDiffs: diffs,
		Summary: DiffSummary{
			TotalTensorsA:   len(tensorsA),
			TotalTensorsB:   len(tensorsB),
			CommonTensors:   common,
			ShapeMismatches: shapeMismatches,
			OnlyInA:         onlyA,
			OnlyInB:         onlyB,
		},
	}, nil
}
GOEOF

#######################################
# 6. Patch cmd/mlforge/main.go - add diff command
#######################################
python3 - << 'PYEOF'
with open('/app/cmd/mlforge/main.go', 'r') as f:
    content = f.read()

# Add diff import
old_import = '"mlforge/internal/query"'
new_import = '''"mlforge/internal/diff"
	"mlforge/internal/query"'''
content = content.replace(old_import, new_import)

# Add diff case to switch
old_case = '''	case "query":
		if len(args) < 3 {
			fmt.Fprintf(os.Stderr, "Usage: mlforge query <dir> \\"<expression>\\"\\n")
			os.Exit(1)
		}
		result, err = buildQuery(dir, args[2])'''

new_case = '''	case "diff":
		if len(args) < 4 {
			fmt.Fprintf(os.Stderr, "Usage: mlforge diff <dir> <file1> <file2>\\n")
			os.Exit(1)
		}
		result, err = buildDiff(dir, args[2], args[3])
	case "query":
		if len(args) < 3 {
			fmt.Fprintf(os.Stderr, "Usage: mlforge query <dir> \\"<expression>\\"\\n")
			os.Exit(1)
		}
		result, err = buildQuery(dir, args[2])'''

content = content.replace(old_case, new_case)

# Add buildDiff function before buildReport
old_report = 'func buildReport(dir string) (interface{}, error) {'
new_report = '''func buildDiff(dir, fileA, fileB string) (interface{}, error) {
	dr, err := diff.Compare(dir, fileA, fileB)
	if err != nil {
		return nil, err
	}
	diffs := make([]interface{}, 0)
	for _, td := range dr.TensorDiffs {
		m := map[string]interface{}{
			"name":        td.Name,
			"shape_match": td.ShapeMatch,
		}
		if td.ShapeA != nil {
			sa := make([]interface{}, len(td.ShapeA))
			for i, v := range td.ShapeA { sa[i] = v }
			m["shape_a"] = sa
		} else {
			m["shape_a"] = nil
		}
		if td.ShapeB != nil {
			sb := make([]interface{}, len(td.ShapeB))
			for i, v := range td.ShapeB { sb[i] = v }
			m["shape_b"] = sb
		} else {
			m["shape_b"] = nil
		}
		if td.MaxAbsDiff != nil {
			m["max_abs_diff"] = *td.MaxAbsDiff
			m["mean_abs_diff"] = *td.MeanAbsDiff
		}
		diffs = append(diffs, m)
	}
	onlyA := make([]interface{}, len(dr.Summary.OnlyInA))
	for i, v := range dr.Summary.OnlyInA { onlyA[i] = v }
	onlyB := make([]interface{}, len(dr.Summary.OnlyInB))
	for i, v := range dr.Summary.OnlyInB { onlyB[i] = v }
	return map[string]interface{}{
		"status":       "ok",
		"file_a":       dr.FileA,
		"file_b":       dr.FileB,
		"tensor_diffs": diffs,
		"summary": map[string]interface{}{
			"total_tensors_a":  dr.Summary.TotalTensorsA,
			"total_tensors_b":  dr.Summary.TotalTensorsB,
			"common_tensors":   dr.Summary.CommonTensors,
			"shape_mismatches": dr.Summary.ShapeMismatches,
			"only_in_a":        onlyA,
			"only_in_b":        onlyB,
		},
	}, nil
}

func buildReport(dir string) (interface{}, error) {'''

content = content.replace(old_report, new_report)

with open('/app/cmd/mlforge/main.go', 'w') as f:
    f.write(content)
PYEOF

#######################################
# 7. Rebuild
#######################################
cd /app && go build -o mlforge ./cmd/mlforge
echo "Round 4: conflict resolution changed and diff command added, rebuilt successfully"
