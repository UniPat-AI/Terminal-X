**Conflict + Extension**: The binary weight format gets a v3 upgrade with an integrity checksum, and a model health-check command is added.

**Conflict - Format v3:**
The weight binary format adds a CRC32 checksum at the END of the file (after all weights and biases):
```
[existing v2 layout...]
bias        float64[num_outputs]
checksum    uint32 (CRC32 of all preceding bytes)
```

The version field becomes 3. The `loadWeights` function must:
- Still handle v1 and v2 files (no checksum)
- For v3 files: read the trailing uint32 as CRC32, verify it matches the CRC32 of all bytes before it
- If checksum fails, return an error "checksum mismatch"

The `writeWeights` function must:
- When writing version >= 3: compute CRC32 of all written bytes and append it
- When writing version < 3: no checksum (backward compatible)

**Extension - `mlpipe upgrade <model>`:**
Upgrade a model's weight file to the latest format version (v3):
- If already v3: "already at latest version"
- If v1: migrate to v3 (add activation=none + checksum)
- If v2: migrate to v3 (add checksum)
- Create backup as `weights.bin.v2bak` (or v1bak)
- Update model.meta format_version=3

**Extension - `mlpipe verify <model>`:**
Verify model file integrity:
- Check that weights.bin exists and is readable
- For v3: verify CRC32 checksum
- For v1/v2: just verify the file is parseable
- Report: "model '<name>' integrity: OK" or "model '<name>' integrity: FAILED (<reason>)"

**Error cases:**
- `upgrade`/`verify` with nonexistent model: exit 1, "not found"
- `verify` on corrupted file: exit 1, "integrity: FAILED"
