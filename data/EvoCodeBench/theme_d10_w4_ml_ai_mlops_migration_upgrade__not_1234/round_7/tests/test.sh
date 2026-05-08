#!/bin/bash

# Round 7 test: Ensemble inference
PASS=0
FAIL=0
TOTAL=0

check() {
    TOTAL=$((TOTAL + 1))
    local desc="$1"
    local result="$2"
    local expected="$3"
    if echo "$result" | grep -iqF "$expected"; then
        PASS=$((PASS + 1))
        echo "PASS: $desc"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $desc"
        echo "  Expected to contain: $expected"
        echo "  Got: $result"
    fi
}

check_not_contains() {
    TOTAL=$((TOTAL + 1))
    local desc="$1"
    local result="$2"
    local unexpected="$3"
    if echo "$result" | grep -iqF "$unexpected"; then
        FAIL=$((FAIL + 1))
        echo "FAIL: $desc"
        echo "  Should NOT contain: $unexpected"
        echo "  Got: $result"
    else
        PASS=$((PASS + 1))
        echo "PASS: $desc"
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
        echo "FAIL: $desc"
        echo "  Expected exit code: $expected, Got: $actual"
    fi
}

check_numeric_approx() {
    TOTAL=$((TOTAL + 1))
    local desc="$1"
    local output="$2"
    local target="$3"
    local tolerance="$4"
    local found
    found=$(echo "$output" | grep -oE "[-]?[0-9]+(\.[0-9]+)?" | while read val; do
        local diff
        diff=$(echo "$val $target $tolerance" | awk '{d=$1-$2; if(d<0)d=-d; if(d<=$3) print "yes"}')
        if [ "$diff" = "yes" ]; then
            echo "yes"
            break
        fi
    done)
    if [ "$found" = "yes" ]; then
        PASS=$((PASS + 1))
        echo "PASS: $desc"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $desc (target=$target, tol=$tolerance)"
        echo "  Got: $output"
    fi
}

cd /app

if [ ! -f /usr/local/bin/mlpipe ] || [ "$(find . -name '*.go' -newer /usr/local/bin/mlpipe 2>/dev/null | head -1)" != "" ]; then
    go build -o /usr/local/bin/mlpipe . 2>/dev/null
fi

cat > /tmp/r7_registry_edit.go << 'EOF'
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
		entries = append(entries, Entry{
			Name:    parts[0],
			Path:    parts[1],
			Type:    parts[2],
			Version: ver,
			Created: parts[4],
		})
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

func remove(entries []Entry, name string) []Entry {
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
		fmt.Fprintln(os.Stderr, "usage: registry_edit <add|remove> <name> [path type version created]")
		os.Exit(1)
	}
	op := os.Args[1]
	name := os.Args[2]
	jsonPath := "/app/models/registry.json"
	idxPath := "/app/models/registry.idx"

	if _, err := os.Stat(jsonPath); err == nil {
		entries, err := loadJSON(jsonPath)
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		if op == "add" {
			ver, _ := strconv.Atoi(os.Args[5])
			entries = upsert(entries, Entry{
				Name:    name,
				Path:    os.Args[3],
				Type:    os.Args[4],
				Version: ver,
				Created: os.Args[6],
				Tags:    []string{},
			})
		} else {
			entries = remove(entries, name)
		}
		if err := saveJSON(jsonPath, entries); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		return
	}

	entries, err := loadIDX(idxPath)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	if op == "add" {
		ver, _ := strconv.Atoi(os.Args[5])
		entries = upsert(entries, Entry{
			Name:    name,
			Path:    os.Args[3],
			Type:    os.Args[4],
			Version: ver,
			Created: os.Args[6],
		})
	} else {
		entries = remove(entries, name)
	}
	if err := saveIDX(idxPath, entries); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
EOF

register_model_entry() {
    go run /tmp/r7_registry_edit.go add "$1" "$2" "$3" "$4" "$5" >/dev/null 2>&1
}

remove_model_entry() {
    go run /tmp/r7_registry_edit.go remove "$1" >/dev/null 2>&1
}

echo ""
echo "=== Setup: Create test models for ensemble ==="
mkdir -p /app/models/ensembles
rm -f /app/models/ensembles/default_ens.json /app/models/ensembles/max_ens.json /app/models/ensembles/min_ens.json /app/models/ensembles/feat_bad.json /app/models/ensembles/dim_bad.json

rm -rf /app/models/ens_model_b /app/models/multi_out
remove_model_entry ens_model_b
remove_model_entry multi_out

mkdir -p /app/models/ens_model_b
cp /app/models/linear_v1/weights.bin /app/models/ens_model_b/weights.bin 2>/dev/null || cp /app/models/linear_v1/weights.bin.v1bak /app/models/ens_model_b/weights.bin
cp /app/models/linear_v1/pipeline.cfg /app/models/ens_model_b/pipeline.cfg
cat > /app/models/ens_model_b/model.meta << 'EOF'
name=ens_model_b
type=linear
version=1
created=2024-06-01
features=4
outputs=1
EOF
register_model_entry ens_model_b /app/models/ens_model_b linear 1 2024-06-01

mkdir -p /app/models/multi_out
cat > /app/models/multi_out/model.meta << 'EOF'
name=multi_out
type=linear
version=1
created=2024-06-01
features=4
outputs=2
EOF
cat > /app/models/multi_out/pipeline.cfg << 'EOF'
[preprocess]
normalize=false
[postprocess]
round_digits=4
clip_min=-999
clip_max=999
EOF
cat > /tmp/create_multi_out_weights.go << 'EOF'
package main

import (
	"encoding/binary"
	"os"
)

func main() {
	f, _ := os.Create("/app/models/multi_out/weights.bin")
	defer f.Close()
	f.Write([]byte("MLPW"))
	binary.Write(f, binary.LittleEndian, uint32(1))
	binary.Write(f, binary.LittleEndian, uint32(4))
	binary.Write(f, binary.LittleEndian, uint32(2))
	weights := []float64{0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8}
	for _, w := range weights {
		binary.Write(f, binary.LittleEndian, w)
	}
	binary.Write(f, binary.LittleEndian, float64(0.0))
	binary.Write(f, binary.LittleEndian, float64(0.0))
}
EOF
cd /tmp && go run create_multi_out_weights.go >/dev/null 2>&1
cd /app
register_model_entry multi_out /app/models/multi_out linear 1 2024-06-01

echo ""
echo "=== Test 1: Ensemble list when empty ==="
OUTPUT=$(mlpipe ensemble list 2>&1)
EXIT=$?
check_exit_code "ensemble list empty exits 0" "$EXIT" "0"
check "ensemble list empty message" "$OUTPUT" "no ensembles"

echo ""
echo "=== Test 2: Ensemble create with default strategy ==="
OUTPUT=$(mlpipe ensemble create default_ens --models linear_v1,ens_model_b 2>&1)
EXIT=$?
check_exit_code "ensemble create exits 0" "$EXIT" "0"
check "ensemble create reports success" "$OUTPUT" "created"
TOTAL=$((TOTAL + 1))
if [ -f /app/models/ensembles/default_ens.json ]; then
    PASS=$((PASS + 1))
    echo "PASS: ensemble config file created"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: ensemble config file not created"
fi
OUTPUT=$(cat /app/models/ensembles/default_ens.json 2>&1)
check "ensemble config stores name" "$OUTPUT" "\"name\""
check "ensemble config stores default strategy" "$OUTPUT" "\"average\""

echo ""
echo "=== Test 3: Ensemble list ==="
OUTPUT=$(mlpipe ensemble list 2>&1)
EXIT=$?
check_exit_code "ensemble list exits 0" "$EXIT" "0"
check "ensemble list shows default_ens" "$OUTPUT" "default_ens"
check "ensemble list shows average" "$OUTPUT" "average"
check "ensemble list shows 2 models" "$OUTPUT" "2 models"
TOTAL=$((TOTAL + 1))
if echo "$OUTPUT" | grep -q '^default_ens  average  2 models$'; then
    PASS=$((PASS + 1))
    echo "PASS: ensemble list output format is correct"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: ensemble list output format is wrong"
    echo "  Got: $OUTPUT"
fi

echo ""
echo "=== Test 4: Ensemble run default average ==="
cat > /tmp/ens_test.csv << 'EOF'
f1,f2,f3,f4
0.0,0.0,0.0,0.0
10.0,10.0,10.0,10.0
5.0,5.0,5.0,5.0
EOF

OUTPUT=$(mlpipe ensemble run default_ens --input /tmp/ens_test.csv --format json 2>&1)
EXIT=$?
check_exit_code "ensemble run exits 0" "$EXIT" "0"
check_numeric_approx "ensemble avg row1 (0.1)" "$OUTPUT" "0.1" "0.01"
check_numeric_approx "ensemble avg row3 (0.7)" "$OUTPUT" "0.7" "0.01"

echo ""
echo "=== Test 5: Ensemble run csv output ==="
OUTPUT=$(mlpipe ensemble run default_ens --input /tmp/ens_test.csv --format csv 2>&1)
EXIT=$?
check_exit_code "ensemble run csv exits 0" "$EXIT" "0"
check "ensemble run csv has header" "$OUTPUT" "output_0"

echo ""
echo "=== Test 6: Ensemble create with max strategy ==="
OUTPUT=$(mlpipe ensemble create max_ens --models linear_v1,ens_model_b --strategy max 2>&1)
EXIT=$?
check_exit_code "ensemble create max exits 0" "$EXIT" "0"

OUTPUT=$(mlpipe ensemble run max_ens --input /tmp/ens_test.csv --format json 2>&1)
check_numeric_approx "ensemble max row1 (0.1)" "$OUTPUT" "0.1" "0.01"

echo ""
echo "=== Test 7: Ensemble create with min strategy ==="
OUTPUT=$(mlpipe ensemble create min_ens --models linear_v1,ens_model_b --strategy min 2>&1)
EXIT=$?
check_exit_code "ensemble create min exits 0" "$EXIT" "0"
OUTPUT=$(mlpipe ensemble run min_ens --input /tmp/ens_test.csv --format json 2>&1)
check_numeric_approx "ensemble min row1 (0.1)" "$OUTPUT" "0.1" "0.01"

echo ""
echo "=== Test 8: Ensemble create duplicate name ==="
OUTPUT=$(mlpipe ensemble create default_ens --models linear_v1,ens_model_b 2>&1)
EXIT=$?
check_exit_code "ensemble create duplicate exits 1" "$EXIT" "1"
check "ensemble create duplicate error" "$OUTPUT" "already exists"

echo ""
echo "=== Test 9: Ensemble create with nonexistent model ==="
OUTPUT=$(mlpipe ensemble create bad_ens --models linear_v1,nonexistent_xyz 2>&1)
EXIT=$?
check_exit_code "ensemble create bad model exits 1" "$EXIT" "1"
check "ensemble create bad model error" "$OUTPUT" "model not found: nonexistent_xyz"

echo ""
echo "=== Test 10: Ensemble create with output dimension mismatch ==="
OUTPUT=$(mlpipe ensemble create dim_bad --models linear_v1,multi_out 2>&1)
EXIT=$?
check_exit_code "output dim mismatch exits 1" "$EXIT" "1"
check "output dim mismatch error" "$OUTPUT" "output dimension mismatch"

echo ""
echo "=== Test 11: Ensemble run with feature mismatch between models ==="
OUTPUT=$(mlpipe ensemble create feat_bad --models linear_v1,logistic_v1 2>&1)
EXIT=$?
check_exit_code "feature mismatch ensemble create exits 0" "$EXIT" "0"
OUTPUT=$(mlpipe ensemble run feat_bad --input /tmp/ens_test.csv --format json 2>&1)
EXIT=$?
check_exit_code "ensemble run feature mismatch exits 1" "$EXIT" "1"
check "ensemble run feature mismatch error" "$OUTPUT" "feature mismatch"

echo ""
echo "=== Test 12: Ensemble run nonexistent ==="
OUTPUT=$(mlpipe ensemble run nonexistent_ens --input /tmp/ens_test.csv 2>&1)
EXIT=$?
check_exit_code "ensemble run nonexistent exits 1" "$EXIT" "1"
check "ensemble run nonexistent error" "$OUTPUT" "not found"

echo ""
echo "=== Test 13: Ensemble remove ==="
OUTPUT=$(mlpipe ensemble remove default_ens 2>&1)
EXIT=$?
check_exit_code "ensemble remove exits 0" "$EXIT" "0"
check "ensemble remove reports success" "$OUTPUT" "removed"
TOTAL=$((TOTAL + 1))
if [ ! -f /app/models/ensembles/default_ens.json ]; then
    PASS=$((PASS + 1))
    echo "PASS: ensemble config file removed"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: ensemble config file still exists after remove"
fi

OUTPUT=$(mlpipe ensemble list 2>&1)
check "ensemble list after remove" "$OUTPUT" "max_ens"
check_not_contains "removed ensemble gone from list" "$OUTPUT" "default_ens"

echo ""
echo "=== Test 14: Ensemble remove nonexistent ==="
OUTPUT=$(mlpipe ensemble remove nonexistent_ens 2>&1)
EXIT=$?
check_exit_code "ensemble remove nonexistent exits 1" "$EXIT" "1"
check "ensemble remove nonexistent error" "$OUTPUT" "not found"

# Cleanup
remove_model_entry ens_model_b
remove_model_entry multi_out
rm -rf /app/models/ens_model_b /app/models/multi_out
mlpipe ensemble remove max_ens 2>/dev/null
mlpipe ensemble remove min_ens 2>/dev/null
mlpipe ensemble remove feat_bad 2>/dev/null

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
echo "=============================="
echo "Results: $PASS/$TOTAL passed, $FAIL failed"
echo "=============================="

mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then
    echo "1" > /logs/verifier/reward.txt
else
    echo "0" > /logs/verifier/reward.txt
fi
