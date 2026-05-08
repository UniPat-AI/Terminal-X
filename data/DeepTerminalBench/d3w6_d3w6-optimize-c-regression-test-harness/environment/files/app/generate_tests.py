#!/usr/bin/env python3
"""
Generate test configuration, groups.json, and test_data.h for the test harness.
Faithfully replicates the C PRNG and FNV-1a checksum so expected values are correct.
"""
import json
import random
import os

random.seed(42)

NUM_TESTS = 500
NUM_GROUPS = 10
DUPLICATE_RATIO = 0.15  # ~15% duplicates

operations = ["sort_asc", "sort_desc", "reverse", "sum", "prefix_sum", "max", "min",
              "count_even", "count_odd", "dot_product", "rotate_left", "rotate_right",
              "binary_search", "merge_sorted", "deduplicate", "histogram"]

op_map = {op: i for i, op in enumerate(operations)}

# -------------------------------------------------------------------
# Replicate the C fill_array and compute_checksum exactly
# -------------------------------------------------------------------

def fill_array(size, seed):
    s = seed & 0xFFFFFFFF
    arr = []
    for _ in range(size):
        s = (s * 1103515245 + 12345) & 0xFFFFFFFF
        arr.append((s >> 16) & 0x7FFF)
    return arr

def compute_checksum(arr):
    h = 2166136261
    for v in arr:
        h ^= (v & 0xFFFFFFFF)
        h = (h * 16777619) & 0xFFFFFFFF
    return h

def execute_operation(arr, operation):
    arr = list(arr)  # copy
    size = len(arr)
    if operation == "sort_asc":
        arr.sort()
    elif operation == "sort_desc":
        arr.sort(reverse=True)
    elif operation == "reverse":
        arr.reverse()
    elif operation == "sum":
        # C: int s = 0; for(i) s += arr[i]; arr[0] = s;
        # All values 0..32767, max 5000 elements => max sum ~163M < 2^31, no overflow
        s = sum(arr)
        arr[0] = s
    elif operation == "prefix_sum":
        for i in range(1, size):
            arr[i] = (arr[i] + arr[i-1])  # could overflow int, but values are small enough
    elif operation == "max":
        arr[0] = max(arr)
    elif operation == "min":
        arr[0] = min(arr)
    elif operation == "count_even":
        arr[0] = sum(1 for v in arr if v % 2 == 0)
    elif operation == "count_odd":
        arr[0] = sum(1 for v in arr if v % 2 != 0)
    elif operation == "dot_product":
        half = size // 2
        dot = sum(arr[i] * arr[i + half] for i in range(half))
        arr[0] = int(dot) & 0x7FFFFFFF
    elif operation == "rotate_left":
        if size > 0:
            first = arr[0]
            for i in range(size - 1):
                arr[i] = arr[i + 1]
            arr[size - 1] = first
    elif operation == "rotate_right":
        if size > 0:
            last = arr[size - 1]
            for i in range(size - 1, 0, -1):
                arr[i] = arr[i - 1]
            arr[0] = last
    elif operation == "binary_search":
        arr.sort()
        target = arr[size // 2]
        lo, hi, found = 0, size - 1, 0
        while lo <= hi:
            mid = lo + (hi - lo) // 2
            if arr[mid] == target:
                found = 1
                break
            elif arr[mid] < target:
                lo = mid + 1
            else:
                hi = mid - 1
        arr[0] = found
    elif operation == "merge_sorted":
        half = size // 2
        arr[:half] = sorted(arr[:half])
        arr[half:] = sorted(arr[half:])
        arr.sort()
    elif operation == "deduplicate":
        arr.sort()
        w = 1
        for i in range(1, size):
            if arr[i] != arr[w - 1]:
                arr[w] = arr[i]
                w += 1
        for i in range(w, size):
            arr[i] = 0
    elif operation == "histogram":
        hist = [0] * 256
        for v in arr:
            hist[v & 0xFF] += 1
        n = min(size, 256)
        for i in range(n):
            arr[i] = hist[i]
    return arr

# -------------------------------------------------------------------
# Generate test configs
# -------------------------------------------------------------------

num_unique = int(NUM_TESTS * (1 - DUPLICATE_RATIO))  # ~425
num_duplicates = NUM_TESTS - num_unique  # ~75

configs = []
for i in range(num_unique):
    op = operations[i % len(operations)]
    arr_size = random.randint(100, 5000)
    seed_val = random.randint(1, 100000)

    # Compute actual expected checksum
    arr = fill_array(arr_size, seed_val)
    result_arr = execute_operation(arr, op)
    expected_checksum = compute_checksum(result_arr)

    configs.append({
        "test_id": f"test_{i+1:03d}",
        "operation": op,
        "array_size": arr_size,
        "seed": seed_val,
        "expected_checksum": expected_checksum
    })

# Add duplicates (copy config but with new test_id)
dup_sources = random.sample(range(num_unique), num_duplicates)
for j, src_idx in enumerate(dup_sources):
    src = configs[src_idx]
    configs.append({
        "test_id": f"test_{num_unique + j + 1:03d}",
        "operation": src["operation"],
        "array_size": src["array_size"],
        "seed": src["seed"],
        "expected_checksum": src["expected_checksum"]
    })

random.shuffle(configs)

# Assign to groups
groups = {}
for i in range(NUM_GROUPS):
    groups[f"group_{i+1:02d}"] = []

for idx, cfg in enumerate(configs):
    g = f"group_{(idx % NUM_GROUPS) + 1:02d}"
    groups[g].append(cfg["test_id"])

# Write groups.json
test_dir = os.path.join(os.path.dirname(os.path.abspath(__file__)), "tests")
os.makedirs(test_dir, exist_ok=True)
with open(os.path.join(test_dir, "groups.json"), "w") as f:
    json.dump(groups, f, indent=2)

# Write test_configs.json
with open(os.path.join(test_dir, "test_configs.json"), "w") as f:
    json.dump(configs, f, indent=2)

# Write test_data.h
include_dir = os.path.join(os.path.dirname(os.path.abspath(__file__)), "include")
os.makedirs(include_dir, exist_ok=True)
with open(os.path.join(include_dir, "test_data.h"), "w") as f:
    f.write("#ifndef TEST_DATA_H\n#define TEST_DATA_H\n\n")
    f.write(f"#define NUM_TESTS {NUM_TESTS}\n")
    f.write(f"#define NUM_GROUPS {NUM_GROUPS}\n\n")

    # Operation enum
    f.write("typedef enum {\n")
    for i, op in enumerate(operations):
        f.write(f"    OP_{op.upper()} = {i},\n")
    f.write(f"    OP_COUNT = {len(operations)}\n")
    f.write("} test_op_t;\n\n")

    # Test config struct
    f.write("typedef struct {\n")
    f.write("    int test_id;\n")
    f.write("    test_op_t operation;\n")
    f.write("    int array_size;\n")
    f.write("    int seed;\n")
    f.write("    unsigned int expected_checksum;\n")
    f.write("    int group_id;\n")
    f.write("} test_config_t;\n\n")

    # Emit the test data array
    f.write("static const test_config_t test_configs[NUM_TESTS] = {\n")
    for idx, cfg in enumerate(configs):
        tid = int(cfg["test_id"].split("_")[1])
        gid = (idx % NUM_GROUPS) + 1
        f.write(f"    {{ {tid}, OP_{cfg['operation'].upper()}, {cfg['array_size']}, "
                f"{cfg['seed']}, {cfg['expected_checksum']}u, {gid} }},\n")
    f.write("};\n\n")

    # Group membership
    gsizes = [len(groups[f"group_{i+1:02d}"]) for i in range(NUM_GROUPS)]
    f.write(f"static const int group_sizes[NUM_GROUPS] = {{")
    f.write(", ".join(str(s) for s in gsizes))
    f.write("};\n\n")

    f.write("#endif /* TEST_DATA_H */\n")

print(f"Generated {NUM_TESTS} test configs ({num_duplicates} duplicates) in {NUM_GROUPS} groups")

# Verify a few checksums by re-computing
verify_count = 0
for cfg in configs[:10]:
    arr = fill_array(cfg["array_size"], cfg["seed"])
    result_arr = execute_operation(arr, cfg["operation"])
    ck = compute_checksum(result_arr)
    assert ck == cfg["expected_checksum"], \
        f"Checksum mismatch for {cfg['test_id']}: {ck} != {cfg['expected_checksum']}"
    verify_count += 1
print(f"Verified {verify_count} checksums OK")
