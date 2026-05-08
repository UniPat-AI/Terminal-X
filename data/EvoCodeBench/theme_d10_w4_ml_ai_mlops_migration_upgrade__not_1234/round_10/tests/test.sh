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

check_not_equal() {
    TOTAL=$((TOTAL + 1))
    local desc="$1"
    local actual="$2"
    local expected="$3"
    if [ "$actual" != "$expected" ]; then
        PASS=$((PASS + 1))
        echo "PASS: $desc"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $desc"
        echo "  Unexpected match: $actual"
    fi
}

registry_add() {
    go run /tmp/r10_registry_edit.go add "$1" "$2" "$3" "$4" "$5" >/dev/null
}

registry_remove() {
    go run /tmp/r10_registry_edit.go remove "$1" >/dev/null
}

cleanup() {
    registry_remove "$PRUNE_MODEL" 2>/dev/null || true
    rm -rf "/app/models/$PRUNE_MODEL" /tmp/bench_input.csv /tmp/r10_registry_edit.go
}

cd /app
if [ ! -f /usr/local/bin/mlpipe ] || [ "$(find . -name '*.go' -newer /usr/local/bin/mlpipe 2>/dev/null | head -1)" != "" ]; then
    go build -o /usr/local/bin/mlpipe . 2>/dev/null
fi

cat > /tmp/r10_registry_edit.go << 'EOF'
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

PRUNE_MODEL="round10_prune_test"
trap cleanup EXIT

rm -rf "/app/models/$PRUNE_MODEL"
cp -R /app/models/linear_v1 "/app/models/$PRUNE_MODEL"
rm -rf "/app/models/$PRUNE_MODEL/.checkpoints"
sed -i "s/^name=.*/name=$PRUNE_MODEL/" "/app/models/$PRUNE_MODEL/model.meta"
registry_add "$PRUNE_MODEL" "/app/models/$PRUNE_MODEL" "linear" "1" "2026-04-21"

cat > /tmp/bench_input.csv << 'EOF'
f1,f2,f3,f4
1.0,2.0,3.0,4.0
5.0,6.0,7.0,8.0
EOF

echo "=== Test 1: Benchmark explicit runs ==="
OUTPUT=$(mlpipe benchmark linear_v1 --input /tmp/bench_input.csv --runs 5 2>&1)
EXIT=$?
check_exit_code "benchmark exits 0" "$EXIT" "0"
check "benchmark header shows model, runs, rows" "$OUTPUT" "Benchmark: linear_v1 (5 runs, 2 rows per run)"
check "benchmark shows total time" "$OUTPUT" "Total time:"
check "benchmark shows avg per run" "$OUTPUT" "Avg per run:"
check "benchmark shows avg per row" "$OUTPUT" "Avg per row:"
check "benchmark shows throughput" "$OUTPUT" "Throughput:"
check "benchmark shows rows per second" "$OUTPUT" "rows/sec"

echo ""
echo "=== Test 2: Benchmark default runs ==="
OUTPUT=$(mlpipe benchmark linear_v1 --input /tmp/bench_input.csv 2>&1)
EXIT=$?
check_exit_code "benchmark default exits 0" "$EXIT" "0"
check "benchmark default uses 10 runs" "$OUTPUT" "Benchmark: linear_v1 (10 runs, 2 rows per run)"

echo ""
echo "=== Test 3: Benchmark nonexistent model ==="
OUTPUT=$(mlpipe benchmark nonexistent --input /tmp/bench_input.csv 2>&1)
EXIT=$?
check_exit_code "benchmark nonexistent exits 1" "$EXIT" "1"
check "benchmark nonexistent says not found" "$OUTPUT" "not found"

echo ""
echo "=== Test 4: Benchmark nonexistent input ==="
OUTPUT=$(mlpipe benchmark linear_v1 --input /tmp/r10_missing_input.csv 2>&1)
EXIT=$?
check_exit_code "benchmark missing input exits 1" "$EXIT" "1"
check "benchmark missing input says file not found" "$OUTPUT" "file not found"

echo ""
echo "=== Test 5: Prune dry-run ==="
BEFORE_DRY=$(cksum "/app/models/$PRUNE_MODEL/weights.bin" | awk '{print $1":"$2}')
OUTPUT=$(mlpipe prune "$PRUNE_MODEL" --threshold 0.25 --dry-run 2>&1)
EXIT=$?
AFTER_DRY=$(cksum "/app/models/$PRUNE_MODEL/weights.bin" | awk '{print $1":"$2}')
check_exit_code "prune dry-run exits 0" "$EXIT" "0"
check "prune dry-run header" "$OUTPUT" "Pruning '$PRUNE_MODEL' (threshold=0.25)"
check "prune dry-run shows total weights" "$OUTPUT" "Total weights:  4"
check "prune dry-run shows pruned count" "$OUTPUT" "Pruned:         1 (25.0%)"
check "prune dry-run shows new sparsity" "$OUTPUT" "New sparsity:   25.0%"
check "prune dry-run says no changes made" "$OUTPUT" "dry run - no changes made"
check_equal "prune dry-run keeps weights.bin unchanged" "$AFTER_DRY" "$BEFORE_DRY"
if [ ! -d "/app/models/$PRUNE_MODEL/.checkpoints/pre-prune" ]; then
    PASS=$((PASS + 1))
    TOTAL=$((TOTAL + 1))
    echo "PASS: prune dry-run does not create checkpoint"
else
    FAIL=$((FAIL + 1))
    TOTAL=$((TOTAL + 1))
    echo "FAIL: prune dry-run does not create checkpoint"
fi

echo ""
echo "=== Test 6: Prune actual ==="
BEFORE_PRUNE="$BEFORE_DRY"
OUTPUT=$(mlpipe prune "$PRUNE_MODEL" --threshold 0.25 2>&1)
EXIT=$?
AFTER_PRUNE=$(cksum "/app/models/$PRUNE_MODEL/weights.bin" | awk '{print $1":"$2}')
CHECKPOINT_PATH="/app/models/$PRUNE_MODEL/.checkpoints/pre-prune/weights.bin"
check_exit_code "prune exits 0" "$EXIT" "0"
check "prune header" "$OUTPUT" "Pruning '$PRUNE_MODEL' (threshold=0.25)"
check "prune shows total weights" "$OUTPUT" "Total weights:  4"
check "prune shows pruned count" "$OUTPUT" "Pruned:         1 (25.0%)"
check "prune shows new sparsity" "$OUTPUT" "New sparsity:   25.0%"
check_not_contains "prune actual omits dry-run message" "$OUTPUT" "dry run - no changes made"
check_not_equal "prune actual rewrites weights.bin" "$AFTER_PRUNE" "$BEFORE_PRUNE"
if [ -f "$CHECKPOINT_PATH" ]; then
    TOTAL=$((TOTAL + 1))
    PASS=$((PASS + 1))
    echo "PASS: prune actual creates pre-prune checkpoint"
else
    TOTAL=$((TOTAL + 1))
    FAIL=$((FAIL + 1))
    echo "FAIL: prune actual creates pre-prune checkpoint"
fi
if [ -f "$CHECKPOINT_PATH" ]; then
    CHECKPOINT_SUM=$(cksum "$CHECKPOINT_PATH" | awk '{print $1":"$2}')
    check_equal "checkpoint stores pre-prune weights" "$CHECKPOINT_SUM" "$BEFORE_PRUNE"
fi

echo ""
echo "=== Test 7: Prune threshold must be positive ==="
OUTPUT=$(mlpipe prune "$PRUNE_MODEL" --threshold 0 2>&1)
EXIT=$?
check_exit_code "prune zero threshold exits 1" "$EXIT" "1"
check "prune zero threshold error" "$OUTPUT" "threshold must be positive"

echo ""
echo "=== Test 8: Prune nonexistent model ==="
OUTPUT=$(mlpipe prune nonexistent --threshold 0.1 2>&1)
EXIT=$?
check_exit_code "prune nonexistent exits 1" "$EXIT" "1"
check "prune nonexistent says not found" "$OUTPUT" "not found"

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
echo "=============================="
echo "Results: $PASS/$TOTAL passed, $FAIL failed"
echo "=============================="
mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then
    echo "1" > /logs/verifier/reward.txt
else
    echo "0" > /logs/verifier/reward.txt
fi
