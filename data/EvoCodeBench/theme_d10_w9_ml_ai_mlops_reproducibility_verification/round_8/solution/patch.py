#!/usr/bin/env python3
"""Patch main.go for Round 8: change stability denominator to meanChange + add 'stable' convergence."""


def main():
    with open('main.go', 'r') as f:
        code = f.read()

    # ===== 1. Change stability denominator from maxChange to meanChange =====
    old_stab = (
        '\t\tstabilityScore := 0.0\n'
        '\t\tif maxChange == 0 {\n'
        '\t\t\tstabilityScore = 1.0\n'
        '\t\t} else {\n'
        '\t\t\tstabilityScore = 1.0 - (stepChanges[len(stepChanges)-1] / maxChange)'
    )
    new_stab = (
        '\t\tstabilityScore := 0.0\n'
        '\t\tif meanChange == 0 {\n'
        '\t\t\tstabilityScore = 1.0\n'
        '\t\t} else {\n'
        '\t\t\tstabilityScore = 1.0 - (stepChanges[len(stepChanges)-1] / meanChange)'
    )
    if old_stab not in code:
        raise RuntimeError("Could not find stability score computation to patch")
    code = code.replace(old_stab, new_stab, 1)

    # ===== 2. Add "stable" convergence: equal non-zero step changes =====
    # After R5, the convergence block is:
    #   allDecreasing := true / allIncreasing := true
    #   ... non-strict comparisons ...
    #   if allDecreasing { convergence = "converging" }
    #   if allIncreasing && !allDecreasing { convergence = "diverging" }
    # We need to add: if allDecreasing && allIncreasing (all equal) and stepChanges[0]>0 -> "stable"
    old_conv = (
        '\t\t\tif allDecreasing { convergence = "converging" }\n'
        '\t\t\tif allIncreasing && !allDecreasing { convergence = "diverging" }'
    )
    new_conv = (
        '\t\t\tallEqual := allDecreasing && allIncreasing\n'
        '\t\t\tif allEqual && stepChanges[0] > 0 {\n'
        '\t\t\t\tconvergence = "stable"\n'
        '\t\t\t} else if allDecreasing {\n'
        '\t\t\t\tconvergence = "converging"\n'
        '\t\t\t} else if allIncreasing && !allDecreasing {\n'
        '\t\t\t\tconvergence = "diverging"\n'
        '\t\t\t}'
    )
    if old_conv not in code:
        raise RuntimeError("Could not find convergence classification to patch")
    code = code.replace(old_conv, new_conv, 1)

    # ===== 3. "stable" should not count as converging or diverging =====
    old_count = (
        '\t\tif convergence == "converging" { convergingCount++ }\n'
        '\t\tif convergence == "diverging" { divergingCount++ }'
    )
    if old_count not in code:
        raise RuntimeError("Could not find convergence counting to patch")
    # No change needed: "stable" already won't match "converging" or "diverging"
    # But we keep the check to verify the code is in expected state

    with open('main.go', 'w') as f:
        f.write(code)

    print("Patched main.go successfully")


if __name__ == '__main__':
    main()
