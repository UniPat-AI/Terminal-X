#!/usr/bin/env python3
"""Patch main.go for Round 4: shape mismatch check in compareTensorData + --histogram flag for compare-outputs."""


def main():
    with open('main.go', 'r') as f:
        code = f.read()

    # ===== 1. Add ShapeMismatch and DiffHistogram fields to TensorCompResult =====
    old_struct = (
        'type TensorCompResult struct {\n'
        '\tName          string  `json:"name"`\n'
        '\tMatch         bool    `json:"match"`\n'
        '\tMaxAbsDiff    float64 `json:"max_abs_diff"`\n'
        '\tMaxRelDiff    float64 `json:"max_rel_diff"`\n'
        '\tNumMismatches int     `json:"num_mismatches"`\n'
        '\tTotalElements int     `json:"total_elements"`\n'
        '}'
    )
    new_struct = (
        'type TensorCompResult struct {\n'
        '\tName          string         `json:"name"`\n'
        '\tMatch         bool           `json:"match"`\n'
        '\tShapeMismatch bool           `json:"shape_mismatch,omitempty"`\n'
        '\tMaxAbsDiff    float64        `json:"max_abs_diff"`\n'
        '\tMaxRelDiff    float64        `json:"max_rel_diff"`\n'
        '\tNumMismatches int            `json:"num_mismatches"`\n'
        '\tTotalElements int            `json:"total_elements"`\n'
        '\tDiffHistogram map[string]int `json:"diff_histogram,omitempty"`\n'
        '}'
    )
    if old_struct not in code:
        raise RuntimeError("Could not find TensorCompResult struct to patch")
    code = code.replace(old_struct, new_struct, 1)

    # ===== 2. Add HistogramEnabled field to CompareResult =====
    old_compare_result = (
        'type CompareResult struct {\n'
        '\tMatch         bool               `json:"match"`\n'
        '\tMode          string             `json:"mode"`\n'
        '\tAtol          float64            `json:"atol"`\n'
        '\tRtol          float64            `json:"rtol"`\n'
        '\tTensorResults []TensorCompResult `json:"tensor_results"`\n'
        '\tMissingIn1    []string           `json:"missing_in_file1"`\n'
        '\tMissingIn2    []string           `json:"missing_in_file2"`\n'
        '}'
    )
    new_compare_result = (
        'type CompareResult struct {\n'
        '\tMatch            bool               `json:"match"`\n'
        '\tMode             string             `json:"mode"`\n'
        '\tAtol             float64            `json:"atol"`\n'
        '\tRtol             float64            `json:"rtol"`\n'
        '\tHistogramEnabled bool               `json:"histogram_enabled,omitempty"`\n'
        '\tTensorResults    []TensorCompResult `json:"tensor_results"`\n'
        '\tMissingIn1       []string           `json:"missing_in_file1"`\n'
        '\tMissingIn2       []string           `json:"missing_in_file2"`\n'
        '}'
    )
    if old_compare_result not in code:
        raise RuntimeError("Could not find CompareResult struct to patch")
    code = code.replace(old_compare_result, new_compare_result, 1)

    # ===== 3. Replace compareTensorData function (add shape check + histogram) =====
    old_func = (
        'func compareTensorData(t1, t2 TensorInfo, atol, rtol float64, mode string) TensorCompResult {\n'
        '\ttotalElements := 1\n'
        '\tfor _, d := range t1.Shape {\n'
        '\t\ttotalElements *= d\n'
        '\t}\n'
        '\tnumMismatches := 0\n'
        '\tmaxAbsDiff := 0.0\n'
        '\tmaxRelDiff := 0.0\n'
        '\tfor i := 0; i < totalElements; i++ {\n'
        '\t\tv1 := readElement(t1.Data, t1.Dtype, i)\n'
        '\t\tv2 := readElement(t2.Data, t2.Dtype, i)\n'
        '\t\tabsDiff := math.Abs(v1 - v2)\n'
        '\t\tthreshold := atol + rtol*math.Abs(v2)\n'
        '\t\tif absDiff > threshold {\n'
        '\t\t\tnumMismatches++\n'
        '\t\t}\n'
        '\t\tif absDiff > maxAbsDiff {\n'
        '\t\t\tmaxAbsDiff = absDiff\n'
        '\t\t}\n'
        '\t\trelDiff := 0.0\n'
        '\t\tif math.Abs(v2) > 1e-30 {\n'
        '\t\t\trelDiff = absDiff / math.Abs(v2)\n'
        '\t\t}\n'
        '\t\tif relDiff > maxRelDiff {\n'
        '\t\t\tmaxRelDiff = relDiff\n'
        '\t\t}\n'
        '\t}\n'
        '\tmatch := false\n'
        '\tif mode == "strict" {\n'
        '\t\tmatch = numMismatches == 0\n'
        '\t} else {\n'
        '\t\toutlierRatio := float64(numMismatches) / float64(totalElements)\n'
        '\t\tmatch = outlierRatio <= 0.001\n'
        '\t}\n'
        '\treturn TensorCompResult{\n'
        '\t\tName:          t1.Name,\n'
        '\t\tMatch:         match,\n'
        '\t\tMaxAbsDiff:    maxAbsDiff,\n'
        '\t\tMaxRelDiff:    maxRelDiff,\n'
        '\t\tNumMismatches: numMismatches,\n'
        '\t\tTotalElements: totalElements,\n'
        '\t}\n'
        '}'
    )
    new_func = (
        'func compareTensorData(t1, t2 TensorInfo, atol, rtol float64, mode string, histogram bool) TensorCompResult {\n'
        '\tshapeMismatch := false\n'
        '\tif len(t1.Shape) != len(t2.Shape) {\n'
        '\t\tshapeMismatch = true\n'
        '\t} else {\n'
        '\t\tfor i := range t1.Shape {\n'
        '\t\t\tif t1.Shape[i] != t2.Shape[i] {\n'
        '\t\t\t\tshapeMismatch = true\n'
        '\t\t\t\tbreak\n'
        '\t\t\t}\n'
        '\t\t}\n'
        '\t}\n'
        '\tif shapeMismatch {\n'
        '\t\treturn TensorCompResult{\n'
        '\t\t\tName:          t1.Name,\n'
        '\t\t\tMatch:         false,\n'
        '\t\t\tShapeMismatch: true,\n'
        '\t\t}\n'
        '\t}\n'
        '\ttotalElements := 1\n'
        '\tfor _, d := range t1.Shape {\n'
        '\t\ttotalElements *= d\n'
        '\t}\n'
        '\tnumMismatches := 0\n'
        '\tmaxAbsDiff := 0.0\n'
        '\tmaxRelDiff := 0.0\n'
        '\tvar diffHist map[string]int\n'
        '\tif histogram {\n'
        '\t\tdiffHist = map[string]int{"exact": 0, "<1e-7": 0, "<1e-5": 0, "<1e-3": 0, "<1": 0, ">=1": 0}\n'
        '\t}\n'
        '\tfor i := 0; i < totalElements; i++ {\n'
        '\t\tv1 := readElement(t1.Data, t1.Dtype, i)\n'
        '\t\tv2 := readElement(t2.Data, t2.Dtype, i)\n'
        '\t\tabsDiff := math.Abs(v1 - v2)\n'
        '\t\tthreshold := atol + rtol*math.Abs(v2)\n'
        '\t\tif absDiff > threshold {\n'
        '\t\t\tnumMismatches++\n'
        '\t\t}\n'
        '\t\tif absDiff > maxAbsDiff {\n'
        '\t\t\tmaxAbsDiff = absDiff\n'
        '\t\t}\n'
        '\t\trelDiff := 0.0\n'
        '\t\tif math.Abs(v2) > 1e-30 {\n'
        '\t\t\trelDiff = absDiff / math.Abs(v2)\n'
        '\t\t}\n'
        '\t\tif relDiff > maxRelDiff {\n'
        '\t\t\tmaxRelDiff = relDiff\n'
        '\t\t}\n'
        '\t\tif histogram {\n'
        '\t\t\tif absDiff == 0 {\n'
        '\t\t\t\tdiffHist["exact"]++\n'
        '\t\t\t} else if absDiff < 1e-7 {\n'
        '\t\t\t\tdiffHist["<1e-7"]++\n'
        '\t\t\t} else if absDiff < 1e-5 {\n'
        '\t\t\t\tdiffHist["<1e-5"]++\n'
        '\t\t\t} else if absDiff < 1e-3 {\n'
        '\t\t\t\tdiffHist["<1e-3"]++\n'
        '\t\t\t} else if absDiff < 1 {\n'
        '\t\t\t\tdiffHist["<1"]++\n'
        '\t\t\t} else {\n'
        '\t\t\t\tdiffHist[">=1"]++\n'
        '\t\t\t}\n'
        '\t\t}\n'
        '\t}\n'
        '\tmatch := false\n'
        '\tif mode == "strict" {\n'
        '\t\tmatch = numMismatches == 0\n'
        '\t} else {\n'
        '\t\toutlierRatio := float64(numMismatches) / float64(totalElements)\n'
        '\t\tmatch = outlierRatio <= 0.001\n'
        '\t}\n'
        '\treturn TensorCompResult{\n'
        '\t\tName:          t1.Name,\n'
        '\t\tMatch:         match,\n'
        '\t\tMaxAbsDiff:    maxAbsDiff,\n'
        '\t\tMaxRelDiff:    maxRelDiff,\n'
        '\t\tNumMismatches: numMismatches,\n'
        '\t\tTotalElements: totalElements,\n'
        '\t\tDiffHistogram: diffHist,\n'
        '\t}\n'
        '}'
    )
    if old_func not in code:
        raise RuntimeError("Could not find compareTensorData function to patch")
    code = code.replace(old_func, new_func, 1)

    # ===== 4. Add --histogram flag parsing in compareOutputs =====
    old_flag_section = (
        '\tmode := "strict"\n'
        '\tfor i := 2; i < len(args); i++ {\n'
        '\t\tswitch args[i] {\n'
        '\t\tcase "--atol":\n'
        '\t\t\ti++\n'
        '\t\t\tif v, err := strconv.ParseFloat(args[i], 64); err == nil {\n'
        '\t\t\t\tatol = v\n'
        '\t\t\t}\n'
        '\t\tcase "--rtol":\n'
        '\t\t\ti++\n'
        '\t\t\tif v, err := strconv.ParseFloat(args[i], 64); err == nil {\n'
        '\t\t\t\trtol = v\n'
        '\t\t\t}\n'
        '\t\tcase "--mode":\n'
        '\t\t\ti++\n'
        '\t\t\tmode = args[i]\n'
        '\t\t}\n'
        '\t}'
    )
    new_flag_section = (
        '\tmode := "strict"\n'
        '\thistogram := false\n'
        '\tfor i := 2; i < len(args); i++ {\n'
        '\t\tswitch args[i] {\n'
        '\t\tcase "--atol":\n'
        '\t\t\ti++\n'
        '\t\t\tif v, err := strconv.ParseFloat(args[i], 64); err == nil {\n'
        '\t\t\t\tatol = v\n'
        '\t\t\t}\n'
        '\t\tcase "--rtol":\n'
        '\t\t\ti++\n'
        '\t\t\tif v, err := strconv.ParseFloat(args[i], 64); err == nil {\n'
        '\t\t\t\trtol = v\n'
        '\t\t\t}\n'
        '\t\tcase "--mode":\n'
        '\t\t\ti++\n'
        '\t\t\tmode = args[i]\n'
        '\t\tcase "--histogram":\n'
        '\t\t\thistogram = true\n'
        '\t\t}\n'
        '\t}'
    )
    if old_flag_section not in code:
        raise RuntimeError("Could not find compareOutputs flag parsing to patch")
    code = code.replace(old_flag_section, new_flag_section, 1)

    # ===== 5. Update compareTensorData call in compareOutputs =====
    old_call = '\t\tcomp := compareTensorData(t1, t2, atol, rtol, mode)\n'
    new_call = '\t\tcomp := compareTensorData(t1, t2, atol, rtol, mode, histogram)\n'
    if old_call not in code:
        raise RuntimeError("Could not find compareTensorData call in compareOutputs to patch")
    code = code.replace(old_call, new_call, 1)

    # ===== 6. Update CompareResult construction in compareOutputs =====
    old_result = (
        '\tcompResult := CompareResult{\n'
        '\t\tMatch:         allMatch,\n'
        '\t\tMode:          mode,\n'
        '\t\tAtol:          atol,\n'
        '\t\tRtol:          rtol,\n'
        '\t\tTensorResults: results,\n'
        '\t\tMissingIn1:    missingIn1,\n'
        '\t\tMissingIn2:    missingIn2,\n'
        '\t}'
    )
    new_result = (
        '\tcompResult := CompareResult{\n'
        '\t\tMatch:            allMatch,\n'
        '\t\tMode:             mode,\n'
        '\t\tAtol:             atol,\n'
        '\t\tRtol:             rtol,\n'
        '\t\tHistogramEnabled: histogram,\n'
        '\t\tTensorResults:    results,\n'
        '\t\tMissingIn1:       missingIn1,\n'
        '\t\tMissingIn2:       missingIn2,\n'
        '\t}'
    )
    if old_result not in code:
        raise RuntimeError("Could not find CompareResult construction to patch")
    code = code.replace(old_result, new_result, 1)

    # ===== 7. Update compareTensorData call in generate-report =====
    old_report_call = '\t\t\t\t\tcomp := compareTensorData(t1, t2, 1e-7, 1e-5, "strict")\n'
    new_report_call = '\t\t\t\t\tcomp := compareTensorData(t1, t2, 1e-7, 1e-5, "strict", false)\n'
    if old_report_call not in code:
        raise RuntimeError("Could not find compareTensorData call in generate-report to patch")
    code = code.replace(old_report_call, new_report_call, 1)

    with open('main.go', 'w') as f:
        f.write(code)

    print("Patched main.go successfully")


if __name__ == '__main__':
    main()
