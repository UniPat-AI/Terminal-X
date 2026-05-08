Hey, so we ran into something weird with the sorting benchmark data and I need someone to dig into it.

We have five sorting runs that were done on different input arrays. Each run was instrumented to log every single comparison and swap to a JSONL trace file. The trace files live at `/app/data/traces/` (trace_1.jsonl through trace_5.jsonl), and the original unsorted arrays are at `/app/data/arrays/` (array_1.json through array_5.json — each one is a JSON array of integers, 50 elements).

The trace format is pretty straightforward, one JSON object per line:
- `{"op": "compare", "i": 3, "j": 7, "result": "lt"}` — means arr[i] < arr[j]
- `{"op": "swap", "i": 3, "j": 7}` — means arr[i] and arr[j] were swapped

There's a manifest at `/app/data/manifest.json` that records which sorting algorithm was supposedly used for each trace. The five algorithms in the mix are: `bubble_sort`, `selection_sort`, `insertion_sort`, `quicksort_lomuto`, and `merge_sort_bottomup`.

Here's the problem: we're pretty sure at least a couple of these traces are wrong. Either someone mixed up which algorithm was actually running, or the trace got corrupted somehow. We need you to figure out which ones are legit and which aren't.

The approach should be:

1. For each trace, replay the operations starting from the original array and verify whether the final state is actually sorted.
2. Implement your own reference versions of all five algorithms with the same comparison/swap instrumentation, run each one on the corresponding original array, and compare the resulting trace against what was recorded.
3. Classify each trace into one of three buckets:
   - `correct` — the trace matches exactly what the claimed algorithm would produce
   - `wrong_algorithm` — replaying the trace does produce a sorted result, but the operation sequence matches a different algorithm than what the manifest claims
   - `corrupted` — the trace doesn't even produce sorted output, or contains impossible operations

For anything classified as `wrong_algorithm`, identify which algorithm actually generated it.

Write the full analysis to `/app/output/trace_analysis.json`. It should have a `traces` array with 5 entries, each containing: `trace_id`, `claimed_algorithm`, `replay_result_sorted`, `classification`, `actual_algorithm`, `comparison_count`, `swap_count`, and `discrepancies`. Include a `summary` object with the aggregate counts.

Also dump a quick-reference CSV to `/app/output/algorithm_signatures.csv` with these columns: `trace_id,claimed,actual,comparison_count,swap_count,classification`.

Use Python for this. The arrays are 50 elements each.
