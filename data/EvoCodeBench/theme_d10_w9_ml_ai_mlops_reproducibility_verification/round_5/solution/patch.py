#!/usr/bin/env python3
"""Patch main.go for Round 5: fix drift-analysis convergence + stability score + add --top-k flag."""


def main():
    with open('main.go', 'r') as f:
        code = f.read()

    # ===== 1. Add TopK field to DriftResult struct =====
    old_struct = (
        'type DriftResult struct {\n'
        '\tNumSnapshots       int                 `json:"num_snapshots"`\n'
        '\tNumAnalyzedTensors int                 `json:"num_analyzed_tensors"`\n'
        '\tSkippedTensors     []string            `json:"skipped_tensors"`\n'
        '\tTensors            []DriftTensorResult `json:"tensors"`\n'
        '\tOverallConvergence string              `json:"overall_convergence"`\n'
        '}'
    )
    new_struct = (
        'type DriftResult struct {\n'
        '\tNumSnapshots       int                 `json:"num_snapshots"`\n'
        '\tNumAnalyzedTensors int                 `json:"num_analyzed_tensors"`\n'
        '\tTopK               int                 `json:"top_k,omitempty"`\n'
        '\tSkippedTensors     []string            `json:"skipped_tensors"`\n'
        '\tTensors            []DriftTensorResult `json:"tensors"`\n'
        '\tOverallConvergence string              `json:"overall_convergence"`\n'
        '}'
    )
    if old_struct not in code:
        raise RuntimeError("Could not find DriftResult struct to patch")
    code = code.replace(old_struct, new_struct, 1)

    # ===== 2. Replace args parsing in driftAnalysis to handle --top-k =====
    old_args = (
        '\tfor _, f := range args {\n'
        '\t\tif strings.HasPrefix(f, "--") { continue }\n'
        '\t\tres, tensors := parseCheckpoint(f)\n'
        '\t\tif !res.Valid {\n'
        '\t\t\toutputError(fmt.Sprintf("invalid file %s: %s", f, res.Error))\n'
        '\t\t}\n'
        '\t\ttmap := make(map[string]TensorInfo)\n'
        '\t\tfor _, t := range tensors {\n'
        '\t\t\ttmap[t.Name] = t\n'
        '\t\t\tallTensorNames[t.Name] = true\n'
        '\t\t}\n'
        '\t\tfiles = append(files, fileData{tensors: tmap})\n'
        '\t}'
    )
    new_args = (
        '\ttopK := 0\n'
        '\tfor i := 0; i < len(args); i++ {\n'
        '\t\tif args[i] == "--top-k" {\n'
        '\t\t\ti++\n'
        '\t\t\tif i < len(args) {\n'
        '\t\t\t\tif v, err := strconv.Atoi(args[i]); err == nil {\n'
        '\t\t\t\t\ttopK = v\n'
        '\t\t\t\t}\n'
        '\t\t\t}\n'
        '\t\t\tcontinue\n'
        '\t\t}\n'
        '\t\tif strings.HasPrefix(args[i], "--") { continue }\n'
        '\t\tf := args[i]\n'
        '\t\tres, tensors := parseCheckpoint(f)\n'
        '\t\tif !res.Valid {\n'
        '\t\t\toutputError(fmt.Sprintf("invalid file %s: %s", f, res.Error))\n'
        '\t\t}\n'
        '\t\ttmap := make(map[string]TensorInfo)\n'
        '\t\tfor _, t := range tensors {\n'
        '\t\t\ttmap[t.Name] = t\n'
        '\t\t\tallTensorNames[t.Name] = true\n'
        '\t\t}\n'
        '\t\tfiles = append(files, fileData{tensors: tmap})\n'
        '\t}'
    )
    if old_args not in code:
        raise RuntimeError("Could not find driftAnalysis args loop to patch")
    code = code.replace(old_args, new_args, 1)

    # ===== 3. Fix convergence comparison (strict -> non-strict) =====
    old_conv = (
        '\t\t\tallDecreasing := true\n'
        '\t\t\tallIncreasing := true\n'
        '\t\t\tfor i := 1; i < len(stepChanges); i++ {\n'
        '\t\t\t\tif stepChanges[i] >= stepChanges[i-1] { allDecreasing = false }\n'
        '\t\t\t\tif stepChanges[i] <= stepChanges[i-1] { allIncreasing = false }\n'
        '\t\t\t}\n'
        '\t\t\tif allDecreasing { convergence = "converging" }\n'
        '\t\t\tif allIncreasing { convergence = "diverging" }'
    )
    new_conv = (
        '\t\t\tallDecreasing := true\n'
        '\t\t\tallIncreasing := true\n'
        '\t\t\tfor i := 1; i < len(stepChanges); i++ {\n'
        '\t\t\t\tif stepChanges[i] > stepChanges[i-1] { allDecreasing = false }\n'
        '\t\t\t\tif stepChanges[i] < stepChanges[i-1] { allIncreasing = false }\n'
        '\t\t\t}\n'
        '\t\t\tif allDecreasing { convergence = "converging" }\n'
        '\t\t\tif allIncreasing && !allDecreasing { convergence = "diverging" }'
    )
    if old_conv not in code:
        raise RuntimeError("Could not find convergence comparison to patch")
    code = code.replace(old_conv, new_conv, 1)

    # ===== 4. Fix stability score denominator (stepChanges[0] -> maxChange) =====
    old_stab = (
        '\t\tstabilityScore := 0.0\n'
        '\t\tif stepChanges[0] == 0 {\n'
        '\t\t\tstabilityScore = 1.0\n'
        '\t\t} else {\n'
        '\t\t\tstabilityScore = 1.0 - (stepChanges[len(stepChanges)-1] / stepChanges[0])'
    )
    new_stab = (
        '\t\tstabilityScore := 0.0\n'
        '\t\tif maxChange == 0 {\n'
        '\t\t\tstabilityScore = 1.0\n'
        '\t\t} else {\n'
        '\t\t\tstabilityScore = 1.0 - (stepChanges[len(stepChanges)-1] / maxChange)'
    )
    if old_stab not in code:
        raise RuntimeError("Could not find stability score computation to patch")
    code = code.replace(old_stab, new_stab, 1)

    # ===== 5. Add top-k sort/slice + update DriftResult construction =====
    old_result = (
        '\tresult := DriftResult{\n'
        '\t\tNumSnapshots:       len(files),\n'
        '\t\tNumAnalyzedTensors: len(analyzedNames),\n'
        '\t\tSkippedTensors:     skippedNames,\n'
        '\t\tTensors:            tensorResults,\n'
        '\t\tOverallConvergence: overallConvergence,\n'
        '\t}'
    )
    new_result = (
        '\tif topK > 0 {\n'
        '\t\tsort.Slice(tensorResults, func(i, j int) bool {\n'
        '\t\t\treturn tensorResults[i].StabilityScore < tensorResults[j].StabilityScore\n'
        '\t\t})\n'
        '\t\tif topK < len(tensorResults) {\n'
        '\t\t\ttensorResults = tensorResults[:topK]\n'
        '\t\t}\n'
        '\t}\n'
        '\tresult := DriftResult{\n'
        '\t\tNumSnapshots:       len(files),\n'
        '\t\tNumAnalyzedTensors: len(analyzedNames),\n'
        '\t\tTopK:               topK,\n'
        '\t\tSkippedTensors:     skippedNames,\n'
        '\t\tTensors:            tensorResults,\n'
        '\t\tOverallConvergence: overallConvergence,\n'
        '\t}'
    )
    if old_result not in code:
        raise RuntimeError("Could not find DriftResult construction to patch")
    code = code.replace(old_result, new_result, 1)

    with open('main.go', 'w') as f:
        f.write(code)

    print("Patched main.go successfully")


if __name__ == '__main__':
    main()
