# RBAC/ABAC Policy Evaluation Engine Optimizer

You are given an access control policy evaluation engine in `/app/` that combines Role-Based Access Control (RBAC) and Attribute-Based Access Control (ABAC). The system works correctly but is extremely slow when processing large authorization request volumes (20K+ requests against 800+ policies). Your task is to optimize the evaluation engine to achieve target throughput while maintaining **exact authorization equivalence** — every request must receive the same ALLOW/DENY decision as the unoptimized version.

## Current Architecture

The engine consists of 7 Python modules:

### `policy_parser.py` — Policy Definition Parser
- Parses RBAC policies (role-to-permission mappings) and ABAC policies (attribute-based conditions)
- Each RBAC policy specifies: role, resource_type, action, effect (ALLOW/DENY)
- Each ABAC policy specifies: conditions (attribute expressions), resource_type, action, effect, priority
- Conditions are Python-like expressions evaluated with `eval()` against request context
- Currently parses all policies fresh for each evaluation batch — no pre-processing

### `role_resolver.py` — Role Hierarchy Resolver
- Resolves user roles through a role hierarchy (e.g., admin inherits manager, manager inherits editor)
- Currently walks the hierarchy tree on EVERY authorization request
- No caching of effective role sets
- Multi-role users require separate hierarchy walks per role

### `policy_evaluator.py` — Policy Evaluation Engine
- Evaluates all policies for each request (linear scan, O(n) per request)
- Deny-override combining: if ANY policy denies, result is DENY
- No indexing by resource type or action
- No short-circuit evaluation (continues even after finding a DENY in deny-override mode)
- ABAC conditions evaluated via `eval()` on every request — no pre-compilation

### `decision_cache.py` — Decision Cache (STUB)
- Currently a no-op passthrough
- Must implement: LRU memoization of authorization decisions for identical request contexts
- Cache key must capture: user roles, resource type, action, and relevant attributes

### `batch_authorizer.py` — Batch Authorization Processor
- Processes authorization requests one at a time
- No request grouping or batch optimization
- No statistics collection

### `attribute_compiler.py` — Attribute Expression Compiler (STUB)
- Currently evaluates ABAC conditions as raw strings via `eval()` on each request
- Must implement: pre-compilation of attribute expressions to callable functions
- Must handle: comparison operators, logical operators, `in` checks, nested attribute access

### `report_generator.py` — Performance Report Generator
- Generates optimization reports comparing before/after metrics
- Must produce: `/app/output/optimization_report.json` and `/app/output/performance_comparison.md`

## Input Data

- `/app/data/users.json` — 500 users with role assignments and attributes
- `/app/data/roles.json` — 50 roles with hierarchy (parent-child relationships)
- `/app/data/policies.json` — 820 RBAC + ABAC policies with conditions and priorities
- `/app/data/auth_requests.jsonl` — 20,000 authorization requests for correctness testing
- `/app/data/bench_requests.jsonl` — 100,000 benchmark requests (with locality patterns)

## Requirements

### R1: Policy Decision Cache (decision_cache.py)
- Implement LRU cache with configurable capacity (default 10,000 entries)
- Cache key: (frozenset(effective_roles), resource_type, action, attribute_hash)
- Attribute hash: deterministic hash of sorted relevant attribute key-value pairs
- Cache must be invalidated when role assignments change
- Track hit/miss statistics
- Target: >= 40% cache hit rate on benchmark traffic

### R2: Policy Index by Resource Type and Action (policy_evaluator.py)
- Build an index mapping (resource_type, action) to relevant policies
- Skip irrelevant policies during evaluation (only check policies matching the request)
- Maintain separate RBAC and ABAC policy indices
- Wildcard resource types ("*") must be included in all index entries

### R3: Short-Circuit Evaluation (policy_evaluator.py)
- Deny-override mode: stop at first DENY result (no need to check remaining policies)
- Allow-override mode: stop at first ALLOW result
- Must preserve exact decision semantics (same final decision as full evaluation)
- Priority-ordered evaluation: higher priority policies evaluated first

### R4: Role Hierarchy Flattening (role_resolver.py)
- Pre-compute the complete effective role set for each user at initialization
- Cache the flattened role sets so subsequent requests use O(1) lookup
- Handle circular hierarchy references gracefully (detect and break cycles)
- Support dynamic role assignment updates with cache invalidation

### R5: Attribute Expression Pre-Compilation (attribute_compiler.py)
- Parse ABAC condition strings into compiled callable functions at policy load time
- Support operators: ==, !=, <, >, <=, >=, `in`, `not in`, `and`, `or`, `not`
- Support nested attribute access: `user.department`, `resource.classification`
- Pre-validate all expressions at compilation time (fail fast on invalid syntax)
- Compiled functions must be 5x+ faster than eval() per evaluation

### R6: Batch Authorization with Request Grouping (batch_authorizer.py)
- Group requests by (resource_type, action) before evaluation
- Process each group against its relevant policy subset (from index)
- Collect per-batch timing statistics: p50, p95, p99 latency
- Generate throughput curve data (requests/sec vs batch_size)

### R7: Authorization Equivalence Verification (policy_evaluator.py)
- Before applying optimizations, verify identical decisions for ALL test requests
- Run verification comparing naive evaluator vs optimized evaluator
- Generate verification report: total_tested, all_passed (bool), mismatches (list)
- If any mismatch: REJECT optimization and fall back to naive evaluator
- Critical: no DENY-to-ALLOW change is ever acceptable (security violation)

### R8: Performance Report (report_generator.py)
- Generate `/app/output/optimization_report.json` with structure:
  ```json
  {
    "policy_stats": {"total_policies": N, "rbac_count": R, "abac_count": A, "indexed_groups": G},
    "role_stats": {"total_roles": N, "total_users": U, "max_effective_roles": M, "avg_effective_roles": A},
    "equivalence": {"total_tested": N, "all_passed": true, "mismatches": []},
    "performance": {
      "original": {"total_ms": X, "per_request_us": Y, "requests_per_sec": Z},
      "optimized": {"total_ms": X, "per_request_us": Y, "requests_per_sec": Z},
      "speedup": S,
      "cache_stats": {"hits": H, "misses": M, "hit_rate_pct": R, "evictions": E}
    },
    "batch_stats": {"p50_ms": X, "p95_ms": X, "p99_ms": X},
    "compilation_stats": {"expressions_compiled": N, "compilation_time_ms": T}
  }
  ```
- Generate `/app/output/performance_comparison.md` with before/after table

## Performance Targets

- **Throughput**: optimized engine must achieve >= 10x speedup on benchmark requests
- **Memory**: peak memory usage must not exceed 128MB for full policy set
- **Cache hit rate**: decision cache must achieve >= 40% hit rate on benchmark traffic
- **Equivalence**: 100% decision equivalence on all test data (zero tolerance)
- **Batch p99**: p99 batch latency must be < 2x median (p50) batch latency
- **Compilation**: all ABAC expressions compiled without runtime errors

## Execution

Run `python3 /app/main.py` which orchestrates all steps:
1. Load users, roles, and policies
2. Flatten role hierarchy and pre-compute effective roles
3. Compile ABAC attribute expressions
4. Build policy index by (resource_type, action)
5. Run equivalence verification on test requests
6. Benchmark original vs optimized on bench_requests.jsonl
7. Generate all reports

## Output Files

All output must be written to `/app/output/`:
- `optimization_report.json` — structured metrics (exact schema above)
- `performance_comparison.md` — human-readable report with tables
- `equivalence_verification.json` — detailed verification results
- `decision_audit.json` — sample of 100 authorization decisions with full trace
- `throughput_curve.csv` — batch_size,requests_per_sec columns for 5 data points
