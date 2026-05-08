#!/bin/bash

# Test script for Round 8: stability denominator + stable convergence (conflict round)
# Cumulative: includes all Round 1-7 tests (with R5 assertions modified) + Round 8 additions

PASS=0
FAIL=0
TOTAL=0

check() {
    TOTAL=$((TOTAL + 1))
    local desc="$1"
    local condition="$2"
    if eval "$condition"; then
        PASS=$((PASS + 1))
        echo "PASS: $desc"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $desc"
    fi
}

# Build the tool
cd /app
go build -o repro-verify . 2>/tmp/build_err.txt || true
check "Binary builds successfully" "[ -x /app/repro-verify ]"

# Helper: create a valid MLCK checkpoint file using Python
python3 << 'PYEOF'
import struct
import hashlib
import json
import os

def write_checkpoint(filename, metadata, tensors):
    """Write a valid MLCK checkpoint file."""
    meta_json = json.dumps(metadata).encode('utf-8')

    # Header
    buf = b'MLCK'
    buf += struct.pack('<I', 1)  # version
    buf += struct.pack('<I', len(tensors))  # num_tensors
    buf += struct.pack('<I', len(meta_json))  # metadata_length

    # Metadata
    buf += meta_json

    # Tensors
    dtype_sizes = {0: 4, 1: 8, 2: 4, 3: 8}
    for name, dtype, shape, data in tensors:
        name_bytes = name.encode('utf-8')
        buf += struct.pack('<I', len(name_bytes))
        buf += name_bytes
        buf += struct.pack('B', dtype)
        buf += struct.pack('<I', len(shape))
        for dim in shape:
            buf += struct.pack('<I', dim)
        buf += data

    # Footer: SHA-256 of all preceding
    checksum = hashlib.sha256(buf).digest()
    buf += checksum

    with open(filename, 'wb') as f:
        f.write(buf)

# Create test data directory
os.makedirs('/tmp/testdata', exist_ok=True)

# === Valid checkpoint with 2 float32 tensors ===
import struct as st
t1_data = b''
for i in range(12):  # 3x4 float32
    t1_data += st.pack('<f', float(i) * 0.1)

t2_data = b''
for i in range(6):  # 2x3 float32
    t2_data += st.pack('<f', float(i) * 0.5)

metadata1 = {"name": "test-model-v1", "framework": "pytorch", "seed": 42, "timestamp": "2024-01-15T10:30:00Z"}
write_checkpoint('/tmp/testdata/valid.bin', metadata1, [
    ("layer1.weight", 0, [3, 4], t1_data),
    ("layer2.bias", 0, [2, 3], t2_data),
])

# === Second checkpoint with same tensors but slightly different values (for compare) ===
t1_data_close = b''
for i in range(12):
    t1_data_close += st.pack('<f', float(i) * 0.1 + 1e-8)  # within tolerance

t2_data_close = b''
for i in range(6):
    t2_data_close += st.pack('<f', float(i) * 0.5 + 1e-8)

write_checkpoint('/tmp/testdata/valid_close.bin', metadata1, [
    ("layer1.weight", 0, [3, 4], t1_data_close),
    ("layer2.bias", 0, [2, 3], t2_data_close),
])

# === Checkpoint with different values (should NOT match with default tolerance) ===
t1_data_diff = b''
for i in range(12):
    t1_data_diff += st.pack('<f', float(i) * 0.1 + 0.5)  # far from original

write_checkpoint('/tmp/testdata/valid_diff.bin', metadata1, [
    ("layer1.weight", 0, [3, 4], t1_data_diff),
    ("layer2.bias", 0, [2, 3], t2_data),
])

# === Checkpoint with extra tensor ===
t3_data = b''
for i in range(4):
    t3_data += st.pack('<f', float(i))

write_checkpoint('/tmp/testdata/valid_extra.bin', metadata1, [
    ("layer1.weight", 0, [3, 4], t1_data),
    ("layer2.bias", 0, [2, 3], t2_data),
    ("extra_tensor", 0, [2, 2], t3_data),
])

# === Invalid: bad magic ===
with open('/tmp/testdata/bad_magic.bin', 'wb') as f:
    f.write(b'XXXX' + b'\x00' * 44)

# === Invalid: bad version ===
buf = b'MLCK'
buf += struct.pack('<I', 99)  # bad version
buf += struct.pack('<I', 0)   # 0 tensors
buf += struct.pack('<I', 2)   # metadata length 2
buf += b'{}'
checksum = hashlib.sha256(buf).digest()
buf += checksum
with open('/tmp/testdata/bad_version.bin', 'wb') as f:
    f.write(buf)

# === Invalid: truncated file ===
with open('/tmp/testdata/truncated.bin', 'wb') as f:
    f.write(b'MLCK\x01\x00\x00\x00')  # only 8 bytes

# === Invalid: checksum mismatch ===
with open('/tmp/testdata/valid.bin', 'rb') as f:
    data = f.read()
bad_checksum = data[:-32] + b'\x00' * 32
with open('/tmp/testdata/bad_checksum.bin', 'wb') as f:
    f.write(bad_checksum)

# === Float64 tensor checkpoint ===
t_f64 = b''
for i in range(6):
    t_f64 += st.pack('<d', float(i) * 1.5)  # 2x3 float64

write_checkpoint('/tmp/testdata/valid_f64.bin',
    {"name": "f64-model", "framework": "jax", "seed": 123, "timestamp": "2024-03-01T00:00:00Z"},
    [("dense.weight", 1, [2, 3], t_f64)])

# === Int32 tensor checkpoint ===
t_i32 = b''
for i in range(4):
    t_i32 += st.pack('<i', i * 10)  # shape [4]

write_checkpoint('/tmp/testdata/valid_i32.bin',
    {"name": "int-model", "framework": "custom", "seed": 0, "timestamp": "2024-02-01T00:00:00Z"},
    [("indices", 2, [4], t_i32)])

print("Test data created successfully")
PYEOF

# ============ REGRESSION: verify-checkpoint ============

# Test valid checkpoint
OUTPUT=$(/app/repro-verify verify-checkpoint /tmp/testdata/valid.bin)
EXIT_CODE=$?
check "verify-checkpoint valid file exits 0" "[ $EXIT_CODE -eq 0 ]"
check "verify-checkpoint valid file reports valid=true" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==True\""
check "verify-checkpoint reports format_version=1" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['format_version']==1\""
check "verify-checkpoint reports num_tensors=2" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['num_tensors']==2\""
check "verify-checkpoint reports correct metadata name" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['metadata']['name']=='test-model-v1'\""
check "verify-checkpoint reports correct metadata seed" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['metadata']['seed']==42\""
check "verify-checkpoint has tensor list with correct names" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); names=[t['name'] for t in d['tensors']]; assert 'layer1.weight' in names and 'layer2.bias' in names\""
check "verify-checkpoint tensor has correct shape" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); t=[x for x in d['tensors'] if x['name']=='layer1.weight'][0]; assert t['shape']==[3,4]\""
check "verify-checkpoint tensor has correct dtype" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); t=[x for x in d['tensors'] if x['name']=='layer1.weight'][0]; assert t['dtype']=='float32'\""
check "verify-checkpoint has file_checksum" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert len(d['file_checksum'])==64\""
check "verify-checkpoint tensor has checksum (64 hex chars)" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert len(d['tensors'][0]['checksum'])==64\""

# Test float64 checkpoint
OUTPUT=$(/app/repro-verify verify-checkpoint /tmp/testdata/valid_f64.bin)
check "verify-checkpoint float64 reports valid" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==True\""
check "verify-checkpoint float64 correct dtype" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['dtype']=='float64'\""
check "verify-checkpoint float64 correct shape" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['shape']==[2,3]\""

# Test int32 checkpoint
OUTPUT=$(/app/repro-verify verify-checkpoint /tmp/testdata/valid_i32.bin)
check "verify-checkpoint int32 reports valid" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==True\""
check "verify-checkpoint int32 correct dtype" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['dtype']=='int32'\""

# Test invalid: bad magic
OUTPUT=$(/app/repro-verify verify-checkpoint /tmp/testdata/bad_magic.bin 2>/dev/null)
EXIT_CODE=$?
check "verify-checkpoint bad magic exits 1" "[ $EXIT_CODE -eq 1 ]"
check "verify-checkpoint bad magic reports valid=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==False\""
check "verify-checkpoint bad magic has error message" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert len(d['error'])>0\""

# Test invalid: bad version
OUTPUT=$(/app/repro-verify verify-checkpoint /tmp/testdata/bad_version.bin 2>/dev/null)
EXIT_CODE=$?
check "verify-checkpoint bad version exits 1" "[ $EXIT_CODE -eq 1 ]"
check "verify-checkpoint bad version reports valid=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==False\""

# Test invalid: truncated
OUTPUT=$(/app/repro-verify verify-checkpoint /tmp/testdata/truncated.bin 2>/dev/null)
EXIT_CODE=$?
check "verify-checkpoint truncated exits 1" "[ $EXIT_CODE -eq 1 ]"
check "verify-checkpoint truncated reports valid=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==False\""

# Test invalid: checksum mismatch
OUTPUT=$(/app/repro-verify verify-checkpoint /tmp/testdata/bad_checksum.bin 2>/dev/null)
EXIT_CODE=$?
check "verify-checkpoint checksum mismatch exits 1" "[ $EXIT_CODE -eq 1 ]"
check "verify-checkpoint checksum mismatch valid=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==False\""
check "verify-checkpoint checksum mismatch has error" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert len(d['error'])>0\""

# ============ REGRESSION: compare-outputs ============

# Same file should match
OUTPUT=$(/app/repro-verify compare-outputs /tmp/testdata/valid.bin /tmp/testdata/valid.bin)
EXIT_CODE=$?
check "compare-outputs same file exits 0" "[ $EXIT_CODE -eq 0 ]"
check "compare-outputs same file match=true" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['match']==True\""
check "compare-outputs same file max_abs_diff=0" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert all(t['max_abs_diff']==0 for t in d['tensor_results'])\""

# Close values within tolerance
OUTPUT=$(/app/repro-verify compare-outputs /tmp/testdata/valid.bin /tmp/testdata/valid_close.bin)
EXIT_CODE=$?
check "compare-outputs close values exits 0" "[ $EXIT_CODE -eq 0 ]"
check "compare-outputs close values match=true" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['match']==True\""

# Different values should not match
OUTPUT=$(/app/repro-verify compare-outputs /tmp/testdata/valid.bin /tmp/testdata/valid_diff.bin 2>/dev/null)
EXIT_CODE=$?
check "compare-outputs diff values exits 1" "[ $EXIT_CODE -eq 1 ]"
check "compare-outputs diff values match=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['match']==False\""
check "compare-outputs diff values has num_mismatches>0" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert any(t['num_mismatches']>0 for t in d['tensor_results'])\""

# Extra tensor should cause mismatch
OUTPUT=$(/app/repro-verify compare-outputs /tmp/testdata/valid.bin /tmp/testdata/valid_extra.bin 2>/dev/null)
EXIT_CODE=$?
check "compare-outputs extra tensor exits 1" "[ $EXIT_CODE -eq 1 ]"
check "compare-outputs extra tensor match=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['match']==False\""
check "compare-outputs reports missing_in_file1" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'extra_tensor' in d['missing_in_file1']\""

# Test mode flag
check "compare-outputs reports mode field" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'mode' in d\""

# Test relaxed mode with diff values
OUTPUT=$(/app/repro-verify compare-outputs /tmp/testdata/valid.bin /tmp/testdata/valid_diff.bin --mode relaxed 2>/dev/null)
check "compare-outputs relaxed mode has mode=relaxed" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['mode']=='relaxed'\""

# Test custom tolerance
OUTPUT=$(/app/repro-verify compare-outputs /tmp/testdata/valid.bin /tmp/testdata/valid_diff.bin --atol 1.0 --rtol 1.0 2>/dev/null)
check "compare-outputs with large tolerance reports atol" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['atol']==1.0\""

# ============ REGRESSION: validate-manifest ============

# Create valid manifest (section-header style)
cat > /tmp/testdata/valid_manifest.toml << 'TOMLEOF'
[experiment]
name = "resnet50-training"
timestamp = "2024-01-15T10:30:00Z"

[environment]
python_version = "3.10.12"
seed = 42
deterministic = true
gpu_id = "0"
cuda_version = "11.8"

[[dependencies]]
name = "torch"
version = "2.1.0"

[[dependencies]]
name = "numpy"
version = "1.24.0"

[outputs]
checkpoint_path = "/models/resnet50_epoch10.pt"

[outputs.metrics]
accuracy = 0.956
loss = 0.123

[git]
commit = "abc123def456"
branch = "main"
TOMLEOF

OUTPUT=$(/app/repro-verify validate-manifest /tmp/testdata/valid_manifest.toml)
EXIT_CODE=$?
check "validate-manifest valid exits 0" "[ $EXIT_CODE -eq 0 ]"
check "validate-manifest valid reports valid=true" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==True\""

# Create manifest missing required fields
cat > /tmp/testdata/invalid_manifest.toml << 'TOMLEOF'
[experiment]
timestamp = "not-a-timestamp"

[environment]
python_version = "3.10.12"
TOMLEOF

OUTPUT=$(/app/repro-verify validate-manifest /tmp/testdata/invalid_manifest.toml 2>/dev/null)
EXIT_CODE=$?
check "validate-manifest invalid exits 1" "[ $EXIT_CODE -eq 1 ]"
check "validate-manifest invalid reports valid=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==False\""
check "validate-manifest reports missing experiment.name" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert any('experiment.name' in e for e in d['errors'])\""
check "validate-manifest reports invalid timestamp" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert any('timestamp' in e.lower() for e in d['errors'])\""

# Create manifest with optional fields missing (should generate warnings)
cat > /tmp/testdata/minimal_manifest.toml << 'TOMLEOF'
[experiment]
name = "test-experiment"
timestamp = "2024-06-01T00:00:00Z"

[environment]
python_version = "3.11.0"
seed = 0
deterministic = false

[[dependencies]]
name = "scikit-learn"
version = "1.3.0"

[outputs]
checkpoint_path = "/tmp/model.pkl"

[outputs.metrics]
f1_score = 0.89
TOMLEOF

OUTPUT=$(/app/repro-verify validate-manifest /tmp/testdata/minimal_manifest.toml)
EXIT_CODE=$?
check "validate-manifest minimal valid exits 0" "[ $EXIT_CODE -eq 0 ]"
check "validate-manifest minimal has warnings" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert len(d.get('warnings', [])) > 0\""
check "validate-manifest warns about gpu_id" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert any('gpu_id' in w for w in d.get('warnings', []))\""

# ============ REGRESSION: audit-lineage ============

# Create valid lineage
cat > /tmp/testdata/valid_lineage.json << 'JSONEOF'
{
  "experiments": [
    {"id": "exp-001", "name": "base-training", "parents": [], "checkpoint_hash": "aabbccdd", "timestamp": "2024-01-10T08:00:00Z"},
    {"id": "exp-002", "name": "fine-tune-v1", "parents": ["exp-001"], "checkpoint_hash": "eeff0011", "timestamp": "2024-01-12T14:00:00Z"},
    {"id": "exp-003", "name": "fine-tune-v2", "parents": ["exp-001"], "checkpoint_hash": "22334455", "timestamp": "2024-01-13T09:00:00Z"},
    {"id": "exp-004", "name": "ensemble", "parents": ["exp-002", "exp-003"], "checkpoint_hash": "66778899", "timestamp": "2024-01-15T16:00:00Z"}
  ]
}
JSONEOF

OUTPUT=$(/app/repro-verify audit-lineage /tmp/testdata/valid_lineage.json)
EXIT_CODE=$?
check "audit-lineage valid exits 0" "[ $EXIT_CODE -eq 0 ]"
check "audit-lineage valid reports valid=true" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==True\""
check "audit-lineage reports num_experiments=4" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['num_experiments']==4\""
check "audit-lineage reports num_roots=1" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['num_roots']==1\""
check "audit-lineage reports num_leaves=1" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['num_leaves']==1\""
check "audit-lineage reports max_depth=3" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['max_depth']==3\""
check "audit-lineage has topological_order" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert len(d['topological_order'])==4\""
check "audit-lineage topo order has root first" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['topological_order'][0]=='exp-001'\""
check "audit-lineage topo order has leaf last" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['topological_order'][-1]=='exp-004'\""

# Create lineage with cycle
cat > /tmp/testdata/cycle_lineage.json << 'JSONEOF'
{
  "experiments": [
    {"id": "exp-A", "name": "a", "parents": ["exp-C"], "checkpoint_hash": "h1", "timestamp": "2024-01-01T00:00:00Z"},
    {"id": "exp-B", "name": "b", "parents": ["exp-A"], "checkpoint_hash": "h2", "timestamp": "2024-01-02T00:00:00Z"},
    {"id": "exp-C", "name": "c", "parents": ["exp-B"], "checkpoint_hash": "h3", "timestamp": "2024-01-03T00:00:00Z"}
  ]
}
JSONEOF

OUTPUT=$(/app/repro-verify audit-lineage /tmp/testdata/cycle_lineage.json 2>/dev/null)
EXIT_CODE=$?
check "audit-lineage cycle exits 1" "[ $EXIT_CODE -eq 1 ]"
check "audit-lineage cycle reports valid=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==False\""
check "audit-lineage cycle mentions cycle" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert any('cycle' in e.lower() for e in d['errors'])\""

# Create lineage with timestamp violation
cat > /tmp/testdata/timestamp_lineage.json << 'JSONEOF'
{
  "experiments": [
    {"id": "exp-X", "name": "parent", "parents": [], "checkpoint_hash": "hx", "timestamp": "2024-06-15T00:00:00Z"},
    {"id": "exp-Y", "name": "child", "parents": ["exp-X"], "checkpoint_hash": "hy", "timestamp": "2024-01-01T00:00:00Z"}
  ]
}
JSONEOF

OUTPUT=$(/app/repro-verify audit-lineage /tmp/testdata/timestamp_lineage.json 2>/dev/null)
EXIT_CODE=$?
check "audit-lineage timestamp violation exits 1" "[ $EXIT_CODE -eq 1 ]"
check "audit-lineage timestamp violation valid=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==False\""
check "audit-lineage timestamp violation mentions timestamp" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert any('timestamp' in e.lower() for e in d['errors'])\""

# Create lineage with duplicate IDs
cat > /tmp/testdata/dup_lineage.json << 'JSONEOF'
{
  "experiments": [
    {"id": "exp-001", "name": "first", "parents": [], "checkpoint_hash": "h1", "timestamp": "2024-01-01T00:00:00Z"},
    {"id": "exp-001", "name": "duplicate", "parents": [], "checkpoint_hash": "h2", "timestamp": "2024-01-02T00:00:00Z"}
  ]
}
JSONEOF

OUTPUT=$(/app/repro-verify audit-lineage /tmp/testdata/dup_lineage.json 2>/dev/null)
EXIT_CODE=$?
check "audit-lineage duplicate ID exits 1" "[ $EXIT_CODE -eq 1 ]"
check "audit-lineage duplicate ID valid=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==False\""

# Create lineage with unresolved parent
cat > /tmp/testdata/unresolved_lineage.json << 'JSONEOF'
{
  "experiments": [
    {"id": "exp-001", "name": "orphan-child", "parents": ["nonexistent"], "checkpoint_hash": "h1", "timestamp": "2024-01-01T00:00:00Z"}
  ]
}
JSONEOF

OUTPUT=$(/app/repro-verify audit-lineage /tmp/testdata/unresolved_lineage.json 2>/dev/null)
EXIT_CODE=$?
check "audit-lineage unresolved parent exits 1" "[ $EXIT_CODE -eq 1 ]"
check "audit-lineage unresolved parent valid=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==False\""

# ============ REGRESSION: generate-report ============

# Generate report with valid manifest + valid checkpoint
OUTPUT=$(/app/repro-verify generate-report /tmp/testdata/valid_manifest.toml --checkpoint /tmp/testdata/valid.bin --lineage /tmp/testdata/valid_lineage.json)
EXIT_CODE=$?
check "generate-report all valid exits 0" "[ $EXIT_CODE -eq 0 ]"
check "generate-report has report_version" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['report_version']=='1.0'\""
check "generate-report has timestamp" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'timestamp' in d\""
check "generate-report manifest valid" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['manifest']['valid']==True\""
check "generate-report checkpoint valid" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['checkpoint']['valid']==True\""
check "generate-report lineage valid" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['lineage']['valid']==True\""
check "generate-report overall_reproducible=true" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['overall_reproducible']==True\""
check "generate-report issues empty" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert len(d['issues'])==0\""

# Generate report with comparison that fails
OUTPUT=$(/app/repro-verify generate-report /tmp/testdata/valid_manifest.toml --checkpoint /tmp/testdata/valid.bin --compare /tmp/testdata/valid_diff.bin 2>/dev/null)
EXIT_CODE=$?
check "generate-report comparison fail exits 1" "[ $EXIT_CODE -eq 1 ]"
check "generate-report comparison fail overall_reproducible=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['overall_reproducible']==False\""
check "generate-report comparison fail has issues" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert len(d['issues'])>0\""

# Generate report with invalid manifest
OUTPUT=$(/app/repro-verify generate-report /tmp/testdata/invalid_manifest.toml 2>/dev/null)
EXIT_CODE=$?
check "generate-report invalid manifest exits 1" "[ $EXIT_CODE -eq 1 ]"
check "generate-report invalid manifest overall=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['overall_reproducible']==False\""

# ============ REGRESSION: merge-checkpoints ============

# Create additional test data for merge
python3 << 'PYEOF2'
import struct
import hashlib
import json
import os

def write_checkpoint(filename, metadata, tensors):
    meta_json = json.dumps(metadata).encode('utf-8')
    buf = b'MLCK'
    buf += struct.pack('<I', 1)
    buf += struct.pack('<I', len(tensors))
    buf += struct.pack('<I', len(meta_json))
    buf += meta_json
    for name, dtype, shape, data in tensors:
        name_bytes = name.encode('utf-8')
        buf += struct.pack('<I', len(name_bytes))
        buf += name_bytes
        buf += struct.pack('B', dtype)
        buf += struct.pack('<I', len(shape))
        for dim in shape:
            buf += struct.pack('<I', dim)
        buf += data
    checksum = hashlib.sha256(buf).digest()
    buf += checksum
    with open(filename, 'wb') as f:
        f.write(buf)

# Merge test: file_a has tensor "alpha" (float32, 2x2) and "beta" (float32, 3)
alpha_a = b''
for v in [1.0, 2.0, 3.0, 4.0]:
    alpha_a += struct.pack('<f', v)
beta_a = b''
for v in [10.0, 20.0, 30.0]:
    beta_a += struct.pack('<f', v)
write_checkpoint('/tmp/testdata/merge_a.bin',
    {"name": "model-a", "framework": "pytorch"},
    [("alpha", 0, [2, 2], alpha_a), ("beta", 0, [3], beta_a)])

# file_b has tensor "alpha" (float32, 2x2) different values, and "gamma" (float64, 2)
alpha_b = b''
for v in [5.0, 6.0, 7.0, 8.0]:
    alpha_b += struct.pack('<f', v)
gamma_b = b''
for v in [100.0, 200.0]:
    gamma_b += struct.pack('<d', v)
write_checkpoint('/tmp/testdata/merge_b.bin',
    {"name": "model-b", "framework": "jax", "extra": "field"},
    [("alpha", 0, [2, 2], alpha_b), ("gamma", 1, [2], gamma_b)])

# file_c has tensor "alpha" (float64, 2x2) for dtype promotion test
alpha_c = b''
for v in [9.0, 12.0, 15.0, 18.0]:
    alpha_c += struct.pack('<d', v)
write_checkpoint('/tmp/testdata/merge_c.bin',
    {"name": "model-c"},
    [("alpha", 1, [2, 2], alpha_c)])

# Drift test: 4 snapshots of same tensor with decreasing changes (converging)
snapshots = []
base_vals = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0]
changes = [0.5, 0.2, 0.05]  # decreasing = converging
current = list(base_vals)
for i in range(4):
    t_data = b''
    for v in current:
        t_data += struct.pack('<f', v)
    write_checkpoint(f'/tmp/testdata/drift_{i}.bin',
        {"name": f"epoch-{i}", "seed": 42},
        [("weights", 0, [2, 3], t_data)])
    if i < 3:
        current = [v + changes[i] for v in current]

# Drift test: diverging tensor (increasing changes)
div_base = [1.0, 2.0]
div_changes = [0.01, 0.05, 0.2]
div_current = list(div_base)
for i in range(4):
    t_data = b''
    for v in div_current:
        t_data += struct.pack('<f', v)
    # Also include a second tensor "bias" that converges
    b_data = b''
    b_vals = [10.0 + i * (0.5 / (i + 1)), 20.0 + i * (0.3 / (i + 1))]
    for v in b_vals:
        b_data += struct.pack('<f', v)
    write_checkpoint(f'/tmp/testdata/drift_mix_{i}.bin',
        {"name": f"mix-epoch-{i}"},
        [("diverging_w", 0, [2], t_data), ("converging_b", 0, [2], b_data)])
    if i < 3:
        div_current = [v + div_changes[i] for v in div_current]

print("Merge and drift test data created")
PYEOF2

# Test merge with --conflict first (default)
OUTPUT=$(/app/repro-verify merge-checkpoints /tmp/testdata/merged_first.bin /tmp/testdata/merge_a.bin /tmp/testdata/merge_b.bin 2>/dev/null)
EXIT_CODE=$?
check "merge-checkpoints first exits 0" "[ $EXIT_CODE -eq 0 ]"
check "merge first reports num_input_files=2" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['num_input_files']==2\""
check "merge first reports total_tensors=3" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['total_tensors']==3\""
check "merge first reports conflicts_resolved=1" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['conflicts_resolved']==1\""
check "merge first conflict_strategy=first" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['conflict_strategy']=='first'\""

# Verify the output file is a valid MLCK
OUTPUT2=$(/app/repro-verify verify-checkpoint /tmp/testdata/merged_first.bin)
check "merge first output is valid MLCK" "echo '$OUTPUT2' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==True\""
check "merge first output has 3 tensors" "echo '$OUTPUT2' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['num_tensors']==3\""
check "merge first keeps alpha from first file" "echo '$OUTPUT2' | python3 -c \"
import sys,json,struct,hashlib
d=json.load(sys.stdin)
alpha=[t for t in d['tensors'] if t['name']=='alpha'][0]
expected_data=b''
for v in [1.0,2.0,3.0,4.0]:
    expected_data+=struct.pack('<f',v)
expected_hash=hashlib.sha256(expected_data).hexdigest()
assert alpha['checksum']==expected_hash, f'{alpha[\"checksum\"]} != {expected_hash}'
\""

# Test merge with --conflict last
OUTPUT=$(/app/repro-verify merge-checkpoints /tmp/testdata/merged_last.bin /tmp/testdata/merge_a.bin /tmp/testdata/merge_b.bin --conflict last 2>/dev/null)
EXIT_CODE=$?
check "merge-checkpoints last exits 0" "[ $EXIT_CODE -eq 0 ]"
check "merge last conflict_strategy=last" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['conflict_strategy']=='last'\""
OUTPUT2=$(/app/repro-verify verify-checkpoint /tmp/testdata/merged_last.bin)
check "merge last keeps alpha from last file" "echo '$OUTPUT2' | python3 -c \"
import sys,json,struct,hashlib
d=json.load(sys.stdin)
alpha=[t for t in d['tensors'] if t['name']=='alpha'][0]
expected_data=b''
for v in [5.0,6.0,7.0,8.0]:
    expected_data+=struct.pack('<f',v)
expected_hash=hashlib.sha256(expected_data).hexdigest()
assert alpha['checksum']==expected_hash
\""

# Test merge with --conflict average (same dtype)
OUTPUT=$(/app/repro-verify merge-checkpoints /tmp/testdata/merged_avg.bin /tmp/testdata/merge_a.bin /tmp/testdata/merge_b.bin --conflict average 2>/dev/null)
EXIT_CODE=$?
check "merge-checkpoints average exits 0" "[ $EXIT_CODE -eq 0 ]"
check "merge average conflict_strategy=average" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['conflict_strategy']=='average'\""
OUTPUT2=$(/app/repro-verify verify-checkpoint /tmp/testdata/merged_avg.bin)
check "merge average alpha is averaged" "echo '$OUTPUT2' | python3 -c \"
import sys,json,struct,hashlib
d=json.load(sys.stdin)
alpha=[t for t in d['tensors'] if t['name']=='alpha'][0]
expected_data=b''
for v in [3.0,4.0,5.0,6.0]:
    expected_data+=struct.pack('<f',v)
expected_hash=hashlib.sha256(expected_data).hexdigest()
assert alpha['checksum']==expected_hash, f'avg checksum mismatch: {alpha[\"checksum\"]} != {expected_hash}'
\""

# Test merge with dtype promotion (float32 + float64 -> float64)
OUTPUT=$(/app/repro-verify merge-checkpoints /tmp/testdata/merged_promo.bin /tmp/testdata/merge_a.bin /tmp/testdata/merge_c.bin --conflict average 2>/dev/null)
EXIT_CODE=$?
check "merge dtype promotion exits 0" "[ $EXIT_CODE -eq 0 ]"
OUTPUT2=$(/app/repro-verify verify-checkpoint /tmp/testdata/merged_promo.bin)
check "merge dtype promotion alpha is float64" "echo '$OUTPUT2' | python3 -c \"import sys,json; d=json.load(sys.stdin); alpha=[t for t in d['tensors'] if t['name']=='alpha'][0]; assert alpha['dtype']=='float64', f'got {alpha[\"dtype\"]}'\""

# Test tensor source info
OUTPUT=$(/app/repro-verify merge-checkpoints /tmp/testdata/merged_src.bin /tmp/testdata/merge_a.bin /tmp/testdata/merge_b.bin 2>/dev/null)
check "merge tensor_sources has alpha with 2 sources" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); alpha=[t for t in d['tensor_sources'] if t['name']=='alpha'][0]; assert len(alpha['sources'])==2\""
check "merge tensor_sources gamma unique" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); gamma=[t for t in d['tensor_sources'] if t['name']=='gamma'][0]; assert gamma['resolution']=='unique'\""

# ============ REGRESSION: drift-analysis ============

# Test basic drift analysis (converging)
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/drift_0.bin /tmp/testdata/drift_1.bin /tmp/testdata/drift_2.bin /tmp/testdata/drift_3.bin 2>/dev/null)
EXIT_CODE=$?
check "drift-analysis exits 0" "[ $EXIT_CODE -eq 0 ]"
check "drift num_snapshots=4" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['num_snapshots']==4\""
check "drift num_analyzed_tensors=1" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['num_analyzed_tensors']==1\""
check "drift has step_changes with 3 entries" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert len(d['tensors'][0]['step_changes'])==3\""
check "drift step_changes decreasing" "echo '$OUTPUT' | python3 -c \"
import sys,json
d=json.load(sys.stdin)
sc=d['tensors'][0]['step_changes']
assert sc[0]>sc[1]>sc[2], f'not decreasing: {sc}'
\""
check "drift convergence=converging" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['convergence']=='converging'\""
check "drift stability_score>0" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['stability_score']>0\""
check "drift overall_convergence=converging" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['overall_convergence']=='converging'\""

# Test drift with 2 files (minimum)
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/drift_0.bin /tmp/testdata/drift_1.bin 2>/dev/null)
check "drift 2-file has 1 step_change" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert len(d['tensors'][0]['step_changes'])==1\""
check "drift 2-file convergence=converging" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['convergence']=='converging'\""

# Test drift with skipped tensors (tensor not in all files)
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/merge_a.bin /tmp/testdata/merge_b.bin 2>/dev/null)
check "drift skipped_tensors has entries" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert len(d['skipped_tensors'])>0\""
check "drift analyzed only common tensors" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['num_analyzed_tensors']==1\""

# Test mean_change computation
check "drift mean_change is positive" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
if d['num_analyzed_tensors']>0:
    assert d['tensors'][0]['mean_change']>=0
\""

# ============ ROUND 2: TOML dotted keys ============

# Create manifest using dotted keys at root level (no section headers)
cat > /tmp/testdata/dotted_manifest.toml << 'TOMLEOF'
experiment.name = "dotted-key-experiment"
experiment.timestamp = "2024-03-01T12:00:00Z"
environment.python_version = "3.11.5"
environment.seed = 99
environment.deterministic = true
environment.gpu_id = "1"
environment.cuda_version = "12.0"
outputs.checkpoint_path = "/models/dotted.pt"
git.commit = "deadbeef"
git.branch = "feature"

[[dependencies]]
name = "torch"
version = "2.2.0"

[outputs.metrics]
accuracy = 0.97
TOMLEOF

OUTPUT=$(/app/repro-verify validate-manifest /tmp/testdata/dotted_manifest.toml)
EXIT_CODE=$?
check "validate-manifest dotted keys exits 0" "[ $EXIT_CODE -eq 0 ]"
check "validate-manifest dotted keys valid=true" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==True\""
check "validate-manifest dotted keys no warnings about gpu_id" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert not any('gpu_id' in w for w in (d.get('warnings') or []))\""

# Create manifest mixing dotted keys and section headers
cat > /tmp/testdata/mixed_manifest.toml << 'TOMLEOF'
experiment.name = "mixed-style"
experiment.timestamp = "2024-05-01T08:00:00Z"
outputs.checkpoint_path = "/models/mixed.pt"

[environment]
python_version = "3.10.0"
seed = 42
deterministic = false

[[dependencies]]
name = "numpy"
version = "1.25.0"

[outputs.metrics]
loss = 0.05

[git]
commit = "abc123"
branch = "main"
TOMLEOF

OUTPUT=$(/app/repro-verify validate-manifest /tmp/testdata/mixed_manifest.toml)
EXIT_CODE=$?
check "validate-manifest mixed keys exits 0" "[ $EXIT_CODE -eq 0 ]"
check "validate-manifest mixed keys valid=true" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==True\""

# Dotted key manifest missing experiment.name should still catch the error
cat > /tmp/testdata/dotted_invalid.toml << 'TOMLEOF'
experiment.timestamp = "2024-03-01T12:00:00Z"
environment.python_version = "3.11.5"
environment.seed = 0
environment.deterministic = true
outputs.checkpoint_path = "/models/x.pt"

[[dependencies]]
name = "torch"
version = "2.0.0"

[outputs.metrics]
acc = 0.5
TOMLEOF

OUTPUT=$(/app/repro-verify validate-manifest /tmp/testdata/dotted_invalid.toml 2>/dev/null)
EXIT_CODE=$?
check "validate-manifest dotted missing name exits 1" "[ $EXIT_CODE -eq 1 ]"
check "validate-manifest dotted missing name valid=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==False\""
check "validate-manifest dotted missing name error mentions experiment.name" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert any('experiment.name' in e for e in d['errors'])\""

# ============ ROUND 2: TOML inline comments ============

cat > /tmp/testdata/commented_manifest.toml << 'TOMLEOF'
[experiment]
name = "commented-experiment" # this is the experiment name
timestamp = "2024-07-15T09:00:00Z" # ISO 8601

[environment]
python_version = "3.12.0" # latest python
seed = 7 # lucky number
deterministic = true # for reproducibility
gpu_id = "2" # second GPU
cuda_version = "12.1" # latest CUDA

[[dependencies]]
name = "torch" # deep learning framework
version = "2.3.0"

[outputs]
checkpoint_path = "/models/commented.pt" # output path

[outputs.metrics]
accuracy = 0.99 # very good

[git]
commit = "feedface" # hex
branch = "develop" # dev branch
TOMLEOF

OUTPUT=$(/app/repro-verify validate-manifest /tmp/testdata/commented_manifest.toml)
EXIT_CODE=$?
check "validate-manifest inline comments exits 0" "[ $EXIT_CODE -eq 0 ]"
check "validate-manifest inline comments valid=true" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==True\""

# Verify inline comments don't corrupt values - use generate-report which also parses TOML
OUTPUT=$(/app/repro-verify generate-report /tmp/testdata/commented_manifest.toml --checkpoint /tmp/testdata/valid.bin)
EXIT_CODE=$?
check "generate-report with commented manifest exits 0" "[ $EXIT_CODE -eq 0 ]"
check "generate-report with commented manifest is valid" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['manifest']['valid']==True\""

# Dotted keys + inline comments combined
cat > /tmp/testdata/dotted_commented.toml << 'TOMLEOF'
experiment.name = "combined-test" # dotted + comment
experiment.timestamp = "2024-08-01T00:00:00Z" # timestamp
environment.python_version = "3.10.0" # python
environment.seed = 1 # seed val
environment.deterministic = true # yes
outputs.checkpoint_path = "/models/combo.pt" # path
git.commit = "1234abcd" # short hash
git.branch = "release" # release branch

[[dependencies]]
name = "jax"
version = "0.4.0"

[outputs.metrics]
rmse = 0.02
TOMLEOF

OUTPUT=$(/app/repro-verify validate-manifest /tmp/testdata/dotted_commented.toml)
EXIT_CODE=$?
check "validate-manifest dotted+comments exits 0" "[ $EXIT_CODE -eq 0 ]"
check "validate-manifest dotted+comments valid=true" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==True\""

# ============ ROUND 2: JSON error output consistency ============

# Test: no subcommand produces JSON error on stdout
OUTPUT=$(/app/repro-verify 2>/dev/null)
EXIT_CODE=$?
check "no subcommand exits 1" "[ $EXIT_CODE -eq 1 ]"
check "no subcommand outputs JSON error on stdout" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'error' in d and len(d['error'])>0\""

# Test: unknown subcommand produces JSON error on stdout
OUTPUT=$(/app/repro-verify nonexistent-command 2>/dev/null)
EXIT_CODE=$?
check "unknown subcommand exits 1" "[ $EXIT_CODE -eq 1 ]"
check "unknown subcommand outputs JSON error on stdout" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'error' in d and len(d['error'])>0\""

# Test: compare-outputs with non-existent file produces JSON error
OUTPUT=$(/app/repro-verify compare-outputs /tmp/testdata/nonexistent.bin /tmp/testdata/valid.bin 2>/dev/null)
EXIT_CODE=$?
check "compare-outputs bad file exits 1" "[ $EXIT_CODE -eq 1 ]"
check "compare-outputs bad file outputs JSON error" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'error' in d and len(d['error'])>0\""

# Test: merge-checkpoints with non-existent file produces JSON error
OUTPUT=$(/app/repro-verify merge-checkpoints /tmp/testdata/out.bin /tmp/testdata/nonexistent.bin /tmp/testdata/valid.bin 2>/dev/null)
EXIT_CODE=$?
check "merge-checkpoints bad file exits 1" "[ $EXIT_CODE -eq 1 ]"
check "merge-checkpoints bad file outputs JSON error" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'error' in d and len(d['error'])>0\""

# Test: drift-analysis with non-existent file produces JSON error
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/nonexistent.bin /tmp/testdata/valid.bin 2>/dev/null)
EXIT_CODE=$?
check "drift-analysis bad file exits 1" "[ $EXIT_CODE -eq 1 ]"
check "drift-analysis bad file outputs JSON error" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'error' in d and len(d['error'])>0\""

# Test: compare-outputs with no args produces JSON error
OUTPUT=$(/app/repro-verify compare-outputs 2>/dev/null)
EXIT_CODE=$?
check "compare-outputs no args exits 1" "[ $EXIT_CODE -eq 1 ]"
check "compare-outputs no args outputs JSON error" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'error' in d and len(d['error'])>0\""

# Test: merge-checkpoints with no args produces JSON error
OUTPUT=$(/app/repro-verify merge-checkpoints 2>/dev/null)
EXIT_CODE=$?
check "merge-checkpoints no args exits 1" "[ $EXIT_CODE -eq 1 ]"
check "merge-checkpoints no args outputs JSON error" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'error' in d and len(d['error'])>0\""

# ============ ROUND 3: generate-report comparison missing tensors ============

# generate-report should detect missing tensors in comparison
# valid.bin has: layer1.weight, layer2.bias
# valid_extra.bin has: layer1.weight, layer2.bias, extra_tensor
OUTPUT=$(/app/repro-verify generate-report /tmp/testdata/valid_manifest.toml --checkpoint /tmp/testdata/valid.bin --compare /tmp/testdata/valid_extra.bin 2>/dev/null)
EXIT_CODE=$?
check "generate-report missing tensor exits 1" "[ $EXIT_CODE -eq 1 ]"
check "generate-report missing tensor match=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['comparison']['match']==False\""
check "generate-report missing tensor summary mentions missing" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'missing' in d['comparison']['summary'].lower()\""
check "generate-report missing tensor overall_reproducible=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['overall_reproducible']==False\""
check "generate-report missing tensor has issues" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert len(d['issues'])>0\""

# Regression: generate-report with matching tensors should still pass
OUTPUT=$(/app/repro-verify generate-report /tmp/testdata/valid_manifest.toml --checkpoint /tmp/testdata/valid.bin --compare /tmp/testdata/valid_close.bin)
EXIT_CODE=$?
check "generate-report matching tensors exits 0" "[ $EXIT_CODE -eq 0 ]"
check "generate-report matching tensors match=true" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['comparison']['match']==True\""
check "generate-report matching tensors summary no missing" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'missing' not in d['comparison']['summary'].lower()\""

# ============ ROUND 3: drift-analysis sorted output ============

# Test that drift-analysis tensors are sorted alphabetically
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/drift_mix_0.bin /tmp/testdata/drift_mix_1.bin /tmp/testdata/drift_mix_2.bin /tmp/testdata/drift_mix_3.bin 2>/dev/null)
EXIT_CODE=$?
check "drift mix exits 0" "[ $EXIT_CODE -eq 0 ]"
check "drift mix has 2 analyzed tensors" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['num_analyzed_tensors']==2\""
check "drift mix tensors sorted alphabetically" "echo '$OUTPUT' | python3 -c \"
import sys,json
d=json.load(sys.stdin)
names=[t['name'] for t in d['tensors']]
assert names==sorted(names), f'not sorted: {names}'
\""
check "drift mix first tensor is converging_b" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['name']=='converging_b'\""
check "drift mix second tensor is diverging_w" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][1]['name']=='diverging_w'\""

# Test that skipped_tensors is also sorted
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/merge_a.bin /tmp/testdata/merge_b.bin 2>/dev/null)
check "drift skipped_tensors sorted" "echo '$OUTPUT' | python3 -c \"
import sys,json
d=json.load(sys.stdin)
s=d['skipped_tensors']
assert s==sorted(s), f'skipped not sorted: {s}'
\""

# ============ ROUND 3: generate-report lineage error details ============

# Create lineage data with a cycle for testing
cat > /tmp/testdata/lineage_cycle.json << 'LINEAGEEOF'
{
  "experiments": [
    {"id": "exp1", "name": "Experiment 1", "parents": ["exp2"], "checkpoint_hash": "aaa111", "timestamp": "2024-01-01T10:00:00Z"},
    {"id": "exp2", "name": "Experiment 2", "parents": ["exp1"], "checkpoint_hash": "bbb222", "timestamp": "2024-01-01T11:00:00Z"}
  ]
}
LINEAGEEOF

# Create lineage data with timestamp violation
cat > /tmp/testdata/lineage_timestamp.json << 'LINEAGEEOF'
{
  "experiments": [
    {"id": "root", "name": "Root", "parents": [], "checkpoint_hash": "aaa111", "timestamp": "2024-01-01T12:00:00Z"},
    {"id": "child", "name": "Child", "parents": ["root"], "checkpoint_hash": "bbb222", "timestamp": "2024-01-01T10:00:00Z"}
  ]
}
LINEAGEEOF

# Create valid lineage for regression
cat > /tmp/testdata/lineage_valid.json << 'LINEAGEEOF'
{
  "experiments": [
    {"id": "root", "name": "Root", "parents": [], "checkpoint_hash": "aaa111", "timestamp": "2024-01-01T10:00:00Z"},
    {"id": "child", "name": "Child", "parents": ["root"], "checkpoint_hash": "bbb222", "timestamp": "2024-01-01T12:00:00Z"}
  ]
}
LINEAGEEOF

# Create a valid manifest for lineage tests
cat > /tmp/testdata/lineage_test_manifest.toml << 'TOMLEOF'
[experiment]
name = "lineage-test"
timestamp = "2024-01-01T10:00:00Z"

[environment]
python_version = "3.10"
seed = "42"
deterministic = "true"

[[dependencies]]
name = "torch"
version = "2.0.0"

[outputs]
checkpoint_path = "model.bin"

[outputs.metrics]
accuracy = "0.95"
TOMLEOF

# Test generate-report with cycle lineage → should include errors
OUTPUT=$(/app/repro-verify generate-report /tmp/testdata/lineage_test_manifest.toml --checkpoint /tmp/testdata/valid.bin --lineage /tmp/testdata/lineage_cycle.json 2>/dev/null)
EXIT_CODE=$?
check "report cycle lineage exits 1" "[ $EXIT_CODE -eq 1 ]"
check "report cycle lineage valid=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['lineage']['valid']==False\""
check "report cycle lineage has errors array" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'errors' in d['lineage'] and len(d['lineage']['errors'])>0\""
check "report cycle lineage mentions cycle" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert any('cycle' in e for e in d['lineage']['errors'])\""

# Test generate-report with timestamp violation → should include errors
OUTPUT=$(/app/repro-verify generate-report /tmp/testdata/lineage_test_manifest.toml --checkpoint /tmp/testdata/valid.bin --lineage /tmp/testdata/lineage_timestamp.json 2>/dev/null)
EXIT_CODE=$?
check "report timestamp violation lineage exits 1" "[ $EXIT_CODE -eq 1 ]"
check "report timestamp lineage has errors" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'errors' in d['lineage'] and len(d['lineage']['errors'])>0\""
check "report timestamp lineage mentions timestamp" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert any('timestamp' in e for e in d['lineage']['errors'])\""

# Test generate-report with valid lineage → should have depth, no errors
OUTPUT=$(/app/repro-verify generate-report /tmp/testdata/lineage_test_manifest.toml --checkpoint /tmp/testdata/valid.bin --lineage /tmp/testdata/lineage_valid.json 2>/dev/null)
EXIT_CODE=$?
check "report valid lineage exits 0" "[ $EXIT_CODE -eq 0 ]"
check "report valid lineage valid=true" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['lineage']['valid']==True\""
check "report valid lineage has depth" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['lineage']['depth']>=1\""
check "report valid lineage no errors key" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'errors' not in d['lineage'] or len(d['lineage'].get('errors',[]))==0\""

# ============ ROUND 4: Create shape mismatch + histogram test data ============

python3 << 'PYEOF4'
import struct
import hashlib
import json
import os

def write_checkpoint(filename, metadata, tensors):
    meta_json = json.dumps(metadata).encode('utf-8')
    buf = b'MLCK'
    buf += struct.pack('<I', 1)
    buf += struct.pack('<I', len(tensors))
    buf += struct.pack('<I', len(meta_json))
    buf += meta_json
    for name, dtype, shape, data in tensors:
        name_bytes = name.encode('utf-8')
        buf += struct.pack('<I', len(name_bytes))
        buf += name_bytes
        buf += struct.pack('B', dtype)
        buf += struct.pack('<I', len(shape))
        for dim in shape:
            buf += struct.pack('<I', dim)
        buf += data
    checksum = hashlib.sha256(buf).digest()
    buf += checksum
    with open(filename, 'wb') as f:
        f.write(buf)

# Shape mismatch test files
# shape_a: "weights" [2,3] float32 + "bias" [3] float32
w_a = b''
for v in [1.0, 2.0, 3.0, 4.0, 5.0, 6.0]:
    w_a += struct.pack('<f', v)
b_a = b''
for v in [0.1, 0.2, 0.3]:
    b_a += struct.pack('<f', v)
write_checkpoint('/tmp/testdata/shape_a.bin',
    {"name": "shape-test"},
    [("weights", 0, [2, 3], w_a), ("bias", 0, [3], b_a)])

# shape_b: "weights" [3,2] float32 (different shape!) + "bias" [3] float32 (same)
w_b = b''
for v in [7.0, 8.0, 9.0, 10.0, 11.0, 12.0]:
    w_b += struct.pack('<f', v)
b_b = b''
for v in [0.1, 0.2, 0.3]:
    b_b += struct.pack('<f', v)
write_checkpoint('/tmp/testdata/shape_b.bin',
    {"name": "shape-test"},
    [("weights", 0, [3, 2], w_b), ("bias", 0, [3], b_b)])

# Histogram test files (float64 for precision)
# hist_a: "data" [6] float64
hist_a_vals = [0.0, 1.0, 2.0, 3.0, 4.0, 5.0]
ha = b''
for v in hist_a_vals:
    ha += struct.pack('<d', v)
write_checkpoint('/tmp/testdata/hist_a.bin',
    {"name": "hist-test"},
    [("data", 1, [6], ha)])

# hist_b: "data" [6] float64 with known diffs per bucket
# diff[0]=0 (exact), diff[1]=1e-8 (<1e-7), diff[2]=1e-6 (<1e-5),
# diff[3]=5e-4 (<1e-3), diff[4]=0.5 (<1), diff[5]=1.0 (>=1)
hist_b_vals = [0.0, 1.0 + 1e-8, 2.0 + 1e-6, 3.0 + 5e-4, 4.5, 6.0]
hb = b''
for v in hist_b_vals:
    hb += struct.pack('<d', v)
write_checkpoint('/tmp/testdata/hist_b.bin',
    {"name": "hist-test"},
    [("data", 1, [6], hb)])

# Shape mismatch with different ranks
# rank_a: "layer" [2,2,2] float32 = 8 elements
r_a = b''
for v in range(8):
    r_a += struct.pack('<f', float(v))
write_checkpoint('/tmp/testdata/rank_a.bin',
    {"name": "rank-test"},
    [("layer", 0, [2, 2, 2], r_a)])

# rank_b: "layer" [8] float32 = 8 elements but different rank
r_b = b''
for v in range(8):
    r_b += struct.pack('<f', float(v))
write_checkpoint('/tmp/testdata/rank_b.bin',
    {"name": "rank-test"},
    [("layer", 0, [8], r_b)])

print("Round 4 test data created")

# Boundary test: diffs at exact bucket boundaries
# bound_a: "values" [5] float64 = [0.0, 1e-7, 1e-5, 1e-3, 1.0]
# bound_b: "values" [5] float64 = [0.0, 0.0, 0.0, 0.0, 0.0]
# Diffs: [0.0, 1e-7, 1e-5, 1e-3, 1.0]
# Expected buckets: exact=1, <1e-7=0, <1e-5=1 (1e-7), <1e-3=1 (1e-5), <1=1 (1e-3), >=1=1 (1.0)
ba = b''
for v in [0.0, 1e-7, 1e-5, 1e-3, 1.0]:
    ba += struct.pack('<d', v)
write_checkpoint('/tmp/testdata/bound_a.bin',
    {"name": "boundary-test"},
    [("values", 1, [5], ba)])

bb = b''
for v in [0.0, 0.0, 0.0, 0.0, 0.0]:
    bb += struct.pack('<d', v)
write_checkpoint('/tmp/testdata/bound_b.bin',
    {"name": "boundary-test"},
    [("values", 1, [5], bb)])

# Generate-report test: shape mismatch in comparison file
grs_m_a = b''
for v in range(6):
    grs_m_a += struct.pack('<f', float(v))
grs_c = b''
for v in range(4):
    grs_c += struct.pack('<f', float(v) * 0.1)
write_checkpoint('/tmp/testdata/grs_a.bin',
    {"name": "report-shape-test"},
    [("model", 0, [2, 3], grs_m_a), ("config", 0, [4], grs_c)])

grs_m_b = b''
for v in range(6):
    grs_m_b += struct.pack('<f', float(v) * 0.5)
write_checkpoint('/tmp/testdata/grs_b.bin',
    {"name": "report-shape-test"},
    [("model", 0, [3, 2], grs_m_b), ("config", 0, [4], grs_c)])

# Histogram with single-element tensor
single_a = struct.pack('<d', 3.14)
single_b = struct.pack('<d', 3.14)
write_checkpoint('/tmp/testdata/single_a.bin',
    {"name": "single-test"},
    [("val", 1, [1], single_a)])
write_checkpoint('/tmp/testdata/single_b.bin',
    {"name": "single-test"},
    [("val", 1, [1], single_b)])

print("Round 4 boundary test data created")
PYEOF4

# ============ ROUND 5: Create convergence/stability/top-k test data ============
python3 << 'PYEOF5'
import struct
import hashlib
import json
import os

def write_checkpoint(filename, metadata, tensors):
    meta_json = json.dumps(metadata).encode('utf-8')
    buf = b'MLCK'
    buf += struct.pack('<I', 1)
    buf += struct.pack('<I', len(tensors))
    buf += struct.pack('<I', len(meta_json))
    buf += meta_json
    for name, dtype, shape, data in tensors:
        name_bytes = name.encode('utf-8')
        buf += struct.pack('<I', len(name_bytes))
        buf += name_bytes
        buf += struct.pack('B', dtype)
        buf += struct.pack('<I', len(shape))
        for dim in shape:
            buf += struct.pack('<I', dim)
        buf += data
    checksum = hashlib.sha256(buf).digest()
    buf += checksum
    with open(filename, 'wb') as f:
        f.write(buf)

# Equal step changes: weights [2] float32
# step_eq_0=[1.0,2.0], step_eq_1=[1.5,2.5], step_eq_2=[2.0,3.0]
# stepChanges = [0.5, 0.5] → OLD:oscillating NEW:converging
for i, vals in enumerate([[1.0, 2.0], [1.5, 2.5], [2.0, 3.0]]):
    d = b''
    for v in vals:
        d += struct.pack('<f', v)
    write_checkpoint(f'/tmp/testdata/step_eq_{i}.bin',
        {"name": f"eq-snap-{i}"},
        [("weights", 0, [2], d)])

# Stability fix: first step zero, later diverges
# stab_0=[1.0,1.0], stab_1=[1.0,1.0], stab_2=[2.0,2.0]
# stepChanges=[0, 1.0] → OLD stability=1.0 NEW stability=0.0
for i, vals in enumerate([[1.0, 1.0], [1.0, 1.0], [2.0, 2.0]]):
    d = b''
    for v in vals:
        d += struct.pack('<d', v)
    write_checkpoint(f'/tmp/testdata/stab_{i}.bin',
        {"name": f"stab-snap-{i}"},
        [("drift", 1, [2], d)])

# Top-k: 3 tensors with different stability scores
# alpha: stable (0.1), beta: moderate (0.2), gamma: unstable (0.0)
tk_data = [
    {"alpha": [0.0, 0.0], "beta": [0.0, 0.0], "gamma": [0.0, 0.0]},
    {"alpha": [0.01, 0.01], "beta": [1.0, 1.0], "gamma": [10.0, 10.0]},
    {"alpha": [0.001, 0.001], "beta": [0.2, 0.2], "gamma": [25.0, 25.0]},
]
for i, snap in enumerate(tk_data):
    tensors = []
    for name in ["alpha", "beta", "gamma"]:
        d = b''
        for v in snap[name]:
            d += struct.pack('<f', v)
        tensors.append((name, 0, [2], d))
    write_checkpoint(f'/tmp/testdata/tk_{i}.bin',
        {"name": f"tk-snap-{i}"},
        tensors)

print("Round 5 test data created")
PYEOF5

# ============ ROUND 4: Shape mismatch detection in compare-outputs ============

# Test shape mismatch detection
OUTPUT=$(/app/repro-verify compare-outputs /tmp/testdata/shape_a.bin /tmp/testdata/shape_b.bin 2>/dev/null)
EXIT_CODE=$?
check "compare-outputs shape mismatch exits 1" "[ $EXIT_CODE -eq 1 ]"
check "compare-outputs shape mismatch match=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['match']==False\""
check "compare-outputs shape mismatch weights has shape_mismatch=true" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
w=[t for t in d['tensor_results'] if t['name']=='weights'][0]
assert w.get('shape_mismatch')==True, f'expected shape_mismatch=true, got {w}'
\""
check "compare-outputs shape mismatch weights match=false" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
w=[t for t in d['tensor_results'] if t['name']=='weights'][0]
assert w['match']==False
\""
check "compare-outputs shape mismatch bias has no shape_mismatch" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
b=[t for t in d['tensor_results'] if t['name']=='bias'][0]
assert not b.get('shape_mismatch'), f'bias should not have shape_mismatch, got {b}'
\""
check "compare-outputs shape mismatch bias match=true" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
b=[t for t in d['tensor_results'] if t['name']=='bias'][0]
assert b['match']==True
\""

# Test shape mismatch with different ranks (same total elements)
OUTPUT=$(/app/repro-verify compare-outputs /tmp/testdata/rank_a.bin /tmp/testdata/rank_b.bin 2>/dev/null)
EXIT_CODE=$?
check "compare-outputs rank mismatch exits 1" "[ $EXIT_CODE -eq 1 ]"
check "compare-outputs rank mismatch shape_mismatch=true" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
t=d['tensor_results'][0]
assert t.get('shape_mismatch')==True
\""

# Regression: same shapes should not have shape_mismatch
OUTPUT=$(/app/repro-verify compare-outputs /tmp/testdata/valid.bin /tmp/testdata/valid.bin)
check "compare-outputs same shapes no shape_mismatch" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
for t in d['tensor_results']:
    assert not t.get('shape_mismatch'), f'{t[\"name\"]} should not have shape_mismatch'
\""

# ============ ROUND 4: --histogram flag for compare-outputs ============

# Test histogram with known differences
OUTPUT=$(/app/repro-verify compare-outputs /tmp/testdata/hist_a.bin /tmp/testdata/hist_b.bin --histogram 2>/dev/null)
EXIT_CODE=$?
check "compare-outputs histogram exits 1" "[ $EXIT_CODE -eq 1 ]"
check "compare-outputs histogram_enabled=true" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d.get('histogram_enabled')==True\""
check "compare-outputs histogram has diff_histogram" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
t=d['tensor_results'][0]
assert 'diff_histogram' in t, f'missing diff_histogram in {t}'
\""
check "compare-outputs histogram exact=1" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
h=d['tensor_results'][0]['diff_histogram']
assert h.get('exact')==1
\""
check "compare-outputs histogram <1e-7 count=1" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
h=d['tensor_results'][0]['diff_histogram']
assert h.get('<1e-7')==1
\""
check "compare-outputs histogram <1e-5 count=1" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
h=d['tensor_results'][0]['diff_histogram']
assert h.get('<1e-5')==1
\""
check "compare-outputs histogram <1e-3 count=1" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
h=d['tensor_results'][0]['diff_histogram']
assert h.get('<1e-3')==1
\""
check "compare-outputs histogram <1 count=1" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
h=d['tensor_results'][0]['diff_histogram']
assert h.get('<1')==1
\""
check "compare-outputs histogram >=1 count=1" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
h=d['tensor_results'][0]['diff_histogram']
assert h.get('>=1')==1
\""
check "compare-outputs histogram has 6 buckets" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
h=d['tensor_results'][0]['diff_histogram']
assert len(h)==6, f'expected 6 buckets, got {len(h)}: {h}'
\""
check "compare-outputs histogram total counts=6" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
h=d['tensor_results'][0]['diff_histogram']
assert sum(h.values())==6, f'total counts={sum(h.values())}'
\""

# Test histogram with identical files (all exact)
OUTPUT=$(/app/repro-verify compare-outputs /tmp/testdata/valid.bin /tmp/testdata/valid.bin --histogram)
check "compare-outputs histogram identical all exact" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
for t in d['tensor_results']:
    h=t['diff_histogram']
    non_exact=sum(v for k,v in h.items() if k!='exact')
    assert non_exact==0, f'{t[\"name\"]} has non-exact diffs: {h}'
\""
check "compare-outputs histogram identical histogram_enabled" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d.get('histogram_enabled')==True\""

# Test without --histogram: no histogram fields
OUTPUT=$(/app/repro-verify compare-outputs /tmp/testdata/hist_a.bin /tmp/testdata/hist_b.bin 2>/dev/null)
check "compare-outputs no histogram flag no histogram_enabled" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'histogram_enabled' not in d or d['histogram_enabled']==False\""
check "compare-outputs no histogram flag no diff_histogram" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
for t in d['tensor_results']:
    assert 'diff_histogram' not in t, f'{t[\"name\"]} should not have diff_histogram'
\""

# Test histogram + shape mismatch: shape-mismatched tensor should NOT have histogram
OUTPUT=$(/app/repro-verify compare-outputs /tmp/testdata/shape_a.bin /tmp/testdata/shape_b.bin --histogram 2>/dev/null)
check "compare-outputs histogram+shape mismatch tensor no histogram" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
w=[t for t in d['tensor_results'] if t['name']=='weights'][0]
assert 'diff_histogram' not in w, f'shape-mismatched tensor should not have histogram: {w}'
\""
check "compare-outputs histogram+shape matched tensor has histogram" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
b=[t for t in d['tensor_results'] if t['name']=='bias'][0]
assert 'diff_histogram' in b, f'matched tensor should have histogram: {b}'
\""
check "compare-outputs histogram+shape bias all exact" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
b=[t for t in d['tensor_results'] if t['name']=='bias'][0]
h=b['diff_histogram']
assert h.get('exact')==3, f'bias should have 3 exact: {h}'
\""

# ============ ROUND 4: Boundary bucket placement in histogram ============

OUTPUT=$(/app/repro-verify compare-outputs /tmp/testdata/bound_a.bin /tmp/testdata/bound_b.bin --histogram 2>/dev/null)
EXIT_CODE=$?
check "boundary histogram exits 1" "[ $EXIT_CODE -eq 1 ]"
check "boundary histogram exact=1" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
h=d['tensor_results'][0]['diff_histogram']
assert h.get('exact')==1
\""
check "boundary histogram <1e-7=0" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
h=d['tensor_results'][0]['diff_histogram']
assert h.get('<1e-7',0)==0
\""
check "boundary histogram <1e-5=1" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
h=d['tensor_results'][0]['diff_histogram']
assert h.get('<1e-5')==1
\""
check "boundary histogram <1e-3=1" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
h=d['tensor_results'][0]['diff_histogram']
assert h.get('<1e-3')==1
\""
check "boundary histogram <1=1" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
h=d['tensor_results'][0]['diff_histogram']
assert h.get('<1')==1
\""
check "boundary histogram >=1=1" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
h=d['tensor_results'][0]['diff_histogram']
assert h.get('>=1')==1
\""

# ============ ROUND 4: generate-report with shape mismatch comparison ============

OUTPUT=$(/app/repro-verify generate-report /tmp/testdata/valid_manifest.toml --checkpoint /tmp/testdata/grs_a.bin --compare /tmp/testdata/grs_b.bin 2>/dev/null)
EXIT_CODE=$?
check "report shape mismatch comparison exits 1" "[ $EXIT_CODE -eq 1 ]"
check "report shape mismatch overall_reproducible=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['overall_reproducible']==False\""

# ============ ROUND 4: histogram with single-element tensor ============

OUTPUT=$(/app/repro-verify compare-outputs /tmp/testdata/single_a.bin /tmp/testdata/single_b.bin --histogram)
check "single-element histogram exact=1" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
h=d['tensor_results'][0]['diff_histogram']
assert h.get('exact')==1
\""
check "single-element histogram total=1" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
h=d['tensor_results'][0]['diff_histogram']
assert sum(h.values())==1
\""

# ============ ROUND 5: drift-analysis convergence fix ============

# Equal step changes should now be "stable" not "converging" (R8 conflict)
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/step_eq_0.bin /tmp/testdata/step_eq_1.bin /tmp/testdata/step_eq_2.bin 2>/dev/null)
EXIT_CODE=$?
check "drift equal steps exits 0" "[ $EXIT_CODE -eq 0 ]"
check "drift equal steps convergence=stable" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['convergence']=='stable', d['tensors'][0]['convergence']\""
check "drift equal steps has 2 step_changes" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert len(d['tensors'][0]['step_changes'])==2\""
check "drift equal steps overall=mixed" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['overall_convergence']=='mixed'\""

# ============ ROUND 5: drift-analysis stability score fix ============

# First step zero, later diverges: stability should NOT be 1.0
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/stab_0.bin /tmp/testdata/stab_1.bin /tmp/testdata/stab_2.bin 2>/dev/null)
EXIT_CODE=$?
check "drift stability fix exits 0" "[ $EXIT_CODE -eq 0 ]"
check "drift stability fix score near 0" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); s=d['tensors'][0]['stability_score']; assert s < 0.01, f'stability={s}'\""
check "drift stability fix convergence=diverging" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['convergence']=='diverging'\""
check "drift stability fix first step near zero" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['step_changes'][0] < 0.001\""

# ============ ROUND 5: --top-k flag for drift-analysis ============

# --top-k 1: only the least stable tensor
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/tk_0.bin /tmp/testdata/tk_1.bin /tmp/testdata/tk_2.bin --top-k 1 2>/dev/null)
EXIT_CODE=$?
check "drift top-k 1 exits 0" "[ $EXIT_CODE -eq 0 ]"
check "drift top-k 1 has top_k=1" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d.get('top_k')==1\""
check "drift top-k 1 returns 1 tensor" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert len(d['tensors'])==1\""
check "drift top-k 1 is gamma" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['name']=='gamma'\""
check "drift top-k 1 num_analyzed unchanged" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['num_analyzed_tensors']==3\""

# --top-k 2: two least stable tensors
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/tk_0.bin /tmp/testdata/tk_1.bin /tmp/testdata/tk_2.bin --top-k 2 2>/dev/null)
check "drift top-k 2 returns 2 tensors" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert len(d['tensors'])==2\""
check "drift top-k 2 first is gamma" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['name']=='gamma'\""
check "drift top-k 2 second is alpha" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][1]['name']=='alpha'\""
check "drift top-k 2 sorted ascending stability" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['stability_score'] <= d['tensors'][1]['stability_score']\""

# --top-k larger than available: returns all, still sorted
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/tk_0.bin /tmp/testdata/tk_1.bin /tmp/testdata/tk_2.bin --top-k 10 2>/dev/null)
check "drift top-k 10 returns all 3" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert len(d['tensors'])==3\""
check "drift top-k 10 has top_k=10" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d.get('top_k')==10\""
check "drift top-k 10 sorted ascending" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
scores=[t['stability_score'] for t in d['tensors']]
assert scores == sorted(scores), f'not sorted: {scores}'
\""

# No --top-k: no top_k field, alphabetical order preserved
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/tk_0.bin /tmp/testdata/tk_1.bin /tmp/testdata/tk_2.bin 2>/dev/null)
check "drift no top-k no field" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'top_k' not in d\""
check "drift no top-k alphabetical order" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
names=[t['name'] for t in d['tensors']]
assert names == sorted(names), f'not alphabetical: {names}'
\""

# Regression: existing converging drift still correct
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/drift_0.bin /tmp/testdata/drift_1.bin /tmp/testdata/drift_2.bin /tmp/testdata/drift_3.bin 2>/dev/null)
check "drift regression converging unchanged" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['convergence']=='converging'\""
check "drift regression stability>0" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['stability_score']>0\""

# ============ ROUND 6: --threshold flag for drift-analysis ============

# --threshold 0.5: alpha (max~0.01) not drifting, beta (max~1.0) drifting, gamma (max~15.0) drifting
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/tk_0.bin /tmp/testdata/tk_1.bin /tmp/testdata/tk_2.bin --threshold 0.5 2>/dev/null)
EXIT_CODE=$?
check "drift threshold 0.5 exits 0" "[ $EXIT_CODE -eq 0 ]"
check "drift threshold 0.5 has drift_threshold" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert abs(d['drift_threshold'] - 0.5) < 1e-9\""
check "drift threshold 0.5 num_drifting=2" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['num_drifting_tensors']==2, d['num_drifting_tensors']\""
check "drift threshold 0.5 alpha not drifting" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
alpha=[t for t in d['tensors'] if t['name']=='alpha'][0]
assert alpha['drifting']==False, alpha
\""
check "drift threshold 0.5 gamma drifting" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
gamma=[t for t in d['tensors'] if t['name']=='gamma'][0]
assert gamma['drifting']==True, gamma
\""
check "drift threshold 0.5 beta drifting" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
beta=[t for t in d['tensors'] if t['name']=='beta'][0]
assert beta['drifting']==True, beta
\""

# --threshold 20.0: no tensors drifting (gamma max~15.0)
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/tk_0.bin /tmp/testdata/tk_1.bin /tmp/testdata/tk_2.bin --threshold 20.0 2>/dev/null)
check "drift threshold 20 num_drifting=0" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['num_drifting_tensors']==0, d['num_drifting_tensors']\""
check "drift threshold 20 all not drifting" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
assert all(t['drifting']==False for t in d['tensors'])
\""

# --threshold 0: all non-zero change tensors drifting
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/tk_0.bin /tmp/testdata/tk_1.bin /tmp/testdata/tk_2.bin --threshold 0 2>/dev/null)
check "drift threshold 0 num_drifting=3" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['num_drifting_tensors']==3\""
check "drift threshold 0 all drifting" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
assert all(t['drifting']==True for t in d['tensors'])
\""
check "drift threshold 0 has drift_threshold=0" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['drift_threshold']==0.0\""

# No --threshold: drifting fields absent
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/tk_0.bin /tmp/testdata/tk_1.bin /tmp/testdata/tk_2.bin 2>/dev/null)
check "drift no threshold no drift_threshold field" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'drift_threshold' not in d\""
check "drift no threshold no num_drifting field" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'num_drifting_tensors' not in d\""
check "drift no threshold no drifting on tensors" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
assert all('drifting' not in t for t in d['tensors'])
\""

# --threshold combined with --top-k: num_drifting counts ALL, not just top-k
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/tk_0.bin /tmp/testdata/tk_1.bin /tmp/testdata/tk_2.bin --threshold 0.5 --top-k 1 2>/dev/null)
check "drift threshold+topk exits 0" "[ $? -eq 0 ]"
check "drift threshold+topk num_drifting=2 (all tensors)" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['num_drifting_tensors']==2, d['num_drifting_tensors']\""
check "drift threshold+topk returns 1 tensor" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert len(d['tensors'])==1\""
check "drift threshold+topk tensor has drifting field" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'drifting' in d['tensors'][0]\""

# --threshold combined with --top-k 2
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/tk_0.bin /tmp/testdata/tk_1.bin /tmp/testdata/tk_2.bin --threshold 0.5 --top-k 2 2>/dev/null)
check "drift threshold+topk2 num_drifting=2" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['num_drifting_tensors']==2\""
check "drift threshold+topk2 returns 2 tensors" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert len(d['tensors'])==2\""



# ============ ROUND 7: timestamp validation fix (equal timestamps allowed) ============

# Lineage with equal timestamps between parent and child → should now be VALID
cat > /tmp/testdata/equal_ts_lineage.json << 'JSONEOF'
{
  "experiments": [
    {"id": "exp-parent", "name": "parent", "parents": [], "checkpoint_hash": "h1", "timestamp": "2024-06-01T12:00:00Z"},
    {"id": "exp-child", "name": "child", "parents": ["exp-parent"], "checkpoint_hash": "h2", "timestamp": "2024-06-01T12:00:00Z"}
  ]
}
JSONEOF

OUTPUT=$(/app/repro-verify audit-lineage /tmp/testdata/equal_ts_lineage.json 2>/dev/null)
EXIT_CODE=$?
check "audit-lineage equal timestamps exits 0" "[ $EXIT_CODE -eq 0 ]"
check "audit-lineage equal timestamps valid=true" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==True, d\""

# Child strictly before parent → should still FAIL
OUTPUT=$(/app/repro-verify audit-lineage /tmp/testdata/timestamp_lineage.json 2>/dev/null)
EXIT_CODE=$?
check "audit-lineage child-before-parent still fails" "[ $EXIT_CODE -eq 1 ]"
check "audit-lineage child-before-parent valid=false" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['valid']==False\""

# Generate-report with equal-timestamp lineage → should be valid
cat > /tmp/testdata/equal_ts_lineage_gr.json << 'JSONEOF'
{
  "experiments": [
    {"id": "root", "name": "Root", "parents": [], "checkpoint_hash": "aaa111", "timestamp": "2024-01-01T10:00:00Z"},
    {"id": "child", "name": "Child", "parents": ["root"], "checkpoint_hash": "bbb222", "timestamp": "2024-01-01T10:00:00Z"}
  ]
}
JSONEOF

OUTPUT=$(/app/repro-verify generate-report /tmp/testdata/lineage_test_manifest.toml --checkpoint /tmp/testdata/valid.bin --lineage /tmp/testdata/equal_ts_lineage_gr.json 2>/dev/null)
EXIT_CODE=$?
check "report equal-ts lineage valid=true" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['lineage']['valid']==True, d['lineage']\""

# Generate-report with child-before-parent → should still have errors
OUTPUT=$(/app/repro-verify generate-report /tmp/testdata/lineage_test_manifest.toml --checkpoint /tmp/testdata/valid.bin --lineage /tmp/testdata/lineage_timestamp.json 2>/dev/null)
check "report child-before-parent still has errors" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['lineage']['valid']==False\""

# ============ ROUND 7: experiment_depths and max_width in audit-lineage ============

# Valid lineage: exp-001(d1) -> exp-002(d2), exp-003(d2) -> exp-004(d3)
OUTPUT=$(/app/repro-verify audit-lineage /tmp/testdata/valid_lineage.json 2>/dev/null)
check "audit-lineage has experiment_depths" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'experiment_depths' in d, list(d.keys())\""
check "audit-lineage exp-001 depth=1" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['experiment_depths']['exp-001']==1\""
check "audit-lineage exp-002 depth=2" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['experiment_depths']['exp-002']==2\""
check "audit-lineage exp-003 depth=2" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['experiment_depths']['exp-003']==2\""
check "audit-lineage exp-004 depth=3" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['experiment_depths']['exp-004']==3\""
check "audit-lineage has max_width" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert 'max_width' in d\""
check "audit-lineage max_width=2" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['max_width']==2, d['max_width']\""

# Linear chain: max_width should be 1
cat > /tmp/testdata/linear_lineage.json << 'JSONEOF'
{
  "experiments": [
    {"id": "a", "name": "a", "parents": [], "checkpoint_hash": "h1", "timestamp": "2024-01-01T00:00:00Z"},
    {"id": "b", "name": "b", "parents": ["a"], "checkpoint_hash": "h2", "timestamp": "2024-01-02T00:00:00Z"},
    {"id": "c", "name": "c", "parents": ["b"], "checkpoint_hash": "h3", "timestamp": "2024-01-03T00:00:00Z"}
  ]
}
JSONEOF

OUTPUT=$(/app/repro-verify audit-lineage /tmp/testdata/linear_lineage.json 2>/dev/null)
check "audit-lineage linear max_width=1" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['max_width']==1, d['max_width']\""
check "audit-lineage linear depth a=1" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['experiment_depths']['a']==1\""
check "audit-lineage linear depth c=3" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['experiment_depths']['c']==3\""

# Wide DAG: max_width = 3
cat > /tmp/testdata/wide_lineage.json << 'JSONEOF'
{
  "experiments": [
    {"id": "root", "name": "root", "parents": [], "checkpoint_hash": "h0", "timestamp": "2024-01-01T00:00:00Z"},
    {"id": "b1", "name": "b1", "parents": ["root"], "checkpoint_hash": "h1", "timestamp": "2024-01-02T00:00:00Z"},
    {"id": "b2", "name": "b2", "parents": ["root"], "checkpoint_hash": "h2", "timestamp": "2024-01-02T01:00:00Z"},
    {"id": "b3", "name": "b3", "parents": ["root"], "checkpoint_hash": "h3", "timestamp": "2024-01-02T02:00:00Z"}
  ]
}
JSONEOF

OUTPUT=$(/app/repro-verify audit-lineage /tmp/testdata/wide_lineage.json 2>/dev/null)
check "audit-lineage wide max_width=3" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['max_width']==3, d['max_width']\""
check "audit-lineage wide max_depth=2" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['max_depth']==2\""



# ============ ROUND 8: stability denominator change + "stable" convergence ============

# Create test data for R8
python3 << 'PYEOF8'
import struct
import hashlib
import json
import os

def write_checkpoint(filename, metadata, tensors):
    meta_json = json.dumps(metadata).encode('utf-8')
    buf = b'MLCK'
    buf += struct.pack('<I', 1)
    buf += struct.pack('<I', len(tensors))
    buf += struct.pack('<I', len(meta_json))
    buf += meta_json
    for name, dtype, shape, data in tensors:
        name_bytes = name.encode('utf-8')
        buf += struct.pack('<I', len(name_bytes))
        buf += name_bytes
        buf += struct.pack('B', dtype)
        buf += struct.pack('<I', len(shape))
        for dim in shape:
            buf += struct.pack('<I', dim)
        buf += data
    checksum = hashlib.sha256(buf).digest()
    buf += checksum
    with open(filename, 'wb') as f:
        f.write(buf)

# Test: stability score differentiates mean vs max denominator
# step_changes = [0.8, 0.1]
# maxChange=0.8, meanChange=0.45
# With maxChange: stability = 1-(0.1/0.8) = 0.875
# With meanChange: stability = 1-(0.1/0.45) = 0.778
# stab_mean_0=[1.0], stab_mean_1=[1.8], stab_mean_2=[1.9]
# step 0->1: |1.0-1.8| = 0.8
# step 1->2: |1.8-1.9| = 0.1
for i, val in enumerate([1.0, 1.8, 1.9]):
    d = struct.pack('<f', val)
    write_checkpoint(f'/tmp/testdata/stab_mean_{i}.bin',
        {"name": f"sm-snap-{i}"},
        [("w", 0, [1], d)])

# Test: all-zero step changes → should be "converging" not "stable"
# zero_0=[5.0], zero_1=[5.0], zero_2=[5.0]
# step_changes = [0, 0]
for i in range(3):
    d = struct.pack('<f', 5.0)
    write_checkpoint(f'/tmp/testdata/zero_step_{i}.bin',
        {"name": f"zero-snap-{i}"},
        [("w", 0, [1], d)])

# Test: "stable" tensor doesn't affect overall_convergence
# Two tensors: "converge_t" converging, "stable_t" equal non-zero steps
# If both tensors exist: converging=1, diverging=0, total=2
# With stable not counted: converging=1 (>50% of total=2? 1*2=2>2 is false)
# Hmm, 1*2=2 is NOT > 2 (need strict >), so overall="mixed"
# Let me make 3 tensors: 2 converging + 1 stable
# converging=2, total=3, 2*2=4>3 → overall="converging"
for i in range(3):
    tensors = []
    # conv_a: converging (changes: 1.0, 0.5 → decreasing)
    # conv_b: converging (changes: 0.8, 0.3 → decreasing)
    # stable_t: equal steps (changes: 0.5, 0.5)
    if i == 0:
        conv_a, conv_b, stable_v = 0.0, 0.0, 0.0
    elif i == 1:
        conv_a, conv_b, stable_v = 1.0, 0.8, 0.5
    else:
        conv_a, conv_b, stable_v = 1.5, 1.1, 1.0
    tensors.append(("conv_a", 0, [1], struct.pack('<f', conv_a)))
    tensors.append(("conv_b", 0, [1], struct.pack('<f', conv_b)))
    tensors.append(("stable_t", 0, [1], struct.pack('<f', stable_v)))
    write_checkpoint(f'/tmp/testdata/mixed_conv_{i}.bin',
        {"name": f"mixed-snap-{i}"},
        tensors)

print("Round 8 test data created")
PYEOF8

# ---- R8: stability score with mean denominator ----
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/stab_mean_0.bin /tmp/testdata/stab_mean_1.bin /tmp/testdata/stab_mean_2.bin 2>/dev/null)
EXIT_CODE=$?
check "drift R8 stability mean exits 0" "[ $EXIT_CODE -eq 0 ]"
check "drift R8 stability mean score 0.7<s<0.8" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
s=d['tensors'][0]['stability_score']
assert 0.7 < s < 0.8, f'stability={s} (expected ~0.778 with meanChange denom)'
\""
check "drift R8 stability mean convergence=converging" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['convergence']=='converging'\""

# ---- R8: all-zero step changes → "converging" not "stable" ----
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/zero_step_0.bin /tmp/testdata/zero_step_1.bin /tmp/testdata/zero_step_2.bin 2>/dev/null)
EXIT_CODE=$?
check "drift R8 zero steps exits 0" "[ $EXIT_CODE -eq 0 ]"
check "drift R8 zero steps convergence=converging" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['convergence']=='converging', d['tensors'][0]['convergence']\""
check "drift R8 zero steps stability=1.0" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['stability_score']==1.0\""

# ---- R8: "stable" tensor doesn't count for overall_convergence ----
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/mixed_conv_0.bin /tmp/testdata/mixed_conv_1.bin /tmp/testdata/mixed_conv_2.bin 2>/dev/null)
EXIT_CODE=$?
check "drift R8 mixed exits 0" "[ $EXIT_CODE -eq 0 ]"
check "drift R8 stable_t is stable" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
st=[t for t in d['tensors'] if t['name']=='stable_t'][0]
assert st['convergence']=='stable', st['convergence']
\""
check "drift R8 conv_a is converging" "echo '$OUTPUT' | python3 -c \"
import sys,json; d=json.load(sys.stdin)
ca=[t for t in d['tensors'] if t['name']=='conv_a'][0]
assert ca['convergence']=='converging', ca['convergence']
\""
check "drift R8 overall=converging (stable excluded)" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['overall_convergence']=='converging', d['overall_convergence']\""

# ---- R8 regression: existing converging drift still works ----
OUTPUT=$(/app/repro-verify drift-analysis /tmp/testdata/drift_0.bin /tmp/testdata/drift_1.bin /tmp/testdata/drift_2.bin /tmp/testdata/drift_3.bin 2>/dev/null)
check "drift R8 regression converging unchanged" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['convergence']=='converging'\""
check "drift R8 regression stability>0" "echo '$OUTPUT' | python3 -c \"import sys,json; d=json.load(sys.stdin); assert d['tensors'][0]['stability_score']>0\""


# ============ SUMMARY ============

echo ""
echo "=============================="
echo "Results: $PASS passed, $FAIL failed, $TOTAL total"
echo "=============================="

# Write reward
mkdir -p /logs/verifier
if [ $FAIL -eq 0 ]; then
    echo "1.0" > /logs/verifier/reward.txt
else
    echo "0.0" > /logs/verifier/reward.txt
fi
