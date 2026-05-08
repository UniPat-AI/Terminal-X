#!/usr/bin/env python3
"""Patch main.go for Round 3: fix generate-report comparison + sort drift-analysis output + detailed lineage errors in generate-report."""


def main():
    with open('main.go', 'r') as f:
        code = f.read()

    # ===== 1. Add "sort" to imports =====
    code = code.replace(
        '"strings"\n\t"time"',
        '"sort"\n\t"strings"\n\t"time"'
    )

    # ===== 2. Fix generate-report comparison to track missing tensors =====
    old_comparison = (
        '\t\t\ttotalTensors := 0\n'
        '\t\t\tdiffTensors := 0\n'
        '\t\t\tfor _, t1 := range tensors1 {\n'
        '\t\t\t\tif t2, ok := tensorMap2[t1.Name]; ok {\n'
        '\t\t\t\t\ttotalTensors++\n'
        '\t\t\t\t\tcomp := compareTensorData(t1, t2, 1e-7, 1e-5, "strict")\n'
        '\t\t\t\t\tif !comp.Match {\n'
        '\t\t\t\t\t\tdiffTensors++\n'
        '\t\t\t\t\t}\n'
        '\t\t\t\t}\n'
        '\t\t\t}\n'
        '\t\t\tcompMatch := diffTensors == 0\n'
        '\t\t\treport["comparison"] = map[string]interface{}{\n'
        '\t\t\t\t"match":   compMatch,\n'
        '\t\t\t\t"summary": fmt.Sprintf("%d/%d tensors differ", diffTensors, totalTensors),\n'
        '\t\t\t}'
    )

    new_comparison = (
        '\t\t\ttotalTensors := 0\n'
        '\t\t\tdiffTensors := 0\n'
        '\t\t\tmissingCount := 0\n'
        '\t\t\tfor _, t1 := range tensors1 {\n'
        '\t\t\t\tif _, ok := tensorMap2[t1.Name]; !ok {\n'
        '\t\t\t\t\tmissingCount++\n'
        '\t\t\t\t}\n'
        '\t\t\t}\n'
        '\t\t\tfor _, t2 := range tensors2 {\n'
        '\t\t\t\tif _, ok := tensorMap1[t2.Name]; !ok {\n'
        '\t\t\t\t\tmissingCount++\n'
        '\t\t\t\t}\n'
        '\t\t\t}\n'
        '\t\t\tfor _, t1 := range tensors1 {\n'
        '\t\t\t\tif t2, ok := tensorMap2[t1.Name]; ok {\n'
        '\t\t\t\t\ttotalTensors++\n'
        '\t\t\t\t\tcomp := compareTensorData(t1, t2, 1e-7, 1e-5, "strict")\n'
        '\t\t\t\t\tif !comp.Match {\n'
        '\t\t\t\t\t\tdiffTensors++\n'
        '\t\t\t\t\t}\n'
        '\t\t\t\t}\n'
        '\t\t\t}\n'
        '\t\t\tcompMatch := diffTensors == 0 && missingCount == 0\n'
        '\t\t\tsummary := fmt.Sprintf("%d/%d tensors differ", diffTensors, totalTensors)\n'
        '\t\t\tif missingCount > 0 {\n'
        '\t\t\t\tsummary += fmt.Sprintf(", %d tensors missing", missingCount)\n'
        '\t\t\t}\n'
        '\t\t\treport["comparison"] = map[string]interface{}{\n'
        '\t\t\t\t"match":   compMatch,\n'
        '\t\t\t\t"summary": summary,\n'
        '\t\t\t}'
    )

    if old_comparison not in code:
        raise RuntimeError("Could not find generate-report comparison block to patch")

    code = code.replace(old_comparison, new_comparison, 1)

    # ===== 3. Sort drift-analysis tensor names =====
    old_drift = 'if skippedNames == nil { skippedNames = []string{} }\n\tvar tensorResults []DriftTensorResult'
    new_drift = 'sort.Strings(analyzedNames)\n\tsort.Strings(skippedNames)\n\tif skippedNames == nil { skippedNames = []string{} }\n\tvar tensorResults []DriftTensorResult'

    if old_drift not in code:
        raise RuntimeError("Could not find drift-analysis skippedNames block to patch")

    code = code.replace(old_drift, new_drift, 1)

    # ===== 4. Add validateLineageDetailed function before quickLineageCheck =====
    validate_func = '''func validateLineageDetailed(input LineageInput) (bool, int, []string) {
\tvar errors []string
\tidSet := make(map[string]bool)
\tidToExp := make(map[string]LineageExperiment)
\tfor _, exp := range input.Experiments {
\t\tif idSet[exp.ID] {
\t\t\terrors = append(errors, fmt.Sprintf("duplicate id: %s", exp.ID))
\t\t}
\t\tidSet[exp.ID] = true
\t\tidToExp[exp.ID] = exp
\t\tif exp.CheckpointHash == "" {
\t\t\terrors = append(errors, fmt.Sprintf("empty checkpoint_hash for: %s", exp.ID))
\t\t}
\t}
\tfor _, exp := range input.Experiments {
\t\tfor _, parent := range exp.Parents {
\t\t\tif !idSet[parent] {
\t\t\t\terrors = append(errors, fmt.Sprintf("unresolved parent reference: %s in experiment %s", parent, exp.ID))
\t\t\t}
\t\t}
\t}
\tchildren := make(map[string][]string)
\tinDegree := make(map[string]int)
\tfor _, exp := range input.Experiments {
\t\tif _, ok := inDegree[exp.ID]; !ok {
\t\t\tinDegree[exp.ID] = 0
\t\t}
\t\tfor _, parent := range exp.Parents {
\t\t\tchildren[parent] = append(children[parent], exp.ID)
\t\t\tinDegree[exp.ID]++
\t\t}
\t}
\tvar queue []string
\tfor _, exp := range input.Experiments {
\t\tif inDegree[exp.ID] == 0 {
\t\t\tqueue = append(queue, exp.ID)
\t\t}
\t}
\tvar topoOrder []string
\tfor len(queue) > 0 {
\t\tnode := queue[0]
\t\tqueue = queue[1:]
\t\ttopoOrder = append(topoOrder, node)
\t\tfor _, child := range children[node] {
\t\t\tinDegree[child]--
\t\t\tif inDegree[child] == 0 {
\t\t\t\tqueue = append(queue, child)
\t\t\t}
\t\t}
\t}
\tif len(topoOrder) != len(input.Experiments) {
\t\tcycleNodes := []string{}
\t\tfor _, exp := range input.Experiments {
\t\t\tif inDegree[exp.ID] > 0 {
\t\t\t\tcycleNodes = append(cycleNodes, exp.ID)
\t\t\t}
\t\t}
\t\terrors = append(errors, fmt.Sprintf("cycle detected involving: %s", strings.Join(cycleNodes, ", ")))
\t}
\tfor _, exp := range input.Experiments {
\t\tchildTime, err1 := time.Parse(time.RFC3339, exp.Timestamp)
\t\tif err1 != nil {
\t\t\tcontinue
\t\t}
\t\tfor _, parent := range exp.Parents {
\t\t\tif parentExp, ok := idToExp[parent]; ok {
\t\t\t\tparentTime, err2 := time.Parse(time.RFC3339, parentExp.Timestamp)
\t\t\t\tif err2 != nil {
\t\t\t\t\tcontinue
\t\t\t\t}
\t\t\t\tif !childTime.After(parentTime) {
\t\t\t\t\terrors = append(errors, fmt.Sprintf("timestamp violation: %s (%s) has parent %s (%s)",
\t\t\t\t\t\texp.ID, exp.Timestamp, parent, parentExp.Timestamp))
\t\t\t\t}
\t\t\t}
\t\t}
\t}
\tif len(errors) > 0 {
\t\treturn false, 0, errors
\t}
\tnumRoots := 0
\tnumLeaves := 0
\tfor _, exp := range input.Experiments {
\t\tif len(exp.Parents) == 0 {
\t\t\tnumRoots++
\t\t}
\t\tif len(children[exp.ID]) == 0 {
\t\t\tnumLeaves++
\t\t}
\t}
\tdepths := make(map[string]int)
\tvar computeDepth func(id string) int
\tcomputeDepth = func(id string) int {
\t\tif d, ok := depths[id]; ok {
\t\t\treturn d
\t\t}
\t\texp := idToExp[id]
\t\tmaxParentDepth := 0
\t\tfor _, parent := range exp.Parents {
\t\t\tpd := computeDepth(parent)
\t\t\tif pd > maxParentDepth {
\t\t\t\tmaxParentDepth = pd
\t\t\t}
\t\t}
\t\tdepths[id] = maxParentDepth + 1
\t\treturn depths[id]
\t}
\tmaxDepth := 0
\tfor _, exp := range input.Experiments {
\t\td := computeDepth(exp.ID)
\t\tif d > maxDepth {
\t\t\tmaxDepth = d
\t\t}
\t}
\treturn true, maxDepth, nil
}

'''

    quick_marker = 'func quickLineageCheck(input LineageInput) (bool, int) {'
    if quick_marker not in code:
        raise RuntimeError("Could not find quickLineageCheck function")
    code = code.replace(quick_marker, validate_func + quick_marker, 1)

    # ===== 5. Replace quickLineageCheck call in generate-report with validateLineageDetailed =====
    old_lineage_call = (
        '\t\t\t\tlineageValid, lineageDepth := quickLineageCheck(input)\n'
        '\t\t\t\tif lineageValid {\n'
        '\t\t\t\t\treport["lineage"] = map[string]interface{}{"valid": true, "depth": lineageDepth}\n'
        '\t\t\t\t} else {\n'
        '\t\t\t\t\treport["lineage"] = map[string]interface{}{"valid": false}\n'
        '\t\t\t\t\toverallReproducible = false\n'
        '\t\t\t\t\tissues = append(issues, "Lineage validation failed")\n'
        '\t\t\t\t}'
    )

    new_lineage_call = (
        '\t\t\t\tlineageValid, lineageDepth, lineageErrors := validateLineageDetailed(input)\n'
        '\t\t\t\tif lineageValid {\n'
        '\t\t\t\t\treport["lineage"] = map[string]interface{}{"valid": true, "depth": lineageDepth}\n'
        '\t\t\t\t} else {\n'
        '\t\t\t\t\treport["lineage"] = map[string]interface{}{"valid": false, "errors": lineageErrors}\n'
        '\t\t\t\t\toverallReproducible = false\n'
        '\t\t\t\t\tissues = append(issues, "Lineage validation failed")\n'
        '\t\t\t\t}'
    )

    if old_lineage_call not in code:
        raise RuntimeError("Could not find generate-report lineage call to patch")

    code = code.replace(old_lineage_call, new_lineage_call, 1)

    with open('main.go', 'w') as f:
        f.write(code)

    print("Patched main.go successfully")


if __name__ == '__main__':
    main()
