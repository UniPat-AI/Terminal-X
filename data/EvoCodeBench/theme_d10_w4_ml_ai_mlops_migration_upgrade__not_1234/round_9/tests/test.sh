#!/bin/bash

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
        echo "  Expected: $expected"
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
        echo "  Unexpected: $unexpected"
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
        echo "FAIL: $desc (exit=$actual, expected=$expected)"
    fi
}

cd /app
if [ ! -f /usr/local/bin/mlpipe ] || [ "$(find . -name '*.go' -newer /usr/local/bin/mlpipe 2>/dev/null | head -1)" != "" ]; then
    go build -o /usr/local/bin/mlpipe . 2>/dev/null
fi

cat > /tmp/r9_registry_edit.go << 'EOF'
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
    go run /tmp/r9_registry_edit.go add "$1" "$2" "$3" "$4" "$5" >/dev/null 2>&1
}

remove_model_entry() {
    go run /tmp/r9_registry_edit.go remove "$1" >/dev/null 2>&1
}

echo "=== Setup ==="
rm -rf /app/models/schema_v2_model
remove_model_entry schema_v2_model
mkdir -p /app/models/schema_v2_model
cat > /app/models/schema_v2_model/model.meta << 'EOF'
name=schema_v2_model
type=linear
version=1
created=2024-06-01
features=4
outputs=1
format_version=2
EOF
cat > /app/models/schema_v2_model/pipeline.cfg << 'EOF'
[preprocess]
normalize=false
scale_range=0.0,1.0
missing_strategy=zero

[postprocess]
round_digits=4
clip_min=-999
clip_max=999
EOF
cat > /tmp/create_schema_v2_weights.go << 'EOF'
package main

import (
	"encoding/binary"
	"os"
)

func main() {
	f, _ := os.Create("/app/models/schema_v2_model/weights.bin")
	defer f.Close()
	f.Write([]byte("MLPW"))
	binary.Write(f, binary.LittleEndian, uint32(2))
	binary.Write(f, binary.LittleEndian, uint32(4))
	binary.Write(f, binary.LittleEndian, uint32(1))
	binary.Write(f, binary.LittleEndian, uint32(1))
	weights := []float64{0.5, -0.3, 0.8, 0.2}
	for _, w := range weights {
		binary.Write(f, binary.LittleEndian, w)
	}
	binary.Write(f, binary.LittleEndian, float64(0.1))
}
EOF
cd /tmp && go run create_schema_v2_weights.go >/dev/null 2>&1
cd /app
register_model_entry schema_v2_model /app/models/schema_v2_model linear 1 2024-06-01

echo ""
echo "=== Test 1: Schema command ==="
OUTPUT=$(mlpipe schema linear_v1 2>&1)
EXIT=$?
check_exit_code "schema exits 0" "$EXIT" "0"
check "schema shows model name" "$OUTPUT" "Model: linear_v1"
check "schema shows input features" "$OUTPUT" "Input features: 4"
check "schema shows feature f1" "$OUTPUT" "f1: float64"
check "schema shows feature f4" "$OUTPUT" "f4: float64"
check "schema shows output count" "$OUTPUT" "Output: 1"

echo ""
echo "=== Test 2: Schema v2 shows activation ==="
OUTPUT=$(mlpipe schema schema_v2_model 2>&1)
EXIT=$?
check_exit_code "schema v2 exits 0" "$EXIT" "0"
check "schema v2 shows activation" "$OUTPUT" "Activation: sigmoid"

echo ""
echo "=== Test 3: Schema nonexistent ==="
OUTPUT=$(mlpipe schema nonexistent 2>&1)
EXIT=$?
check_exit_code "schema nonexistent exits 1" "$EXIT" "1"
check "schema not found" "$OUTPUT" "not found"

echo ""
echo "=== Test 4: Validate-input valid file ==="
cat > /tmp/valid_input.csv << 'EOF'
f1,f2,f3,f4
1.0,2.0,3.0,4.0
5.0,6.0,7.0,8.0
EOF
OUTPUT=$(mlpipe validate-input linear_v1 --input /tmp/valid_input.csv 2>&1)
EXIT=$?
check_exit_code "validate valid exits 0" "$EXIT" "0"
check "validate shows model header" "$OUTPUT" "Validating input for model 'linear_v1' (4 features expected)"
check "validate shows total rows" "$OUTPUT" "Total rows:"
check "validate shows valid rows" "$OUTPUT" "Valid rows:"
check "validate shows invalid rows 0" "$OUTPUT" "Invalid rows:  0"
check "validate shows missing count 0" "$OUTPUT" "Missing values: 0 cells"

echo ""
echo "=== Test 5: Validate-input with mixed issues ==="
cat > /tmp/mixed_bad_input.csv << 'EOF'
f1,f2,f3,f4
1.0,2.0,3.0,4.0
bad,text,here,now
5.0,6.0,,8.0
9.0,10.0,11.0,12.0
EOF
OUTPUT=$(mlpipe validate-input linear_v1 --input /tmp/mixed_bad_input.csv 2>&1)
EXIT=$?
check_exit_code "validate bad exits 1" "$EXIT" "1"
check "validate shows invalid rows" "$OUTPUT" "Invalid rows:"
check "validate reports missing values" "$OUTPUT" "Missing values:"
check "validate reports issue row 2" "$OUTPUT" "Row 2:"
check "validate reports issue row 3" "$OUTPUT" "Row 3:"

echo ""
echo "=== Test 6: Validate-input wrong column count ==="
cat > /tmp/wrong_cols.csv << 'EOF'
f1,f2
1.0,2.0
3.0,4.0
EOF
OUTPUT=$(mlpipe validate-input linear_v1 --input /tmp/wrong_cols.csv 2>&1)
EXIT=$?
check_exit_code "validate wrong cols exits 1" "$EXIT" "1"
check "validate wrong cols mentions row issue" "$OUTPUT" "Row 1:"
check "validate wrong cols mentions feature count" "$OUTPUT" "4"

echo ""
echo "=== Test 7: Validate-input limits issues to first 5 ==="
cat > /tmp/many_bad_rows.csv << 'EOF'
f1,f2,f3,f4
bad,1,1,1
bad,1,1,1
bad,1,1,1
bad,1,1,1
bad,1,1,1
bad,1,1,1
EOF
OUTPUT=$(mlpipe validate-input linear_v1 --input /tmp/many_bad_rows.csv 2>&1)
EXIT=$?
check_exit_code "validate many bad exits 1" "$EXIT" "1"
check "validate includes row 5" "$OUTPUT" "Row 5:"
check_not_contains "validate omits row 6 from issues list" "$OUTPUT" "Row 6:"

echo ""
echo "=== Test 8: Validate-input nonexistent model ==="
OUTPUT=$(mlpipe validate-input nonexistent --input /tmp/valid_input.csv 2>&1)
EXIT=$?
check_exit_code "validate nonexistent exits 1" "$EXIT" "1"
check "validate not found" "$OUTPUT" "not found"

echo ""
echo "=== Test 9: Validate-input nonexistent file ==="
OUTPUT=$(mlpipe validate-input linear_v1 --input /tmp/does_not_exist.csv 2>&1)
EXIT=$?
check_exit_code "validate missing file exits 1" "$EXIT" "1"
check "validate missing file message" "$OUTPUT" "file not found"

echo ""
echo "=== Test 10: Run with --strict on valid data ==="
OUTPUT=$(mlpipe run linear_v1 --input /tmp/valid_input.csv --format json --strict 2>&1)
EXIT=$?
check_exit_code "strict run valid exits 0" "$EXIT" "0"
check "strict run produces predictions" "$OUTPUT" "predictions"

echo ""
echo "=== Test 11: Run with --strict on bad data ==="
OUTPUT=$(mlpipe run linear_v1 --input /tmp/mixed_bad_input.csv --strict 2>&1)
EXIT=$?
check_exit_code "strict run bad exits 1" "$EXIT" "1"
check "strict run prints validation summary" "$OUTPUT" "Total rows:"
check "strict run prints issue rows" "$OUTPUT" "Issues:"
check_not_contains "strict run does not print predictions" "$OUTPUT" "predictions"
check_not_contains "strict run does not print csv output header" "$OUTPUT" "output_0"

# Cleanup
remove_model_entry schema_v2_model
rm -rf /app/models/schema_v2_model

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
echo "=============================="
echo "Results: $PASS/$TOTAL passed, $FAIL failed"
echo "=============================="
mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then
    echo "1" > /logs/verifier/reward.txt
else
    echo "0" > /logs/verifier/reward.txt
fi
