# ML Training Checkpoint Recovery

So here's the situation: we had a distributed training job running on 2 data-parallel workers, training a network with three components — an encoder, a decoder, and a classifier. Checkpoints were being saved every 500 steps into `/app/checkpoints/`. The job crashed at step 2847, and now we need to figure out what we can salvage.

The checkpoint files use a custom binary format (details below), and several of them have various issues — some got corrupted, some weren't fully written to disk, and a couple are in an older format version. Your job is to audit every checkpoint, figure out the best point to resume training from, and produce a detailed recovery plan.

## Binary Checkpoint Format

Files are named `ckpt_step{N}_worker{W}.bin`. There are two format versions you need to handle:

### Version 2 (current)
```
[Header: 32 bytes]
  - Magic bytes: b'MLCK' (4 bytes)
  - Format version: uint16 LE (2 bytes) — must be 1 or 2
  - Step number: uint32 LE (4 bytes)
  - Worker ID: uint16 LE (2 bytes)
  - Num tensors: uint32 LE (4 bytes)
  - Timestamp: float64 LE (8 bytes, Unix epoch)
  - Header CRC32: uint32 LE (4 bytes) — CRC32 of the preceding 24 bytes
  - Reserved: 4 bytes (zeros)

[For each tensor:]
  [Tensor Header]
    - Name length: uint16 LE (2 bytes)
    - Name: UTF-8 string (name_length bytes)
    - Dtype code: uint8 (1 byte) — 0=float32, 1=float64, 2=float16, 3=int32, 4=int64
    - Num dimensions: uint8 (1 byte)
    - Shape: uint32 LE × num_dimensions
    - Data length: uint64 LE (8 bytes)
    - Data CRC32: uint32 LE (4 bytes) — CRC32 of the following data_length bytes
  [Tensor Data: data_length bytes]
    - Raw tensor data in row-major (C) order, little-endian

[Footer: 16 bytes]
  - Tensor count verification: uint32 LE (4 bytes) — must match header
  - Total data bytes: uint64 LE (8 bytes) — sum of all tensor data_length values
  - Footer magic: b'DONE' (4 bytes)
```

### Version 1 (legacy)
Same layout, but with these differences:
- `data_length` is uint32 LE (4 bytes) instead of uint64
- No per-tensor `Data CRC32` field at all
- Footer's `Total data bytes` is uint32 LE instead of uint64

## Files You Have

- `/app/checkpoints/` — 12 checkpoint files (steps 500 through 3000, 2 workers each)
- `/app/training_log.jsonl` — Per-step training metrics (steps 1–2847)
- `/app/model_config.json` — Architecture info and optimizer settings
- `/app/expected_tensors.json` — What tensors should be present, organized by component: `{component: [{name, shape, dtype}]}`

## Known Issues in the Checkpoints

These are the kinds of corruption you'll find in the data:

1. **CRC mismatch** — Bit-rot: some tensor data was partially overwritten, so the stored CRC won't match
2. **Truncated files** — Disk flush didn't complete; the file just ends mid-tensor
3. **Missing tensors** — Some checkpoints are incomplete (optimizer momentum states dropped)
4. **Legacy format** — Two files use version 1
5. **Duplicate tensor names** — One file has the same tensor saved twice; use the last occurrence
6. **NaN/Inf** — Training instability caused some tensor values to go to NaN or Inf
7. **Worker divergence** — At some steps, the two workers' tensor norms differ by more than 10%: `abs(norm_w0 - norm_w1) / max(norm_w0, norm_w1) > 0.10`
8. **Bad header CRC** — One file's header is corrupted; mark it `corrupted` and skip it entirely
9. **BOM prefix** — One version 1 file has a UTF-8 BOM (`0xEF 0xBB 0xBF`) stuck before the magic bytes; detect it, report it, mark the file as `corrupted`

## What to Produce

Put everything in `/app/output/`.

### `checkpoint_audit.json`

Array of audit entries, one per file, sorted by step then worker_id:
```json
[
  {
    "filename": "ckpt_step500_worker0.bin",
    "status": "valid",
    "step": 500,
    "worker_id": 0,
    "format_version": 2,
    "timestamp": 1700001000.0,
    "header_crc_valid": true,
    "tensors": [
      {
        "name": "encoder.layer1.weight",
        "shape": [64, 32],
        "dtype": "float32",
        "data_crc_valid": true,
        "has_nan": false,
        "has_inf": false,
        "norm": 15.234
      }
    ],
    "issues": [],
    "missing_tensors": [],
    "duplicate_tensors": [],
    "usable_tensors": 19,
    "total_expected_tensors": 19
  }
]
```

Status values (applied in this priority order):
- `corrupted` — Header CRC fails, or BOM detected
- `truncated` — Hit EOF before reading all tensor data or footer
- `partial` — Structurally readable, but some tensors missing or have CRC failures
- `degraded` — Everything present and CRC-valid, but NaN/Inf detected in some tensors
- `valid` — All good

For version 1 files, `data_crc_valid` should be `null` (there's no CRC to check).

If a file has duplicate tensor names, list them in `duplicate_tensors`, use the last occurrence for calculations, and count only unique names for `usable_tensors`.

### `recovery_plan.json`
```json
{
  "recommended_step": 2500,
  "rollback_reason": "explain why",
  "tensor_sources": [
    {
      "tensor_name": "encoder.layer1.weight",
      "source_worker": 0,
      "source_step": 2500,
      "source_file": "ckpt_step2500_worker0.bin",
      "reason": "valid CRC, no NaN/Inf"
    }
  ],
  "unrecoverable_tensors": [
    {
      "tensor_name": "decoder.layer2.bias.momentum",
      "reason": "Worker 0 has NaN, worker 1 has CRC mismatch"
    }
  ],
  "recovery_actions": ["human-readable list of steps"],
  "training_state": {
    "resume_step": 2501,
    "learning_rate": 0.00016,
    "estimated_loss": 0.832,
    "total_steps_lost": 347
  },
  "divergence_report": {
    "steps_with_divergence": [2000],
    "details": [
      {
        "step": 2000,
        "tensor_name": "decoder.attention.weight",
        "worker0_norm": 111.778,
        "worker1_norm": 89.69,
        "relative_diff": 0.197
      }
    ]
  }
}
```

**How to pick the recovery step**: Go from latest to earliest. Pick the latest step where ALL 12 model tensors (under encoder/decoder/classifier in `expected_tensors.json` — not optimizer states) can be recovered. A tensor is "recoverable" if at least one worker has a clean copy (CRC passes or is null for v1, no NaN/Inf, file isn't truncated or corrupted). When both workers are valid, prefer worker 0 (`direct`); if you have to fall back to the other worker, label it `fallback`.

### `recovered_manifest.json`
```json
{
  "recovery_step": 2500,
  "model_tensors": [
    {
      "name": "encoder.layer1.weight",
      "source_file": "ckpt_step2500_worker0.bin",
      "shape": [64, 32],
      "dtype": "float32",
      "norm": 15.234,
      "recovery_method": "direct"
    }
  ],
  "optimizer_states": [
    {
      "name": "encoder.layer1.weight.momentum",
      "source_file": "ckpt_step2500_worker0.bin",
      "available": true,
      "recovery_method": "direct"
    }
  ],
  "recovery_stats": {
    "total_model_tensors": 12,
    "recovered_model_tensors": 12,
    "total_optimizer_states": 7,
    "recovered_optimizer_states": 6,
    "unrecoverable_optimizer_states": 1,
    "recovery_completeness": 0.947
  }
}
```

`recovery_completeness` = (recovered_model + recovered_optimizer) / (total_model + total_optimizer), to 3 decimal places.

`recovery_method`: `direct` = used preferred worker, `fallback` = used other worker, `zero_init` = nothing usable, reset to zeros (optimizer states only).

### `training_analysis.json`
```json
{
  "total_steps_logged": 2847,
  "crash_step": 2847,
  "loss_trend": "decreasing",
  "anomalies": [
    {
      "step": 2100,
      "type": "gradient_spike",
      "metric": "grad_norm",
      "value": 45.3,
      "baseline": 1.05,
      "severity": "warning"
    }
  ],
  "last_stable_step": 2500,
  "metrics_at_recovery_point": {
    "step": 2500,
    "loss": 0.832,
    "learning_rate": 0.00016,
    "grad_norm": 1.185
  },
  "crash_analysis": {
    "likely_cause": "Gradient explosion starting around step 2800",
    "evidence": ["grad_norm exceeded 100.0 at step 2830", "loss became NaN at step 2845"]
  }
}
```

Anomaly detection:
- `gradient_spike`: grad_norm > 10× the 100-step running average
- `loss_spike`: loss jumps more than 50% above the 100-step average
- `lr_discontinuity`: learning_rate changes by >20% between consecutive steps
- `nan_event`: any metric goes NaN/null

Loss trend: linear regression over the first 2000 steps. Slope < -0.0001 → "decreasing", > 0.0001 → "increasing", otherwise "flat".

`last_stable_step`: latest checkpoint step (multiple of 500) where the 50-step rolling average of grad_norm is under 5.0.

## Technical Notes

1. Everything's little-endian
2. CRC32 via `zlib.crc32()`, don't forget `& 0xFFFFFFFF`
3. Don't crash on truncated files — handle EOF gracefully
4. v1 files: report `data_crc_valid` as `null` in JSON
5. Norms rounded to 3 decimal places; learning rates, losses, etc. to 6
6. 2-space JSON indentation
7. File paths in output: just the filename, no directory
8. Don't use `pickle`, `eval`, or `exec` on checkpoint data
9. Finish within 60 seconds
10. Audit entries sorted by (step, worker_id)
11. L2 norm: `sqrt(sum(x²))`
