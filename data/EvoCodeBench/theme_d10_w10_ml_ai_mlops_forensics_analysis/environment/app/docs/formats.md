# File Format Specifications

## 1. MLCK Checkpoint Format (`.mlck`)

All multi-byte integer and floating-point values are **little-endian**.

### File Layout

```
[Header (56 bytes)]
[Tensor Block 0]
[Tensor Block 1]
...
[Tensor Block N-1]
[Metadata Section]
[Provenance Section]
[Signature Block]      (only if Header.Flags bit 0 is set)
```

### 1.1 Header (56 bytes)

| Offset | Size | Type | Field | Description |
|--------|------|------|-------|-------------|
| 0 | 4 | bytes | Magic | Must be `MLCK` (0x4D 0x4C 0x43 0x4B) |
| 4 | 2 | uint16 | Version | Must be `1` |
| 6 | 2 | uint16 | Flags | Bit 0: signed (has signature block). Bits 1-15: reserved (must be 0) |
| 8 | 4 | uint32 | NumTensors | Number of tensor blocks |
| 12 | 4 | uint32 | NumMetadata | Number of metadata key-value pairs |
| 16 | 8 | uint64 | MetadataOffset | Byte offset of metadata section from file start |
| 24 | 8 | uint64 | ProvenanceOffset | Byte offset of provenance section from file start |
| 32 | 8 | uint64 | SignatureOffset | Byte offset of signature block (0 if unsigned) |
| 40 | 8 | int64 | CreationTimestamp | Unix timestamp (seconds) when checkpoint was created |
| 48 | 8 | uint64 | HeaderChecksum | FNV-1a 64-bit hash of bytes [0..48) |

### 1.2 Tensor Blocks

Tensor blocks start immediately after the header (offset 56). Each tensor block has variable length:

| Size | Type | Field | Description |
|------|------|-------|-------------|
| 2 | uint16 | NameLen | Length of tensor name in bytes |
| NameLen | bytes | Name | UTF-8 tensor name (e.g., `encoder.layer0.weight`) |
| 1 | uint8 | Dtype | Data type enum (see below) |
| 1 | uint8 | NumDims | Number of dimensions (1-8) |
| 4 * NumDims | uint32[] | Shape | Dimension sizes |
| 8 | uint64 | DataSize | Size of raw tensor data in bytes |
| DataSize | bytes | Data | Raw tensor data |
| 32 | bytes | Checksum | SHA-256 hash of the Data bytes |

**Dtype values:**

| Value | Type | Byte size per element |
|-------|------|----------------------|
| 0 | float32 | 4 |
| 1 | float64 | 8 |
| 2 | float16 | 2 |
| 3 | int32 | 4 |
| 4 | int64 | 8 |
| 5 | bfloat16 | 2 |

**Validation**: `DataSize` must equal `product(Shape) * element_byte_size`. If it does not match, the tensor block is malformed.

### 1.3 Metadata Section

Located at `MetadataOffset`. Contains `NumMetadata` key-value pairs:

| Size | Type | Field | Description |
|------|------|-------|-------------|
| 2 | uint16 | KeyLen | Length of key |
| KeyLen | bytes | Key | UTF-8 key string |
| 4 | uint32 | ValueLen | Length of value |
| ValueLen | bytes | Value | UTF-8 value (JSON-encoded) |

Common metadata keys:
- `model_name`: string, the model architecture name
- `dataset`: string, training dataset identifier
- `training_config`: JSON object with hyperparameters
- `notes`: string, free-form notes

### 1.4 Provenance Section

Located at `ProvenanceOffset`. Fixed structure followed by variable-length fields:

| Size | Type | Field | Description |
|------|------|-------|-------------|
| 40 | bytes | GitCommit | ASCII hex string of git commit hash (zero-padded if absent) |
| 32 | bytes | DatasetHash | Raw SHA-256 of the training dataset manifest |
| 32 | bytes | ConfigHash | Raw SHA-256 of the training configuration |
| 8 | int64 | TrainingTimestamp | Unix timestamp when training started |
| 8 | float64 | TrainingDuration | Training duration in seconds |
| 2 | uint16 | FrameworkLen | Length of framework name |
| FrameworkLen | bytes | Framework | UTF-8 framework name (e.g., `PyTorch`, `JAX`) |
| 2 | uint16 | FrameworkVersionLen | Length of framework version string |
| FrameworkVersionLen | bytes | FrameworkVersion | UTF-8 version (e.g., `2.1.0`) |
| 4 | uint32 | Epoch | Training epoch at checkpoint time |
| 8 | uint64 | GlobalStep | Global training step |
| 8 | float64 | LearningRate | Learning rate at checkpoint time |
| 2 | uint16 | ParentHashLen | Length of parent hash string (0 = no parent) |
| ParentHashLen | bytes | ParentHash | ASCII hex SHA-256 of the parent checkpoint file (for lineage) |

### 1.5 Signature Block

Located at `SignatureOffset` (only present if `Flags` bit 0 is set):

| Size | Type | Field | Description |
|------|------|-------|-------------|
| 1 | uint8 | Algorithm | 0 = HMAC-SHA256 |
| 2 | uint16 | SignerIdLen | Length of signer identifier |
| SignerIdLen | bytes | SignerId | UTF-8 signer identifier (used as HMAC key) |
| 2 | uint16 | SignatureLen | Length of signature |
| SignatureLen | bytes | Signature | The signature bytes |

**HMAC-SHA256 computation**: The HMAC is computed over all bytes from offset 0 to `SignatureOffset` (exclusive), using `SignerId` as the HMAC key.

---

## 2. Training Log Shard Format (`.jsonl`)

Each `.jsonl` file contains one JSON object per line. Each object represents a training step event:

```json
{
  "ts": "2024-01-15T10:30:00Z",
  "epoch": 1,
  "step": 1000,
  "loss": 0.5234,
  "lr": 0.001,
  "grad_norm": 1.23,
  "acc": 0.8200,
  "event": "step"
}
```

### Required Fields

| Field | Type | Description |
|-------|------|-------------|
| `ts` | string | ISO 8601 timestamp (UTC, `Z` suffix required) |
| `epoch` | integer | Current training epoch (0-indexed) |
| `step` | integer | Global training step (monotonically increasing within an epoch) |

### Optional Metric Fields

| Field | Type | Description |
|-------|------|-------------|
| `loss` | float | Training loss |
| `lr` | float | Learning rate |
| `grad_norm` | float | Gradient L2 norm |
| `acc` | float | Accuracy metric (0.0 to 1.0) |
| `event` | string | Event type: `step`, `epoch_end`, `checkpoint`, `eval` |

### Shard Semantics

- Multiple shard files may exist in the same evidence directory
- Shards may have overlapping `(epoch, step)` ranges
- Shards are named arbitrarily (any `.jsonl` filename is valid)
- Lines within a single shard are not guaranteed to be in chronological order
- Malformed lines (invalid JSON) should be silently skipped with a count in verbose output

---

## 3. Configuration File Format (`config_*.json`)

Training configuration files follow the naming pattern `config_*.json`:

```json
{
  "model_name": "resnet50",
  "dataset": "imagenet-1k",
  "batch_size": 256,
  "learning_rate": 0.1,
  "lr_schedule": "cosine",
  "weight_decay": 0.0001,
  "epochs": 90,
  "optimizer": "sgd",
  "momentum": 0.9,
  "seed": 42
}
```

These files are used by the anomaly detector to cross-reference declared hyperparameters with observed training behavior.
