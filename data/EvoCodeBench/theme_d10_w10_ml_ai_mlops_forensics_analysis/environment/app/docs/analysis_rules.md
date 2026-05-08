# Analysis Rules and Query Language

## 1. Timeline Reconstruction

### 1.1 Merge Algorithm

Given multiple `.jsonl` shard files, the timeline is reconstructed as follows:

1. **Parse**: Read all entries from all shard files. Skip malformed JSON lines.
2. **Deduplicate**: Entries are keyed by `(epoch, step)`. When multiple entries share the same key:
   - If all numeric metric values (loss, lr, grad_norm, acc) are identical (within 1e-9 tolerance), keep one copy.
   - If values differ, this is a **conflict**. Resolution: keep the entry with the **latest** `ts` timestamp. Record the conflict.
3. **Sort**: Sort the unified timeline by `(epoch ASC, step ASC)`.
4. **Gap Detection**: A gap exists when consecutive entries (after sorting) satisfy:
   - Same epoch: `step_diff = next.step - curr.step > 1` AND `step_diff > 100`
   - Cross-epoch boundary: not a gap (step resets are normal at epoch boundaries)

### 1.2 Timeline Entry Output

After merge, each entry in the timeline has:
- All original fields from the winning entry
- An additional `"sources"` array listing which shard files contained this `(epoch, step)`
- If this entry was a conflict resolution, an additional `"conflict": true` field

---

## 2. Anomaly Detection Rules

Anomalies are classified by severity: `critical`, `high`, `medium`, `low`.

### 2.1 Gradient Norm Spike

- **Window**: Sliding window of 50 steps
- **Method**: Compute mean and standard deviation of `grad_norm` over the window
- **Trigger**: `grad_norm > mean + 3.0 * stddev` (Z-score > 3.0)
- **Severity**: `high` if Z-score > 5.0, else `medium`
- **Required data**: At least 50 entries with `grad_norm` before detection begins
- **Output fields**: `observed`, `window_mean`, `window_stddev`, `z_score`

### 2.2 Loss Divergence

- **Window**: Sliding window of 50 steps
- **Method**: Compare loss at window start vs window end
- **Trigger**: `(loss_end - loss_start) / |loss_start| > 1.0` (>100% increase)
- **Severity**: `critical` if increase > 5.0 (500%), else `high`
- **Guard**: Only trigger if `|loss_start| > 1e-6` (avoid division by near-zero)
- **Output fields**: `loss_start`, `loss_end`, `increase_ratio`, `window_start_step`, `window_end_step`

### 2.3 Learning Rate Anomaly

- **Method**: Analyze the sequence of `lr` values across sorted timeline
- **Trigger**: `lr` increases between consecutive entries UNLESS:
  - The increase coincides with an `epoch_end` event (warmup restart pattern)
  - The increase is the first entry (no previous to compare)
- **Severity**: `medium`
- **Output fields**: `prev_lr`, `curr_lr`, `step`

### 2.4 Metric Regression

- **Scope**: Between consecutive checkpoints (entries with `event == "checkpoint"` or between .mlck files sorted by epoch/step)
- **Trigger**: `acc` drops by more than 0.15 (absolute, not relative) between consecutive checkpoints
- **Severity**: `high`
- **Output fields**: `prev_acc`, `curr_acc`, `drop`, `prev_checkpoint`, `curr_checkpoint`

### 2.5 Checkpoint Integrity - Tensor Checksum

- **Method**: For each tensor in a `.mlck` file, compute SHA-256 of the data bytes and compare with stored checksum
- **Trigger**: Mismatch
- **Severity**: `critical`
- **Output fields**: `file`, `tensor_name`, `expected_checksum` (hex), `actual_checksum` (hex)

### 2.6 Checkpoint Integrity - Header Checksum

- **Method**: Compute FNV-1a 64-bit of bytes [0..48) and compare with stored value at offset 48
- **Trigger**: Mismatch
- **Severity**: `critical`
- **Output fields**: `file`, `expected_checksum` (hex), `actual_checksum` (hex)

### 2.7 Checkpoint Integrity - Signature

- **Method**: For signed checkpoints (Flags bit 0), compute HMAC-SHA256 of bytes [0..SignatureOffset) using SignerId as key, compare with stored signature
- **Trigger**: Mismatch
- **Severity**: `critical`
- **Output fields**: `file`, `signer_id`, `valid` (bool)

### 2.8 Provenance Chain Break

- **Method**: For each checkpoint with a non-empty `parent_hash`, verify that a checkpoint with that file hash exists in the evidence set
- **Trigger**: Parent checkpoint not found
- **Severity**: `high`
- **Output fields**: `file`, `parent_hash`, `found` (bool)

### 2.9 Training Gap

- **Method**: Consecutive timeline entries (after merge sort) have timestamps more than 2 hours apart
- **Trigger**: `time_diff > 7200 seconds` between consecutive entries within the same epoch
- **Severity**: `low`
- **Output fields**: `after_step`, `before_step`, `after_ts`, `before_ts`, `gap_seconds`

### 2.10 Dataset Hash Inconsistency

- **Method**: Compare `DatasetHash` across all checkpoints in the same lineage chain
- **Trigger**: Different `DatasetHash` values within the same chain
- **Severity**: `high`
- **Output fields**: `files`, `hashes` (list of unique hex hashes)

---

## 3. Query Language

### 3.1 Grammar

```
query      := condition (BOOL_OP condition)*
condition  := field COMP_OP value
BOOL_OP    := "AND" | "OR"
COMP_OP    := ">" | "<" | ">=" | "<=" | "==" | "!="
field      := "step" | "epoch" | "loss" | "lr" | "grad_norm" | "acc" | "event" | "ts"
value      := NUMBER | QUOTED_STRING | TIMESTAMP
NUMBER     := integer or float literal
QUOTED_STRING := '"' ... '"' (double-quoted string)
TIMESTAMP  := ISO 8601 format (e.g., 2024-01-15T10:30:00Z)
```

### 3.2 Operator Precedence

- `AND` binds tighter than `OR`
- Parentheses are NOT supported (keep the grammar simple)
- Evaluation: left to right with AND having higher precedence

Example: `loss > 1.0 OR grad_norm > 5.0 AND epoch == 3`
Parses as: `loss > 1.0 OR (grad_norm > 5.0 AND epoch == 3)`

### 3.3 Type Rules

- `step`, `epoch`: integer comparisons
- `loss`, `lr`, `grad_norm`, `acc`: float comparisons (tolerance 1e-9 for `==`)
- `event`: string comparisons (`==`, `!=` only)
- `ts`: timestamp comparisons (parse both sides as time, compare chronologically)

### 3.4 Output

JSON array of matching timeline entries (after reconstruction), sorted by `(epoch ASC, step ASC)`.

### 3.5 Error Handling

- Invalid query syntax: exit code 1, error message to stderr
- Unknown field name: exit code 1, error message to stderr
- Type mismatch (e.g., `event > 5`): exit code 1, error message to stderr

---

## 4. Lineage Graph Construction

### 4.1 Node Identification

Each `.mlck` checkpoint file is identified by the SHA-256 hash of its entire file content (hex-encoded).

### 4.2 Edge Construction

For each checkpoint with a non-empty `ParentHash` in the provenance section:
- If a checkpoint with that SHA-256 file hash exists in the evidence set, create a directed edge from parent to child.
- If no matching parent is found, the checkpoint is classified as an **orphan**.

### 4.3 Graph Validation

- The lineage graph must be a DAG. If a cycle is detected, report each cycle's member nodes.
- Roots: nodes with no incoming edges and empty `ParentHash`.
- Leaves: nodes with no outgoing edges.

### 4.4 Topological Sort

The lineage output includes a topological ordering of all non-orphan nodes, from root to leaf. If multiple valid orderings exist, sort by `CreationTimestamp` ascending as tiebreaker.
