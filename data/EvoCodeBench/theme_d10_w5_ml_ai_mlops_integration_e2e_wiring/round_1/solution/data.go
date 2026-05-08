package main

import (
	"encoding/csv"
	"fmt"
	"math"
	"math/rand"
	"os"
	"sort"
	"strconv"
	"strings"
)

func (d *Dataset) Copy() *Dataset {
	nd := &Dataset{
		Columns: make([]string, len(d.Columns)),
		Types:   make(map[string]string),
		Rows:    make([][]string, len(d.Rows)),
	}
	copy(nd.Columns, d.Columns)
	for k, v := range d.Types {
		nd.Types[k] = v
	}
	for i, row := range d.Rows {
		nr := make([]string, len(row))
		copy(nr, row)
		nd.Rows[i] = nr
	}
	return nd
}

func colIndex(ds *Dataset, name string) int {
	for i, c := range ds.Columns {
		if c == name {
			return i
		}
	}
	return -1
}

func getColumnFloat(ds *Dataset, col string) []float64 {
	idx := colIndex(ds, col)
	if idx < 0 {
		return nil
	}
	vals := make([]float64, len(ds.Rows))
	for i, row := range ds.Rows {
		if idx < len(row) {
			vals[i], _ = strconv.ParseFloat(strings.TrimSpace(row[idx]), 64)
		}
	}
	return vals
}

func getColumnStrings(ds *Dataset, col string) []string {
	idx := colIndex(ds, col)
	if idx < 0 {
		return nil
	}
	vals := make([]string, len(ds.Rows))
	for i, row := range ds.Rows {
		if idx < len(row) {
			vals[i] = strings.TrimSpace(row[idx])
		}
	}
	return vals
}

func LoadCSV(path string, schema map[string]string) (*Dataset, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, fmt.Errorf("file not found: %s", path)
	}
	defer f.Close()

	reader := csv.NewReader(f)
	reader.LazyQuotes = true
	reader.TrimLeadingSpace = true
	records, err := reader.ReadAll()
	if err != nil {
		return nil, fmt.Errorf("csv parse error: %s", err.Error())
	}
	if len(records) < 1 {
		return nil, fmt.Errorf("csv file is empty")
	}

	columns := make([]string, len(records[0]))
	for i, c := range records[0] {
		columns[i] = strings.TrimSpace(c)
	}

	rows := make([][]string, 0, len(records)-1)
	for _, rec := range records[1:] {
		row := make([]string, len(rec))
		for j, v := range rec {
			row[j] = strings.TrimSpace(v)
		}
		rows = append(rows, row)
	}

	types := make(map[string]string)
	if schema != nil {
		for k, v := range schema {
			types[k] = v
		}
	}
	for i, col := range columns {
		if _, ok := types[col]; ok {
			continue
		}
		allNumeric := true
		for _, row := range rows {
			if i < len(row) && row[i] != "" {
				if _, err := strconv.ParseFloat(row[i], 64); err != nil {
					allNumeric = false
					break
				}
			}
		}
		if allNumeric {
			types[col] = "numeric"
		} else {
			types[col] = "categorical"
		}
	}

	return &Dataset{Columns: columns, Types: types, Rows: rows}, nil
}

func ApplyTransform(ds *Dataset, op string, params map[string]interface{}) (*Dataset, error) {
	switch op {
	case "zscore":
		return applyZScore(ds, params)
	case "minmax":
		return applyMinMax(ds, params)
	case "onehot":
		return applyOneHot(ds, params)
	case "label_encode":
		return applyLabelEncode(ds, params)
	case "log":
		return applyLog(ds, params)
	case "polynomial":
		return applyPolynomial(ds, params)
	case "window_agg":
		return applyWindowAgg(ds, params)
	default:
		return nil, fmt.Errorf("unknown transform op: %s", op)
	}
}

func getColumns(params map[string]interface{}) []string {
	var cols []string
	if c, ok := params["columns"]; ok {
		if cs, ok := c.([]interface{}); ok {
			for _, ci := range cs {
				if s, ok := ci.(string); ok {
					cols = append(cols, s)
				}
			}
		}
	}
	return cols
}

func applyZScore(ds *Dataset, params map[string]interface{}) (*Dataset, error) {
	cols := getColumns(params)
	result := ds.Copy()
	for _, col := range cols {
		idx := colIndex(result, col)
		if idx < 0 {
			return nil, fmt.Errorf("column '%s' not found", col)
		}
		vals := getColumnFloat(result, col)
		mean := mean(vals)
		std := stddev(vals, mean)
		for i := range result.Rows {
			if std == 0 {
				result.Rows[i][idx] = "0"
			} else {
				v := (vals[i] - mean) / std
				result.Rows[i][idx] = formatFloat(v)
			}
		}
		result.Types[col] = "numeric"
	}
	return result, nil
}

func applyMinMax(ds *Dataset, params map[string]interface{}) (*Dataset, error) {
	cols := getColumns(params)
	minVal := 0.0
	maxVal := 1.0
	if v, ok := params["min"]; ok {
		switch vt := v.(type) {
		case float64:
			minVal = vt
		case int:
			minVal = float64(vt)
		}
	}
	if v, ok := params["max"]; ok {
		switch vt := v.(type) {
		case float64:
			maxVal = vt
		case int:
			maxVal = float64(vt)
		}
	}

	result := ds.Copy()
	for _, col := range cols {
		idx := colIndex(result, col)
		if idx < 0 {
			return nil, fmt.Errorf("column '%s' not found", col)
		}
		vals := getColumnFloat(result, col)
		dataMin, dataMax := vals[0], vals[0]
		for _, v := range vals {
			if v < dataMin {
				dataMin = v
			}
			if v > dataMax {
				dataMax = v
			}
		}
		for i := range result.Rows {
			if dataMax == dataMin {
				result.Rows[i][idx] = formatFloat(minVal)
			} else {
				scaled := minVal + (vals[i]-dataMin)/(dataMax-dataMin)*(maxVal-minVal)
				result.Rows[i][idx] = formatFloat(scaled)
			}
		}
		result.Types[col] = "numeric"
	}
	return result, nil
}

func applyOneHot(ds *Dataset, params map[string]interface{}) (*Dataset, error) {
	cols := getColumns(params)
	result := ds.Copy()
	for _, col := range cols {
		idx := colIndex(result, col)
		if idx < 0 {
			return nil, fmt.Errorf("column '%s' not found", col)
		}
		uniqueVals := make(map[string]bool)
		for _, row := range result.Rows {
			if idx < len(row) {
				uniqueVals[row[idx]] = true
			}
		}
		sorted := make([]string, 0, len(uniqueVals))
		for v := range uniqueVals {
			sorted = append(sorted, v)
		}
		sort.Strings(sorted)

		newCols := make([]string, 0, len(result.Columns)+len(sorted)-1)
		newTypes := make(map[string]string)
		for i, c := range result.Columns {
			if i == idx {
				for _, v := range sorted {
					nc := col + "_" + v
					newCols = append(newCols, nc)
					newTypes[nc] = "numeric"
				}
			} else {
				newCols = append(newCols, c)
				newTypes[c] = result.Types[c]
			}
		}

		newRows := make([][]string, len(result.Rows))
		for i, row := range result.Rows {
			newRow := make([]string, 0, len(newCols))
			for j, c := range result.Columns {
				if j == idx {
					val := ""
					if j < len(row) {
						val = row[j]
					}
					for _, sv := range sorted {
						if val == sv {
							newRow = append(newRow, "1")
						} else {
							newRow = append(newRow, "0")
						}
					}
				} else {
					if j < len(row) {
						newRow = append(newRow, row[j])
					} else {
						newRow = append(newRow, "")
					}
					_ = c
				}
			}
			newRows[i] = newRow
		}

		result.Columns = newCols
		result.Types = newTypes
		result.Rows = newRows
	}
	return result, nil
}

func applyLabelEncode(ds *Dataset, params map[string]interface{}) (*Dataset, error) {
	cols := getColumns(params)
	result := ds.Copy()
	for _, col := range cols {
		idx := colIndex(result, col)
		if idx < 0 {
			return nil, fmt.Errorf("column '%s' not found", col)
		}
		uniqueVals := make(map[string]bool)
		for _, row := range result.Rows {
			if idx < len(row) {
				uniqueVals[row[idx]] = true
			}
		}
		sorted := make([]string, 0, len(uniqueVals))
		for v := range uniqueVals {
			sorted = append(sorted, v)
		}
		sort.Strings(sorted)
		mapping := make(map[string]int)
		for i, v := range sorted {
			mapping[v] = i
		}
		for i, row := range result.Rows {
			if idx < len(row) {
				result.Rows[i][idx] = strconv.Itoa(mapping[row[idx]])
			}
		}
		result.Types[col] = "numeric"
	}
	return result, nil
}

func applyLog(ds *Dataset, params map[string]interface{}) (*Dataset, error) {
	cols := getColumns(params)
	result := ds.Copy()
	for _, col := range cols {
		idx := colIndex(result, col)
		if idx < 0 {
			return nil, fmt.Errorf("column '%s' not found", col)
		}
		vals := getColumnFloat(result, col)
		for i, v := range vals {
			if v <= 0 {
				return nil, fmt.Errorf("log transform: value %.6f in column '%s' is <= 0", v, col)
			}
			result.Rows[i][idx] = formatFloat(math.Log(v))
		}
		result.Types[col] = "numeric"
	}
	return result, nil
}

func applyPolynomial(ds *Dataset, params map[string]interface{}) (*Dataset, error) {
	cols := getColumns(params)
	degree := getIntParam(params, "degree", 2)
	if degree < 1 {
		return nil, fmt.Errorf("polynomial: degree must be >= 1")
	}

	combos := generateCombinations(cols, degree)

	result := ds.Copy()
	for _, combo := range combos {
		colName := polyColName(combo)
		result.Columns = append(result.Columns, colName)
		result.Types[colName] = "numeric"

		for i, row := range result.Rows {
			val := 1.0
			for _, c := range combo {
				idx := colIndex(ds, c)
				if idx >= 0 && idx < len(row) {
					v, _ := strconv.ParseFloat(row[idx], 64)
					val *= v
				}
			}
			result.Rows[i] = append(result.Rows[i], formatFloat(val))
		}
	}

	return result, nil
}

func generateCombinations(cols []string, degree int) [][]string {
	sort.Strings(cols)
	var result [][]string
	var gen func(start int, current []string, remaining int)
	gen = func(start int, current []string, remaining int) {
		if remaining == 0 {
			if len(current) >= 2 || (len(current) == 1 && countOccurrences(current, current[0]) >= 2) {
				combo := make([]string, len(current))
				copy(combo, current)
				result = append(result, combo)
			}
			return
		}
		for i := start; i < len(cols); i++ {
			gen(i, append(current, cols[i]), remaining-1)
		}
	}

	for d := 2; d <= degree; d++ {
		gen(0, nil, d)
	}
	sort.Slice(result, func(i, j int) bool {
		si := strings.Join(result[i], ",")
		sj := strings.Join(result[j], ",")
		return si < sj
	})
	return result
}

func countOccurrences(slice []string, val string) int {
	count := 0
	for _, s := range slice {
		if s == val {
			count++
		}
	}
	return count
}

func polyColName(combo []string) string {
	counts := make(map[string]int)
	for _, c := range combo {
		counts[c]++
	}
	var parts []string
	seen := make(map[string]bool)
	for _, c := range combo {
		if seen[c] {
			continue
		}
		seen[c] = true
		if counts[c] > 1 {
			parts = append(parts, fmt.Sprintf("%s^%d", c, counts[c]))
		} else {
			parts = append(parts, c)
		}
	}
	return strings.Join(parts, "*")
}

func applyWindowAgg(ds *Dataset, params map[string]interface{}) (*Dataset, error) {
	col := getStringParam(params, "column", "")
	window := getIntParam(params, "window", 3)
	agg := getStringParam(params, "agg", "mean")

	if col == "" {
		return nil, fmt.Errorf("window_agg: 'column' is required")
	}

	result := ds.Copy()
	vals := getColumnFloat(result, col)
	if vals == nil {
		return nil, fmt.Errorf("window_agg: column '%s' not found", col)
	}

	newCol := fmt.Sprintf("%s_%s_w%d", col, agg, window)
	result.Columns = append(result.Columns, newCol)
	result.Types[newCol] = "numeric"

	for i := range result.Rows {
		start := i - window + 1
		if start < 0 {
			start = 0
		}
		windowVals := vals[start : i+1]
		var aggVal float64
		switch agg {
		case "mean":
			aggVal = mean(windowVals)
		case "sum":
			for _, v := range windowVals {
				aggVal += v
			}
		case "max":
			aggVal = windowVals[0]
			for _, v := range windowVals[1:] {
				if v > aggVal {
					aggVal = v
				}
			}
		case "min":
			aggVal = windowVals[0]
			for _, v := range windowVals[1:] {
				if v < aggVal {
					aggVal = v
				}
			}
		}
		result.Rows[i] = append(result.Rows[i], formatFloat(aggVal))
	}

	return result, nil
}

func SplitDataset(ds *Dataset, ratio float64, seed int, stratifyCol string) (*Dataset, *Dataset) {
	n := len(ds.Rows)
	if n == 0 {
		return ds.Copy(), ds.Copy()
	}

	if stratifyCol != "" {
		return stratifiedSplit(ds, ratio, seed, stratifyCol)
	}

	indices := make([]int, n)
	for i := range indices {
		indices[i] = i
	}
	rng := rand.New(rand.NewSource(int64(seed)))
	for i := n - 1; i > 0; i-- {
		j := rng.Intn(i + 1)
		indices[i], indices[j] = indices[j], indices[i]
	}

	splitIdx := int(math.Floor(float64(n) * ratio))
	trainRows := make([][]string, splitIdx)
	testRows := make([][]string, n-splitIdx)
	for i := 0; i < splitIdx; i++ {
		trainRows[i] = make([]string, len(ds.Rows[indices[i]]))
		copy(trainRows[i], ds.Rows[indices[i]])
	}
	for i := splitIdx; i < n; i++ {
		testRows[i-splitIdx] = make([]string, len(ds.Rows[indices[i]]))
		copy(testRows[i-splitIdx], ds.Rows[indices[i]])
	}

	train := &Dataset{Columns: append([]string{}, ds.Columns...), Types: copyTypes(ds.Types), Rows: trainRows}
	test := &Dataset{Columns: append([]string{}, ds.Columns...), Types: copyTypes(ds.Types), Rows: testRows}
	return train, test
}

func stratifiedSplit(ds *Dataset, ratio float64, seed int, stratifyCol string) (*Dataset, *Dataset) {
	idx := colIndex(ds, stratifyCol)
	if idx < 0 {
		return SplitDataset(ds, ratio, seed, "")
	}

	classes := make(map[string][]int)
	for i, row := range ds.Rows {
		val := ""
		if idx < len(row) {
			val = row[idx]
		}
		classes[val] = append(classes[val], i)
	}

	rng := rand.New(rand.NewSource(int64(seed)))
	var trainIndices, testIndices []int

	sortedClasses := make([]string, 0, len(classes))
	for k := range classes {
		sortedClasses = append(sortedClasses, k)
	}
	sort.Strings(sortedClasses)

	for _, cls := range sortedClasses {
		indices := classes[cls]
		for i := len(indices) - 1; i > 0; i-- {
			j := rng.Intn(i + 1)
			indices[i], indices[j] = indices[j], indices[i]
		}
		splitIdx := int(math.Floor(float64(len(indices)) * ratio))
		trainIndices = append(trainIndices, indices[:splitIdx]...)
		testIndices = append(testIndices, indices[splitIdx:]...)
	}

	trainRows := make([][]string, len(trainIndices))
	for i, idx := range trainIndices {
		trainRows[i] = make([]string, len(ds.Rows[idx]))
		copy(trainRows[i], ds.Rows[idx])
	}
	testRows := make([][]string, len(testIndices))
	for i, idx := range testIndices {
		testRows[i] = make([]string, len(ds.Rows[idx]))
		copy(testRows[i], ds.Rows[idx])
	}

	train := &Dataset{Columns: append([]string{}, ds.Columns...), Types: copyTypes(ds.Types), Rows: trainRows}
	test := &Dataset{Columns: append([]string{}, ds.Columns...), Types: copyTypes(ds.Types), Rows: testRows}
	return train, test
}

func copyTypes(t map[string]string) map[string]string {
	nt := make(map[string]string)
	for k, v := range t {
		nt[k] = v
	}
	return nt
}

func mean(vals []float64) float64 {
	if len(vals) == 0 {
		return 0
	}
	sum := 0.0
	for _, v := range vals {
		sum += v
	}
	return sum / float64(len(vals))
}

func stddev(vals []float64, m float64) float64 {
	if len(vals) == 0 {
		return 0
	}
	sum := 0.0
	for _, v := range vals {
		d := v - m
		sum += d * d
	}
	return math.Sqrt(sum / float64(len(vals)))
}

func formatFloat(v float64) string {
	s := strconv.FormatFloat(v, 'f', -1, 64)
	return s
}
