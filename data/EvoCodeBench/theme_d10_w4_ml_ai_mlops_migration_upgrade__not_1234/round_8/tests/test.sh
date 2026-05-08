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

check_numeric_approx() {
    TOTAL=$((TOTAL + 1))
    local desc="$1"
    local output="$2"
    local target="$3"
    local tolerance="$4"
    local found
    found=$(echo "$output" | grep -oE "[-]?[0-9]+(\.[0-9]+)?" | while read -r val; do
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
        echo "FAIL: $desc (target=$target)"
        echo "  Got: $output"
    fi
}

cd /app
if [ ! -f /usr/local/bin/mlpipe ] || [ "$(find . -name '*.go' -newer /usr/local/bin/mlpipe 2>/dev/null | head -1)" != "" ]; then
    go build -o /usr/local/bin/mlpipe . 2>/dev/null
fi

cat > /tmp/r8_registry_edit.go << 'EOF'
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
    go run /tmp/r8_registry_edit.go add "$1" "$2" "$3" "$4" "$5" >/dev/null 2>&1
}

remove_model_entry() {
    go run /tmp/r8_registry_edit.go remove "$1" >/dev/null 2>&1
}

echo "=== Setup ==="
mkdir -p /app/models/ensembles
rm -f /app/models/ensembles/weighted_test.json /app/models/ensembles/unweighted.json
rm -rf /app/models/ens_b
remove_model_entry ens_b

mkdir -p /app/models/ens_b
cp /app/models/linear_v1/pipeline.cfg /app/models/ens_b/pipeline.cfg
cat > /app/models/ens_b/model.meta << 'EOF'
name=ens_b
type=linear
version=1
created=2024-06-01
features=4
outputs=1
EOF
cat > /tmp/create_ens_b_weights.go << 'EOF'
package main

import (
	"encoding/binary"
	"os"
)

func main() {
	f, _ := os.Create("/app/models/ens_b/weights.bin")
	defer f.Close()
	f.Write([]byte("MLPW"))
	binary.Write(f, binary.LittleEndian, uint32(1))
	binary.Write(f, binary.LittleEndian, uint32(4))
	binary.Write(f, binary.LittleEndian, uint32(1))
	weights := []float64{0.0, 0.0, 0.0, 0.0}
	for _, w := range weights {
		binary.Write(f, binary.LittleEndian, w)
	}
	binary.Write(f, binary.LittleEndian, float64(2.1))
}
EOF
cd /tmp && go run create_ens_b_weights.go >/dev/null 2>&1
cd /app
register_model_entry ens_b /app/models/ens_b linear 1 2024-06-01

echo ""
echo "=== Test 1: Create weighted ensemble ==="
OUTPUT=$(mlpipe ensemble create weighted_test --models linear_v1,ens_b --strategy average --weights 0.7,0.3 2>&1)
EXIT=$?
check_exit_code "create weighted exits 0" "$EXIT" "0"
check "create reports success" "$OUTPUT" "created"
TOTAL=$((TOTAL + 1))
if [ -f /app/models/ensembles/weighted_test.json ]; then
    PASS=$((PASS + 1))
    echo "PASS: weighted ensemble config file created"
else
    FAIL=$((FAIL + 1))
    echo "FAIL: weighted ensemble config file not created"
fi
OUTPUT=$(cat /app/models/ensembles/weighted_test.json 2>&1)
check "config stores weights field" "$OUTPUT" "\"weights\""
check "config stores created field" "$OUTPUT" "\"created\""
check "config stores first weight" "$OUTPUT" "0.7"
check "config stores second weight" "$OUTPUT" "0.3"
CREATED_VAL=$(echo "$OUTPUT" | sed -n 's/.*"created"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)

echo ""
echo "=== Test 2: Ensemble info ==="
OUTPUT=$(mlpipe ensemble info weighted_test 2>&1)
EXIT=$?
check_exit_code "info exits 0" "$EXIT" "0"
check "info shows name" "$OUTPUT" "Name:"
check "info shows strategy" "$OUTPUT" "Strategy:"
check "info shows models header" "$OUTPUT" "Models:"
check "info shows linear_v1" "$OUTPUT" "linear_v1"
check "info shows ens_b" "$OUTPUT" "ens_b"
check "info shows weight 0.7" "$OUTPUT" "weight: 0.7"
check "info shows weight 0.3" "$OUTPUT" "weight: 0.3"
check "info shows created date" "$OUTPUT" "$CREATED_VAL"

echo ""
echo "=== Test 3: Weighted ensemble run ==="
cat > /tmp/ens8_test.csv << 'EOF'
f1,f2,f3,f4
0.0,0.0,0.0,0.0
10.0,10.0,10.0,10.0
5.0,5.0,5.0,5.0
EOF
OUTPUT=$(mlpipe ensemble run weighted_test --input /tmp/ens8_test.csv --format json 2>&1)
EXIT=$?
check_exit_code "weighted run exits 0" "$EXIT" "0"
# linear_v1 outputs: 0.1, 1.3, 0.7
# ens_b outputs constant 2.1
# weighted average with 0.7/0.3: row1=0.7, row2=1.54, row3=1.12
check_numeric_approx "weighted row1 (0.7)" "$OUTPUT" "0.7" "0.01"
check_numeric_approx "weighted row2 (1.54)" "$OUTPUT" "1.54" "0.01"
check_numeric_approx "weighted row3 (1.12)" "$OUTPUT" "1.12" "0.01"

echo ""
echo "=== Test 4: Weight count mismatch ==="
OUTPUT=$(mlpipe ensemble create bad_weights --models linear_v1,ens_b --weights 0.5 2>&1)
EXIT=$?
check_exit_code "weight mismatch exits 1" "$EXIT" "1"
check "weight mismatch error" "$OUTPUT" "weight count mismatch"

echo ""
echo "=== Test 5: Non-positive weight ==="
OUTPUT=$(mlpipe ensemble create zero_w --models linear_v1,ens_b --weights 0.5,0.0 2>&1)
EXIT=$?
check_exit_code "zero weight exits 1" "$EXIT" "1"
check "zero weight error" "$OUTPUT" "weights must be positive"

echo ""
echo "=== Test 6: Ensemble info nonexistent ==="
OUTPUT=$(mlpipe ensemble info nonexistent_ens 2>&1)
EXIT=$?
check_exit_code "info nonexistent exits 1" "$EXIT" "1"
check "info nonexistent error" "$OUTPUT" "ensemble not found"

echo ""
echo "=== Test 7: Regular ensemble defaults to equal weights ==="
OUTPUT=$(mlpipe ensemble create unweighted --models linear_v1,ens_b 2>&1)
EXIT=$?
check_exit_code "unweighted create exits 0" "$EXIT" "0"
OUTPUT=$(cat /app/models/ensembles/unweighted.json 2>&1)
check "unweighted config stores weights field" "$OUTPUT" "\"weights\""
check "unweighted config stores default weight" "$OUTPUT" "1"
OUTPUT=$(mlpipe ensemble run unweighted --input /tmp/ens8_test.csv --format json 2>&1)
EXIT=$?
check_exit_code "unweighted run exits 0" "$EXIT" "0"
# equal weights => average of 0.1 and 2.1 is 1.1; average of 0.7 and 2.1 is 1.4
check_numeric_approx "unweighted row1 (1.1)" "$OUTPUT" "1.1" "0.01"
check_numeric_approx "unweighted row3 (1.4)" "$OUTPUT" "1.4" "0.01"

# Cleanup
mlpipe ensemble remove weighted_test 2>/dev/null
mlpipe ensemble remove unweighted 2>/dev/null
remove_model_entry ens_b
rm -rf /app/models/ens_b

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
echo "=============================="
echo "Results: $PASS/$TOTAL passed, $FAIL failed"
echo "=============================="
mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then
    echo "1" > /logs/verifier/reward.txt
else
    echo "0" > /logs/verifier/reward.txt
fi
