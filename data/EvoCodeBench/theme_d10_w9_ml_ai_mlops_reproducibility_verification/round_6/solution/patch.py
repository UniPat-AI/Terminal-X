#!/usr/bin/env python3
"""Patch main.go for Round 6: add --threshold flag to drift-analysis."""


def main():
    with open('main.go', 'r') as f:
        code = f.read()

    # ===== 1. Add Drifting field to DriftTensorResult struct =====
    old_struct = (
        'type DriftTensorResult struct {\n'
        '\tName           string    `json:"name"`\n'
        '\tStepChanges    []float64 `json:"step_changes"`\n'
        '\tMeanChange     float64   `json:"mean_change"`\n'
        '\tMaxChange      float64   `json:"max_change"`\n'
        '\tConvergence    string    `json:"convergence"`\n'
        '\tStabilityScore float64   `json:"stability_score"`\n'
        '}'
    )
    new_struct = (
        'type DriftTensorResult struct {\n'
        '\tName           string    `json:"name"`\n'
        '\tStepChanges    []float64 `json:"step_changes"`\n'
        '\tMeanChange     float64   `json:"mean_change"`\n'
        '\tMaxChange      float64   `json:"max_change"`\n'
        '\tConvergence    string    `json:"convergence"`\n'
        '\tStabilityScore float64   `json:"stability_score"`\n'
        '\tDrifting       *bool     `json:"drifting,omitempty"`\n'
        '}'
    )
    if old_struct not in code:
        raise RuntimeError("Could not find DriftTensorResult struct to patch")
    code = code.replace(old_struct, new_struct, 1)

    # ===== 2. Add DriftThreshold and NumDriftingTensors to DriftResult struct =====
    old_result_struct = (
        '\tTopK               int                 `json:"top_k,omitempty"`\n'
        '\tSkippedTensors     []string            `json:"skipped_tensors"`'
    )
    new_result_struct = (
        '\tTopK               int                 `json:"top_k,omitempty"`\n'
        '\tDriftThreshold     *float64            `json:"drift_threshold,omitempty"`\n'
        '\tNumDriftingTensors *int                `json:"num_drifting_tensors,omitempty"`\n'
        '\tSkippedTensors     []string            `json:"skipped_tensors"`'
    )
    if old_result_struct not in code:
        raise RuntimeError("Could not find DriftResult struct fields to patch")
    code = code.replace(old_result_struct, new_result_struct, 1)

    # ===== 3. Add threshold variable alongside topK =====
    old_topk = '\ttopK := 0\n\tfor i := 0; i < len(args); i++ {'
    new_topk = '\ttopK := 0\n\tthreshold := -1.0\n\tfor i := 0; i < len(args); i++ {'
    if old_topk not in code:
        raise RuntimeError("Could not find topK init to patch")
    code = code.replace(old_topk, new_topk, 1)

    # ===== 4. Add --threshold flag parsing in args loop =====
    old_hasprefix = '\t\tif strings.HasPrefix(args[i], "--") { continue }'
    new_hasprefix = (
        '\t\tif args[i] == "--threshold" {\n'
        '\t\t\ti++\n'
        '\t\t\tif i < len(args) {\n'
        '\t\t\t\tif v, err := strconv.ParseFloat(args[i], 64); err == nil {\n'
        '\t\t\t\t\tthreshold = v\n'
        '\t\t\t\t}\n'
        '\t\t\t}\n'
        '\t\t\tcontinue\n'
        '\t\t}\n'
        '\t\tif strings.HasPrefix(args[i], "--") { continue }'
    )
    if old_hasprefix not in code:
        raise RuntimeError("Could not find HasPrefix line to patch")
    code = code.replace(old_hasprefix, new_hasprefix, 1)

    # ===== 5. Add drifting computation before top-k block =====
    old_topk_block = (
        '\tif topK > 0 {\n'
        '\t\tsort.Slice(tensorResults, func(i, j int) bool {\n'
        '\t\t\treturn tensorResults[i].StabilityScore < tensorResults[j].StabilityScore\n'
        '\t\t})\n'
        '\t\tif topK < len(tensorResults) {\n'
        '\t\t\ttensorResults = tensorResults[:topK]\n'
        '\t\t}\n'
        '\t}'
    )
    new_topk_block = (
        '\tdriftingCount := 0\n'
        '\tif threshold >= 0 {\n'
        '\t\tfor idx := range tensorResults {\n'
        '\t\t\td := tensorResults[idx].MaxChange > threshold\n'
        '\t\t\ttensorResults[idx].Drifting = &d\n'
        '\t\t\tif d {\n'
        '\t\t\t\tdriftingCount++\n'
        '\t\t\t}\n'
        '\t\t}\n'
        '\t}\n'
        '\tif topK > 0 {\n'
        '\t\tsort.Slice(tensorResults, func(i, j int) bool {\n'
        '\t\t\treturn tensorResults[i].StabilityScore < tensorResults[j].StabilityScore\n'
        '\t\t})\n'
        '\t\tif topK < len(tensorResults) {\n'
        '\t\t\ttensorResults = tensorResults[:topK]\n'
        '\t\t}\n'
        '\t}'
    )
    if old_topk_block not in code:
        raise RuntimeError("Could not find top-k block to patch")
    code = code.replace(old_topk_block, new_topk_block, 1)

    # ===== 6. Update DriftResult construction with threshold fields =====
    old_result = (
        '\tresult := DriftResult{\n'
        '\t\tNumSnapshots:       len(files),\n'
        '\t\tNumAnalyzedTensors: len(analyzedNames),\n'
        '\t\tTopK:               topK,'
    )
    new_result = (
        '\tvar threshPtr *float64\n'
        '\tvar driftCountPtr *int\n'
        '\tif threshold >= 0 {\n'
        '\t\tthreshPtr = &threshold\n'
        '\t\tdriftCountPtr = &driftingCount\n'
        '\t}\n'
        '\tresult := DriftResult{\n'
        '\t\tNumSnapshots:       len(files),\n'
        '\t\tNumAnalyzedTensors: len(analyzedNames),\n'
        '\t\tTopK:               topK,\n'
        '\t\tDriftThreshold:     threshPtr,\n'
        '\t\tNumDriftingTensors: driftCountPtr,'
    )
    if old_result not in code:
        raise RuntimeError("Could not find DriftResult construction to patch")
    code = code.replace(old_result, new_result, 1)

    with open('main.go', 'w') as f:
        f.write(code)

    print("Patched main.go successfully")


if __name__ == '__main__':
    main()
