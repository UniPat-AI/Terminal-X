#!/bin/bash

PASS=0
FAIL=0
TOTAL=0

check() {
    TOTAL=$((TOTAL + 1))
    local desc="$1"
    local result="$2"
    local expected="$3"
    if echo "$result" | grep -Fq "$expected"; then
        PASS=$((PASS + 1))
        echo "PASS: $desc"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $desc"
        echo "  Expected: $expected"
        echo "  Got: $result"
    fi
}

check_exit_code() {
    TOTAL=$((TOTAL + 1))
    local desc="$1"
    local actual="$2"
    local expected="$3"
    if [ "$actual" -eq "$expected" ]; then
        PASS=$((PASS + 1))
        echo "PASS: $desc"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $desc (exit=$actual, expected=$expected)"
    fi
}

check_equal() {
    TOTAL=$((TOTAL + 1))
    local desc="$1"
    local actual="$2"
    local expected="$3"
    if [ "$actual" = "$expected" ]; then
        PASS=$((PASS + 1))
        echo "PASS: $desc"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $desc"
        echo "  Expected: $expected"
        echo "  Got: $actual"
    fi
}

registry_add() {
    go run /tmp/r13_registry_edit.go add "$1" "$2" "$3" "$4" "$5" >/dev/null
}

registry_remove() {
    go run /tmp/r13_registry_edit.go remove "$1" >/dev/null
}

write_weights() {
    go run /tmp/r13_make_weights.go "$1" "$2" "$3" "$4" "$5" "$6" "$7" >/dev/null
}

cleanup() {
    registry_remove "$V1_MODEL" 2>/dev/null || true
    registry_remove "$V2_MODEL" 2>/dev/null || true
    rm -rf "/app/models/$V1_MODEL" "/app/models/$V2_MODEL"
    rm -f /tmp/r13_registry_edit.go /tmp/r13_make_weights.go /tmp/r13_restore.bin
}

cd /app
if [ ! -f /usr/local/bin/mlpipe ] || [ "$(find . -name '*.go' -newer /usr/local/bin/mlpipe 2>/dev/null | head -1)" != "" ]; then
    go build -o /usr/local/bin/mlpipe . 2>/dev/null
fi

cat > /tmp/r13_registry_edit.go <<'EOF_REG'
package main

import (
    "bufio"
    "encoding/json"
    "fmt"
    "os"
    "strconv"
    "strings"
)

type Entry struct {
    Name    string   `json:"name"`
    Path    string   `json:"path"`
    Type    string   `json:"type"`
    Version int      `json:"version"`
    Created string   `json:"created"`
    Tags    []string `json:"tags"`
}

func loadJSON(path string) ([]Entry, error) {
    data, err := os.ReadFile(path)
    if err != nil {
        if os.IsNotExist(err) {
            return []Entry{}, nil
        }
        return nil, err
    }
    if strings.TrimSpace(string(data)) == "" {
        return []Entry{}, nil
    }
    var entries []Entry
    if err := json.Unmarshal(data, &entries); err != nil {
        return nil, err
    }
    return entries, nil
}

func saveJSON(path string, entries []Entry) error {
    data, err := json.MarshalIndent(entries, "", "  ")
    if err != nil {
        return err
    }
    data = append(data, '\n')
    return os.WriteFile(path, data, 0644)
}

func loadIDX(path string) ([]Entry, error) {
    f, err := os.Open(path)
    if err != nil {
        if os.IsNotExist(err) {
            return []Entry{}, nil
        }
        return nil, err
    }
    defer f.Close()
    var entries []Entry
    scanner := bufio.NewScanner(f)
    for scanner.Scan() {
        line := strings.TrimSpace(scanner.Text())
        if line == "" || strings.HasPrefix(line, "#") {
            continue
        }
        parts := strings.Split(line, "|")
        if len(parts) != 5 {
            continue
        }
        ver, _ := strconv.Atoi(parts[3])
        entries = append(entries, Entry{Name: parts[0], Path: parts[1], Type: parts[2], Version: ver, Created: parts[4]})
    }
    return entries, scanner.Err()
}

func saveIDX(path string, entries []Entry) error {
    f, err := os.Create(path)
    if err != nil {
        return err
    }
    defer f.Close()
    fmt.Fprintln(f, "# mlpipe registry v1")
    for _, e := range entries {
        fmt.Fprintf(f, "%s|%s|%s|%d|%s\n", e.Name, e.Path, e.Type, e.Version, e.Created)
    }
    return nil
}

func upsert(entries []Entry, entry Entry) []Entry {
    var out []Entry
    for _, e := range entries {
        if e.Name != entry.Name {
            out = append(out, e)
        }
    }
    return append(out, entry)
}

func removeEntry(entries []Entry, name string) []Entry {
    var out []Entry
    for _, e := range entries {
        if e.Name != name {
            out = append(out, e)
        }
    }
    return out
}

func main() {
    if len(os.Args) < 3 {
        os.Exit(1)
    }
    op := os.Args[1]
    name := os.Args[2]
    jsonPath := "/app/models/registry.json"
    idxPath := "/app/models/registry.idx"
    if _, err := os.Stat(jsonPath); err == nil {
        entries, err := loadJSON(jsonPath)
        if err != nil {
            os.Exit(1)
        }
        if op == "add" {
            ver, _ := strconv.Atoi(os.Args[5])
            entries = upsert(entries, Entry{Name: name, Path: os.Args[3], Type: os.Args[4], Version: ver, Created: os.Args[6], Tags: []string{}})
        } else {
            entries = removeEntry(entries, name)
        }
        if err := saveJSON(jsonPath, entries); err != nil {
            os.Exit(1)
        }
        return
    }
    entries, err := loadIDX(idxPath)
    if err != nil {
        os.Exit(1)
    }
    if op == "add" {
        ver, _ := strconv.Atoi(os.Args[5])
        entries = upsert(entries, Entry{Name: name, Path: os.Args[3], Type: os.Args[4], Version: ver, Created: os.Args[6]})
    } else {
        entries = removeEntry(entries, name)
    }
    if err := saveIDX(idxPath, entries); err != nil {
        os.Exit(1)
    }
}
EOF_REG

cat > /tmp/r13_make_weights.go <<'EOF_W'
package main

import (
    "encoding/binary"
    "os"
    "strconv"
    "strings"
)

func parseList(s string) []float64 {
    parts := strings.Split(s, ",")
    out := make([]float64, 0, len(parts))
    for _, p := range parts {
        v, _ := strconv.ParseFloat(strings.TrimSpace(p), 64)
        out = append(out, v)
    }
    return out
}

func main() {
    path := os.Args[1]
    version, _ := strconv.Atoi(os.Args[2])
    activation, _ := strconv.Atoi(os.Args[3])
    numFeatures, _ := strconv.Atoi(os.Args[4])
    numOutputs, _ := strconv.Atoi(os.Args[5])
    weights := parseList(os.Args[6])
    bias := parseList(os.Args[7])

    f, _ := os.Create(path)
    defer f.Close()
    f.Write([]byte("MLPW"))
    binary.Write(f, binary.LittleEndian, uint32(version))
    binary.Write(f, binary.LittleEndian, uint32(numFeatures))
    binary.Write(f, binary.LittleEndian, uint32(numOutputs))
    if version >= 2 {
        binary.Write(f, binary.LittleEndian, uint32(activation))
    }
    for _, w := range weights {
        binary.Write(f, binary.LittleEndian, w)
    }
    for _, b := range bias {
        binary.Write(f, binary.LittleEndian, b)
    }
}
EOF_W

V1_MODEL="round13_v1_model"
V2_MODEL="round13_v2_model"
trap cleanup EXIT

rm -rf "/app/models/$V1_MODEL" "/app/models/$V2_MODEL"
registry_remove "$V1_MODEL" 2>/dev/null || true
registry_remove "$V2_MODEL" 2>/dev/null || true

mkdir -p "/app/models/$V1_MODEL"
cat > "/app/models/$V1_MODEL/model.meta" <<EOF_M0
name=$V1_MODEL
type=linear
version=1
created=2026-04-21
features=4
outputs=1
format_version=1
description=Round 13 v1 test model
EOF_M0
cat > "/app/models/$V1_MODEL/pipeline.cfg" <<'EOF_P0'
[preprocess]
normalize=false
scale_range=0.0,1.0
missing_strategy=zero

[postprocess]
round_digits=4
clip_min=-100.0
clip_max=100.0
EOF_P0
write_weights "/app/models/$V1_MODEL/weights.bin" "1" "0" "4" "1" "0.4,0.3,0.2,0.1" "0.0"
registry_add "$V1_MODEL" "/app/models/$V1_MODEL" "linear" "1" "2026-04-21"

mkdir -p "/app/models/$V2_MODEL"
cat > "/app/models/$V2_MODEL/model.meta" <<EOF_M
name=$V2_MODEL
type=linear
version=1
created=2026-04-21
features=4
outputs=1
format_version=2
description=Round 13 v2 test model
EOF_M
cat > "/app/models/$V2_MODEL/pipeline.cfg" <<'EOF_P'
[preprocess]
normalize=false
scale_range=0.0,1.0
missing_strategy=zero

[postprocess]
round_digits=4
clip_min=-100.0
clip_max=100.0
EOF_P
write_weights "/app/models/$V2_MODEL/weights.bin" "2" "2" "4" "1" "0.4,0.3,0.2,0.1" "0.0"
registry_add "$V2_MODEL" "/app/models/$V2_MODEL" "linear" "2" "2026-04-21"

echo "=== Test 1: Verify parseable v1 model ==="
OUTPUT=$(mlpipe verify "$V1_MODEL" 2>&1)
EXIT=$?
check_exit_code "verify v1 exits 0" "$EXIT" "0"
check "verify v1 exact OK line" "$OUTPUT" "model '$V1_MODEL' integrity: OK"

echo ""
echo "=== Test 2: Verify parseable v2 model ==="
OUTPUT=$(mlpipe verify "$V2_MODEL" 2>&1)
EXIT=$?
check_exit_code "verify v2 exits 0" "$EXIT" "0"
check "verify v2 exact OK line" "$OUTPUT" "model '$V2_MODEL' integrity: OK"

V1_BAK_SIZE=$(stat -c%s "/app/models/$V1_MODEL/weights.bin")

echo ""
echo "=== Test 3: Upgrade v1 to v3 ==="
OUTPUT=$(mlpipe upgrade "$V1_MODEL" 2>&1)
EXIT=$?
check_exit_code "upgrade v1 exits 0" "$EXIT" "0"
check "upgrade v1 reports v3" "$OUTPUT" "to v3"
TOTAL=$((TOTAL + 1))
if [ -f "/app/models/$V1_MODEL/weights.bin.v1bak" ]; then
    PASS=$((PASS + 1))
    echo "PASS: v1 upgrade created weights.bin.v1bak"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: v1 upgrade created weights.bin.v1bak"
fi
check "v1 model.meta updated to format_version=3" "$(cat /app/models/$V1_MODEL/model.meta)" "format_version=3"
V1_NEW_SIZE=$(stat -c%s "/app/models/$V1_MODEL/weights.bin")
check_equal "v1 upgrade adds activation+checksum bytes" "$((V1_NEW_SIZE - V1_BAK_SIZE))" "8"

OUTPUT=$(mlpipe verify "$V1_MODEL" 2>&1)
EXIT=$?
check_exit_code "verify upgraded v1 exits 0" "$EXIT" "0"
check "verify upgraded v1 exact OK line" "$OUTPUT" "model '$V1_MODEL' integrity: OK"

echo ""
echo "=== Test 4: Upgrade already v3 ==="
OUTPUT=$(mlpipe upgrade "$V1_MODEL" 2>&1)
EXIT=$?
check_exit_code "upgrade already-v3 exits 0" "$EXIT" "0"
check "upgrade already-v3 message" "$OUTPUT" "already at latest version"

V2_BAK_SIZE=$(stat -c%s "/app/models/$V2_MODEL/weights.bin")

echo ""
echo "=== Test 5: Upgrade v2 to v3 ==="
OUTPUT=$(mlpipe upgrade "$V2_MODEL" 2>&1)
EXIT=$?
check_exit_code "upgrade v2 exits 0" "$EXIT" "0"
check "upgrade v2 reports v3" "$OUTPUT" "to v3"
TOTAL=$((TOTAL + 1))
if [ -f "/app/models/$V2_MODEL/weights.bin.v2bak" ]; then
    PASS=$((PASS + 1))
    echo "PASS: v2 upgrade created weights.bin.v2bak"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: v2 upgrade created weights.bin.v2bak"
fi
check "v2 model.meta updated to format_version=3" "$(cat /app/models/$V2_MODEL/model.meta)" "format_version=3"
V2_NEW_SIZE=$(stat -c%s "/app/models/$V2_MODEL/weights.bin")
check_equal "v2 upgrade adds checksum bytes" "$((V2_NEW_SIZE - V2_BAK_SIZE))" "4"

OUTPUT=$(mlpipe verify "$V2_MODEL" 2>&1)
EXIT=$?
check_exit_code "verify upgraded v2 exits 0" "$EXIT" "0"
check "verify upgraded v2 exact OK line" "$OUTPUT" "model '$V2_MODEL' integrity: OK"

echo ""
echo "=== Test 6: Verify corrupted v3 file ==="
cp "/app/models/$V1_MODEL/weights.bin" /tmp/r13_restore.bin
FILE_SIZE=$(stat -c%s "/app/models/$V1_MODEL/weights.bin")
printf '\377' | dd of="/app/models/$V1_MODEL/weights.bin" bs=1 seek=$((FILE_SIZE - 5)) conv=notrunc status=none
OUTPUT=$(mlpipe verify "$V1_MODEL" 2>&1)
EXIT=$?
check_exit_code "verify corrupted exits 1" "$EXIT" "1"
check "verify corrupted says FAILED" "$OUTPUT" "integrity: FAILED"
check "verify corrupted says checksum mismatch" "$OUTPUT" "checksum mismatch"
cp /tmp/r13_restore.bin "/app/models/$V1_MODEL/weights.bin"

OUTPUT=$(mlpipe verify "$V1_MODEL" 2>&1)
EXIT=$?
check_exit_code "verify restored v3 exits 0" "$EXIT" "0"
check "verify restored v3 exact OK line" "$OUTPUT" "model '$V1_MODEL' integrity: OK"

echo ""
echo "=== Test 7: Nonexistent model errors ==="
OUTPUT=$(mlpipe upgrade nonexistent 2>&1)
EXIT=$?
check_exit_code "upgrade nonexistent exits 1" "$EXIT" "1"
check "upgrade nonexistent says not found" "$OUTPUT" "not found"

OUTPUT=$(mlpipe verify nonexistent 2>&1)
EXIT=$?
check_exit_code "verify nonexistent exits 1" "$EXIT" "1"
check "verify nonexistent says not found" "$OUTPUT" "not found"

echo ""

echo ""
echo "=== Cumulative: Round 1 capabilities still work ==="
cat > /tmp/cum_r1_input.csv << 'CUMEOF'
f1,f2,f3,f4
0.0,0.0,0.0,0.0
5.0,5.0,5.0,5.0
CUMEOF
OUTPUT=$(mlpipe stats --input /app/testdata/input_basic.csv 2>&1)
EXIT=$?
check_exit_code "cumulative stats exits 0" "$EXIT" "0"
check "cumulative stats shows mean" "$OUTPUT" "mean"
OUTPUT=$(mlpipe diff linear_v1 linear_v1 --input /tmp/cum_r1_input.csv 2>&1)
EXIT=$?
check_exit_code "cumulative diff exits 0" "$EXIT" "0"
check "cumulative diff shows MAE" "$OUTPUT" "MAE"
rm -rf /tmp/cum_batch_in /tmp/cum_batch_out
mkdir -p /tmp/cum_batch_in /tmp/cum_batch_out
cp /tmp/cum_r1_input.csv /tmp/cum_batch_in/input.csv
OUTPUT=$(mlpipe batch linear_v1 --dir /tmp/cum_batch_in --output-dir /tmp/cum_batch_out 2>&1)
EXIT=$?
check_exit_code "cumulative batch exits 0" "$EXIT" "0"
if [ -f /tmp/cum_batch_out/input.csv ]; then
    TOTAL=$((TOTAL + 1)); PASS=$((PASS + 1)); echo "PASS: cumulative batch output exists"
else
    TOTAL=$((TOTAL + 1)); FAIL=$((FAIL + 1)); echo "FAIL: cumulative batch output exists"
fi

echo ""
echo "=== Cumulative: Round 2 compatibility commands still work ==="
OUTPUT=$(mlpipe compat --all 2>&1)
EXIT=$?
check_exit_code "cumulative compat exits 0" "$EXIT" "0"
check "cumulative compat includes model status" "$OUTPUT" "linear_v1"
OUTPUT=$(mlpipe info linear_v1 2>&1)
EXIT=$?
check_exit_code "cumulative info exits 0" "$EXIT" "0"
check "cumulative info shows format" "$OUTPUT" "Format"

echo ""
echo "=== Cumulative: Round 3 portability commands still work ==="
OUTPUT=$(mlpipe export linear_v1 --output /tmp/cum_export.json 2>&1)
EXIT=$?
check_exit_code "cumulative export exits 0" "$EXIT" "0"
check "cumulative export creates JSON" "$(cat /tmp/cum_export.json 2>/dev/null)" "\"name\""
rm -rf /app/models/cum_clone
OUTPUT=$(mlpipe clone linear_v1 cum_clone 2>&1)
EXIT=$?
check_exit_code "cumulative clone exits 0" "$EXIT" "0"
OUTPUT=$(mlpipe run cum_clone --input /tmp/cum_r1_input.csv --format json 2>&1)
EXIT=$?
check_exit_code "cumulative cloned model runs" "$EXIT" "0"
mlpipe remove cum_clone 2>/dev/null || true

echo ""
echo "=== Cumulative: Round 4 registry search commands still work ==="
mlpipe tag linear_v1 cumulative 2>/dev/null || true
OUTPUT=$(mlpipe search --tag cumulative 2>&1)
EXIT=$?
check_exit_code "cumulative search by tag exits 0" "$EXIT" "0"
check "cumulative search finds tagged model" "$OUTPUT" "linear_v1"
OUTPUT=$(mlpipe list 2>&1)
EXIT=$?
check_exit_code "cumulative list exits 0" "$EXIT" "0"
check "cumulative list shows tag" "$OUTPUT" "cumulative"

echo ""
echo "=== Cumulative: Round 5 checkpoint commands still work ==="
rm -rf /app/models/logistic_v1/.checkpoints/cum_cp
OUTPUT=$(mlpipe checkpoint logistic_v1 --name cum_cp 2>&1)
EXIT=$?
check_exit_code "cumulative checkpoint exits 0" "$EXIT" "0"
OUTPUT=$(mlpipe checkpoints logistic_v1 2>&1)
EXIT=$?
check_exit_code "cumulative checkpoints exits 0" "$EXIT" "0"
check "cumulative checkpoint is listed" "$OUTPUT" "cum_cp"

echo ""
echo "=== Cumulative: Round 6 profile command still works ==="
OUTPUT=$(mlpipe profile linear_v1 2>&1)
EXIT=$?
check_exit_code "cumulative profile exits 0" "$EXIT" "0"
check "cumulative profile shows sparsity" "$OUTPUT" "Sparsity:"

echo ""
echo "=== Cumulative: Round 7 ensemble commands still work ==="
mlpipe ensemble remove cum_ens 2>/dev/null || true
OUTPUT=$(mlpipe ensemble create cum_ens --models linear_v1,linear_v1 2>&1)
EXIT=$?
check_exit_code "cumulative ensemble create exits 0" "$EXIT" "0"
OUTPUT=$(mlpipe ensemble run cum_ens --input /tmp/cum_r1_input.csv --format json 2>&1)
EXIT=$?
check_exit_code "cumulative ensemble run exits 0" "$EXIT" "0"
mlpipe ensemble remove cum_ens 2>/dev/null || true

echo ""
echo "=== Cumulative: Round 8 ensemble info and weights still work ==="
mlpipe ensemble remove cum_weighted 2>/dev/null || true
OUTPUT=$(mlpipe ensemble create cum_weighted --models linear_v1,linear_v1 --weights 0.6,0.4 2>&1)
EXIT=$?
check_exit_code "cumulative weighted ensemble create exits 0" "$EXIT" "0"
OUTPUT=$(mlpipe ensemble info cum_weighted 2>&1)
EXIT=$?
check_exit_code "cumulative ensemble info exits 0" "$EXIT" "0"
check "cumulative ensemble info shows weight" "$OUTPUT" "weight"
mlpipe ensemble remove cum_weighted 2>/dev/null || true

echo ""
echo "=== Cumulative: Round 9 schema and validation still work ==="
OUTPUT=$(mlpipe schema linear_v1 2>&1)
EXIT=$?
check_exit_code "cumulative schema exits 0" "$EXIT" "0"
check "cumulative schema shows feature count" "$OUTPUT" "Input features"
OUTPUT=$(mlpipe validate-input linear_v1 --input /tmp/cum_r1_input.csv 2>&1)
EXIT=$?
check_exit_code "cumulative validate-input exits 0" "$EXIT" "0"
check "cumulative validate-input shows valid rows" "$OUTPUT" "Valid rows"

echo ""
echo "=== Cumulative: Round 10 benchmark and prune commands still work ==="
OUTPUT=$(mlpipe benchmark linear_v1 --input /tmp/cum_r1_input.csv --runs 1 2>&1)
EXIT=$?
check_exit_code "cumulative benchmark exits 0" "$EXIT" "0"
check "cumulative benchmark shows throughput" "$OUTPUT" "Throughput:"
rm -rf /app/models/cum_prune
cp -R /app/models/linear_v1 /app/models/cum_prune
rm -rf /app/models/cum_prune/.checkpoints
sed -i 's/^name=.*/name=cum_prune/' /app/models/cum_prune/model.meta
mlpipe remove cum_prune 2>/dev/null || true
OUTPUT=$(mlpipe register cum_prune /app/models/cum_prune 2>&1)
EXIT=$?
check_exit_code "cumulative register temp prune model exits 0" "$EXIT" "0"
OUTPUT=$(mlpipe prune cum_prune --threshold 0.25 --dry-run 2>&1)
EXIT=$?
check_exit_code "cumulative prune dry-run exits 0" "$EXIT" "0"
check "cumulative prune reports dry run" "$OUTPUT" "dry run"
mlpipe remove cum_prune 2>/dev/null || true
rm -rf /app/models/cum_prune

echo ""
echo "=== Cumulative: Round 11 explain command still works ==="
OUTPUT=$(mlpipe explain linear_v1 --input /tmp/cum_r1_input.csv 2>&1)
EXIT=$?
check_exit_code "cumulative explain exits 0" "$EXIT" "0"
check "cumulative explain shows final output" "$OUTPUT" "Final output:"

echo ""
echo "=== Cumulative: Round 12 compare command still works ==="
OUTPUT=$(mlpipe compare linear_v1 linear_v1 --input /tmp/cum_r1_input.csv 2>&1)
EXIT=$?
check_exit_code "cumulative compare exits 0" "$EXIT" "0"
check "cumulative compare shows inference comparison" "$OUTPUT" "Inference comparison"
echo "=============================="
echo "Results: $PASS/$TOTAL passed, $FAIL failed"
echo "=============================="
mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then
    echo "1" > /logs/verifier/reward.txt
else
    echo "0" > /logs/verifier/reward.txt
fi
