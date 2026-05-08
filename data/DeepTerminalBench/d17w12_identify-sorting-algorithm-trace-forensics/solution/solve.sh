#!/bin/bash
# Terminal-Bench Canary String, DO NOT REMOVE: terminal-bench-canary
set -e
cd /app

mkdir -p /app/output

cat > /app/solve_traces.py << 'PYEOF'
import json
import csv
import os
from collections import defaultdict

def load_array(path):
    with open(path) as f:
        return json.load(f)

def load_trace(path):
    ops = []
    with open(path) as f:
        for line in f:
            line = line.strip()
            if line:
                ops.append(json.loads(line))
    return ops

def replay_trace(arr, ops):
    """Replay trace operations on a copy of arr. Return (result_arr, valid)."""
    a = list(arr)
    n = len(a)
    for op in ops:
        if op["op"] == "compare":
            i, j = op["i"], op["j"]
            if i < 0 or i >= n or j < 0 or j >= n:
                return a, False
            expected_result = op["result"]
            if a[i] < a[j]:
                actual = "lt"
            elif a[i] > a[j]:
                actual = "gt"
            else:
                actual = "eq"
            if actual != expected_result:
                return a, False  # corrupted
        elif op["op"] == "swap":
            i, j = op["i"], op["j"]
            if i < 0 or i >= n or j < 0 or j >= n:
                return a, False
            a[i], a[j] = a[j], a[i]
    return a, True

def is_sorted(arr):
    return all(arr[i] <= arr[i+1] for i in range(len(arr)-1))

# ---- Reference sorting algorithms with instrumentation ----

def bubble_sort_traced(arr):
    a = list(arr)
    n = len(a)
    ops = []
    for i in range(n):
        for j in range(0, n - i - 1):
            if a[j] < a[j+1]:
                r = "lt"
            elif a[j] > a[j+1]:
                r = "gt"
            else:
                r = "eq"
            ops.append({"op": "compare", "i": j, "j": j+1, "result": r})
            if a[j] > a[j+1]:
                a[j], a[j+1] = a[j+1], a[j]
                ops.append({"op": "swap", "i": j, "j": j+1})
    return ops

def selection_sort_traced(arr):
    a = list(arr)
    n = len(a)
    ops = []
    for i in range(n):
        min_idx = i
        for j in range(i+1, n):
            if a[j] < a[min_idx]:
                r = "lt"
            elif a[j] > a[min_idx]:
                r = "gt"
            else:
                r = "eq"
            ops.append({"op": "compare", "i": j, "j": min_idx, "result": r})
            if a[j] < a[min_idx]:
                min_idx = j
        if min_idx != i:
            a[i], a[min_idx] = a[min_idx], a[i]
            ops.append({"op": "swap", "i": i, "j": min_idx})
    return ops

def insertion_sort_traced(arr):
    a = list(arr)
    n = len(a)
    ops = []
    for i in range(1, n):
        j = i
        while j > 0:
            if a[j-1] < a[j]:
                r = "lt"
            elif a[j-1] > a[j]:
                r = "gt"
            else:
                r = "eq"
            ops.append({"op": "compare", "i": j-1, "j": j, "result": r})
            if a[j-1] > a[j]:
                a[j-1], a[j] = a[j], a[j-1]
                ops.append({"op": "swap", "i": j-1, "j": j})
                j -= 1
            else:
                break
    return ops

def quicksort_lomuto_traced(arr):
    a = list(arr)
    ops = []

    def partition(lo, hi):
        pivot = a[hi]
        i = lo
        for j in range(lo, hi):
            if a[j] < pivot:
                cmp_r = "lt"
            elif a[j] > pivot:
                cmp_r = "gt"
            else:
                cmp_r = "eq"
            ops.append({"op": "compare", "i": j, "j": hi, "result": cmp_r})
            if a[j] <= pivot:
                if i != j:
                    a[i], a[j] = a[j], a[i]
                    ops.append({"op": "swap", "i": i, "j": j})
                i += 1
        if i != hi:
            a[i], a[hi] = a[hi], a[i]
            ops.append({"op": "swap", "i": i, "j": hi})
        return i

    def qsort(lo, hi):
        if lo < hi:
            p = partition(lo, hi)
            qsort(lo, p - 1)
            qsort(p + 1, hi)

    if len(a) > 1:
        qsort(0, len(a) - 1)
    return ops

def merge_sort_bottomup_traced(arr):
    a = list(arr)
    n = len(a)
    ops = []

    def merge(lo, mid, hi):
        # In-place merge using insertion-style approach
        i = lo
        j = mid + 1
        while i <= mid and j <= hi:
            if a[i] < a[j]:
                r = "lt"
            elif a[i] > a[j]:
                r = "gt"
            else:
                r = "eq"
            ops.append({"op": "compare", "i": i, "j": j, "result": r})
            if a[i] <= a[j]:
                i += 1
            else:
                val = a[j]
                # shift elements right
                for k in range(j, i, -1):
                    a[k] = a[k-1]
                    ops.append({"op": "swap", "i": k, "j": k-1})
                a[i] = val
                i += 1
                mid += 1
                j += 1

    width = 1
    while width < n:
        lo = 0
        while lo < n:
            mid = min(lo + width - 1, n - 1)
            hi = min(lo + 2 * width - 1, n - 1)
            if mid < hi:
                merge(lo, mid, hi)
            lo += 2 * width
        width *= 2

    return ops

ALGORITHMS = {
    "bubble_sort": bubble_sort_traced,
    "selection_sort": selection_sort_traced,
    "insertion_sort": insertion_sort_traced,
    "quicksort_lomuto": quicksort_lomuto_traced,
    "merge_sort_bottomup": merge_sort_bottomup_traced,
}

def traces_match(recorded, expected):
    """Check if two trace op lists match exactly."""
    if len(recorded) != len(expected):
        return False
    for r, e in zip(recorded, expected):
        if r != e:
            return False
    return True

def find_discrepancies(recorded, expected, max_count=5):
    """Find first N mismatches between traces."""
    discs = []
    max_len = max(len(recorded), len(expected))
    for i in range(min(max_len, len(recorded))):
        if i >= len(expected):
            discs.append(f"Op {i}: recorded has extra op {recorded[i]}")
        elif recorded[i] != expected[i]:
            discs.append(f"Op {i}: recorded {recorded[i]} vs expected {expected[i]}")
        if len(discs) >= max_count:
            break
    if len(recorded) < len(expected) and len(discs) < max_count:
        discs.append(f"Recorded trace shorter: {len(recorded)} vs {len(expected)} ops")
    return discs

def main():
    manifest = json.load(open("/app/data/manifest.json"))

    results = []
    for i in range(1, 6):
        tid = f"trace_{i}"
        arr = load_array(f"/app/data/arrays/array_{i}.json")
        trace_ops = load_trace(f"/app/data/traces/{tid}.jsonl")
        claimed = manifest[tid]

        # Count ops
        compare_count = sum(1 for op in trace_ops if op["op"] == "compare")
        swap_count = sum(1 for op in trace_ops if op["op"] == "swap")

        # Replay
        replayed, replay_valid = replay_trace(arr, trace_ops)
        replay_sorted = replay_valid and is_sorted(replayed)

        if not replay_sorted:
            # Corrupted
            results.append({
                "trace_id": tid,
                "claimed_algorithm": claimed,
                "replay_result_sorted": False,
                "classification": "corrupted",
                "actual_algorithm": None,
                "comparison_count": compare_count,
                "swap_count": swap_count,
                "discrepancies": ["Replay did not produce sorted output"]
            })
            continue

        # Generate expected trace for claimed algorithm
        expected_ops = ALGORITHMS[claimed](arr)
        if traces_match(trace_ops, expected_ops):
            results.append({
                "trace_id": tid,
                "claimed_algorithm": claimed,
                "replay_result_sorted": True,
                "classification": "correct",
                "actual_algorithm": None,
                "comparison_count": compare_count,
                "swap_count": swap_count,
                "discrepancies": []
            })
        else:
            # Check other algorithms
            actual_algo = None
            for algo_name, algo_func in ALGORITHMS.items():
                if algo_name == claimed:
                    continue
                other_ops = algo_func(arr)
                if traces_match(trace_ops, other_ops):
                    actual_algo = algo_name
                    break

            discs = find_discrepancies(trace_ops, expected_ops)

            if actual_algo:
                results.append({
                    "trace_id": tid,
                    "claimed_algorithm": claimed,
                    "replay_result_sorted": True,
                    "classification": "wrong_algorithm",
                    "actual_algorithm": actual_algo,
                    "comparison_count": compare_count,
                    "swap_count": swap_count,
                    "discrepancies": discs
                })
            else:
                results.append({
                    "trace_id": tid,
                    "claimed_algorithm": claimed,
                    "replay_result_sorted": True,
                    "classification": "corrupted",
                    "actual_algorithm": None,
                    "comparison_count": compare_count,
                    "swap_count": swap_count,
                    "discrepancies": discs
                })

    # Summary
    correct_count = sum(1 for r in results if r["classification"] == "correct")
    wrong_count = sum(1 for r in results if r["classification"] == "wrong_algorithm")
    corrupted_count = sum(1 for r in results if r["classification"] == "corrupted")
    total_cmp = sum(r["comparison_count"] for r in results)
    total_swp = sum(r["swap_count"] for r in results)

    report = {
        "traces": results,
        "summary": {
            "correct_count": correct_count,
            "wrong_algorithm_count": wrong_count,
            "corrupted_count": corrupted_count,
            "total_comparisons": total_cmp,
            "total_swaps": total_swp,
        }
    }

    with open("/app/output/trace_analysis.json", "w") as f:
        json.dump(report, f, indent=2)

    with open("/app/output/algorithm_signatures.csv", "w", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(["trace_id", "claimed", "actual", "comparison_count", "swap_count", "classification"])
        for r in results:
            writer.writerow([
                r["trace_id"], r["claimed_algorithm"],
                r["actual_algorithm"] if r["actual_algorithm"] else "",
                r["comparison_count"], r["swap_count"], r["classification"]
            ])

    print(f"Analysis complete: {correct_count} correct, {wrong_count} wrong_algorithm, {corrupted_count} corrupted")

if __name__ == "__main__":
    main()
PYEOF

python3 /app/solve_traces.py
