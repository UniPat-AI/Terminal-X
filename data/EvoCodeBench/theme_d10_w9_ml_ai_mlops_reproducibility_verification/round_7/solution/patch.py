#!/usr/bin/env python3
"""Patch main.go for Round 7: fix timestamp validation (strict->non-strict) + add experiment_depths and max_width to audit-lineage."""


def main():
    with open('main.go', 'r') as f:
        code = f.read()

    # ===== 1. Fix timestamp check in auditLineage: !After -> Before =====
    old_ts_audit = (
        '\t\t\t\tif !childTime.After(parentTime) {\n'
        '\t\t\t\t\terrors = append(errors, fmt.Sprintf("timestamp violation: %s (%s) has parent %s (%s)",\n'
        '\t\t\t\t\t\texp.ID, exp.Timestamp, parent, parentExp.Timestamp))\n'
        '\t\t\t\t}'
    )
    new_ts_audit = (
        '\t\t\t\tif childTime.Before(parentTime) {\n'
        '\t\t\t\t\terrors = append(errors, fmt.Sprintf("timestamp violation: %s (%s) has parent %s (%s)",\n'
        '\t\t\t\t\t\texp.ID, exp.Timestamp, parent, parentExp.Timestamp))\n'
        '\t\t\t\t}'
    )
    if old_ts_audit not in code:
        raise RuntimeError("Could not find auditLineage timestamp check to patch")
    code = code.replace(old_ts_audit, new_ts_audit, 1)

    # ===== 2. Fix timestamp check in validateLineageDetailed: !After -> Before =====
    # This function was added by R3 and has the same indentation level
    # Both occurrences have 4-tab indent for the if statement
    # Use replace to change the second occurrence
    old_ts = '\t\t\t\tif !childTime.After(parentTime) {'
    new_ts = '\t\t\t\tif childTime.Before(parentTime) {'
    if old_ts not in code:
        raise RuntimeError("Could not find validateLineageDetailed timestamp check to patch")
    code = code.replace(old_ts, new_ts, 1)

    # ===== 3. Add ExperimentDepths and MaxWidth to LineageResult struct =====
    old_lineage_tail = (
        '\tTopoOrder []string `json:"topological_order,omitempty"`\n'
        '}'
    )
    new_lineage_tail = (
        '\tTopoOrder []string `json:"topological_order,omitempty"`\n'
        '\tExperimentDepths map[string]int `json:"experiment_depths,omitempty"`\n'
        '\tMaxWidth int `json:"max_width,omitempty"`\n'
        '}'
    )
    if old_lineage_tail not in code:
        raise RuntimeError("Could not find LineageResult struct tail to patch")
    code = code.replace(old_lineage_tail, new_lineage_tail, 1)

    # ===== 4. Add experiment_depths and max_width computation to auditLineage =====
    old_result_build = (
        '\tresult := LineageResult{\n'
        '\t\tValid:     true,\n'
        '\t\tNumExps:   len(input.Experiments),\n'
        '\t\tNumRoots:  numRoots,\n'
        '\t\tNumLeaves: numLeaves,\n'
        '\t\tMaxDepth:  maxDepth,\n'
        '\t\tTopoOrder: topoOrder,\n'
        '\t}'
    )
    new_result_build = (
        '\twidthMap := make(map[int]int)\n'
        '\tfor _, d := range depths {\n'
        '\t\twidthMap[d]++\n'
        '\t}\n'
        '\tmaxWidth := 0\n'
        '\tfor _, w := range widthMap {\n'
        '\t\tif w > maxWidth {\n'
        '\t\t\tmaxWidth = w\n'
        '\t\t}\n'
        '\t}\n'
        '\tresult := LineageResult{\n'
        '\t\tValid:            true,\n'
        '\t\tNumExps:          len(input.Experiments),\n'
        '\t\tNumRoots:         numRoots,\n'
        '\t\tNumLeaves:        numLeaves,\n'
        '\t\tMaxDepth:         maxDepth,\n'
        '\t\tTopoOrder:        topoOrder,\n'
        '\t\tExperimentDepths: depths,\n'
        '\t\tMaxWidth:         maxWidth,\n'
        '\t}'
    )
    if old_result_build not in code:
        raise RuntimeError("Could not find auditLineage result construction to patch")
    code = code.replace(old_result_build, new_result_build, 1)

    with open('main.go', 'w') as f:
        f.write(code)

    print("Patched main.go successfully")


if __name__ == '__main__':
    main()
