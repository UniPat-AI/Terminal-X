# NumeriForge Reproducibility Specification v1.0

## 1. Purpose

This document defines the reproducibility guarantees that NumeriForge provides. It covers seed management for deterministic execution, result integrity via checksums, and tolerance-based comparison for scientific value matching.

## 2. Seed Management

### 2.1 Seed Parameter

All experiment backends that use random number generation must accept a `seed` parameter:

- The CLI must accept a `--seed <integer>` flag.
- When a seed is provided, the experiment must produce **bit-identical** results across runs on the same platform.
- When no seed is provided, the system must generate a random seed and include it in the result metadata under the key `"seed"`.
- The seed must be recorded in the result metadata regardless of how it was obtained.

### 2.2 Isolated Random State

Each experiment invocation uses its own isolated random state seeded with the provided or generated seed. Experiments do not share random state with each other or with a global source.

### 2.3 Deterministic Guarantee

Given the same seed and parameters:
- Monte Carlo experiments must produce identical value sequences.
- Matrix experiments that generate random matrices must produce identical matrices.
- ODE solvers with noise injection must produce identical noise sequences.
- Statistical test experiments must generate identical samples.

ODE solvers without noise (e.g., `ode-euler`, `ode-rk4`) are already deterministic since they depend only on the system definition and step parameters.

## 3. Result Integrity

### 3.1 Checksum Computation

Every stored result must include a SHA-256 checksum of the canonical value representation.

**Canonical representation algorithm:**
1. Take the `Values` float64 slice from the result.
2. For each value, format it as `%.17e` (17 significant decimal digits in scientific notation). This ensures bit-level reproducibility of the text representation.
3. Join all formatted values with newline characters (`\n`).
4. Compute SHA-256 of the resulting UTF-8 byte string.
5. Encode the hash as lowercase hexadecimal.

**Storage:**
- The checksum must be stored in the `StoredResult` JSON under the key `"checksum"`.
- The checksum must also be stored in the result metadata under the key `"values_checksum"`.

### 3.2 Verify Command

The `numeriforge verify` command must:
1. Load the stored result by ID.
2. Recompute the checksum from the stored values using the canonical algorithm.
3. Compare with the stored checksum.
4. Print `VERIFIED: <id>` and exit 0 if checksums match.
5. Print `CORRUPTED: <id> (expected=<stored>, computed=<actual>)` and exit 1 if they differ.
6. Print `NO_CHECKSUM: <id>` and exit 2 if the stored result has no checksum field.

## 4. Tolerance-Based Comparison

### 4.1 Comparison Rules

The `tolerance` comparison mode must implement the following per-element comparison logic:

For each pair of values (a, b):

1. **NaN handling**: If both are NaN, they match. If only one is NaN, they do not match.
2. **Inf handling**: If both are +Inf, they match. If both are -Inf, they match. Mixed signs or one finite and one infinite do not match.
3. **Zero handling**: If both |a| and |b| are less than the absolute tolerance, they match.
4. **General case**: The values match if **either** of these conditions holds:
   - Absolute: `|a - b| <= absolute_tolerance`
   - Relative: `|a - b| / max(|a|, |b|) <= relative_tolerance`

### 4.2 Comparison Output

The comparison report for tolerance mode must include:
- The tolerances used (absolute and relative).
- Per-element match status for mismatched pairs.
- For each mismatch: index, label, both values, absolute difference, and relative difference.
- Overall match/mismatch summary.

### 4.3 Default Tolerances

- Default absolute tolerance: `1e-10`
- Default relative tolerance: `1e-8`

## 5. Backward Compatibility

Results stored without checksums (pre-reproducibility) remain loadable. The verify command reports `NO_CHECKSUM` for such results rather than treating them as corrupt.
