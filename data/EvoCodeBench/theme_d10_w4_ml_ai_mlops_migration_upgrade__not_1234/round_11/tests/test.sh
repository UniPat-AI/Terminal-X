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

check_line_numeric_approx() {
    TOTAL=$((TOTAL + 1))
    local desc="$1"
    local output="$2"
    local pattern="$3"
    local target="$4"
    local tolerance="$5"
    local lines
    lines=$(printf '%s\n' "$output" | grep -iF "$pattern" || true)
    if [ -z "$lines" ]; then
        FAIL=$((FAIL + 1))
        echo "FAIL: $desc (missing line containing: $pattern)"
        echo "  Got: $output"
        return
    fi
    local found
    found=$(printf '%s\n' "$lines" | grep -oE "[-]?[0-9]+(\.[0-9]+)?" | while read -r val; do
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
        echo "  Matching lines: $lines"
    fi
}

registry_add() {
    go run /tmp/r11_registry_edit.go add "$1" "$2" "$3" "$4" "$5" >/dev/null
}

registry_remove() {
    go run /tmp/r11_registry_edit.go remove "$1" >/dev/null
}

write_weights() {
    go run /tmp/r11_make_weights.go "$1" "$2" "$3" "$4" "$5" "$6" "$7" >/dev/null
}

cleanup() {
    registry_remove "$ENS_MODEL_A" 2>/dev/null || true
    registry_remove "$ENS_MODEL_B" 2>/dev/null || true
    registry_remove "$PRUNE_MODEL" 2>/dev/null || true
    rm -rf "/app/models/$ENS_MODEL_A" "/app/models/$ENS_MODEL_B" "/app/models/$PRUNE_MODEL"
    rm -f "/app/models/ensembles/$ENS_NAME.json"
    rm -f /tmp/r11_registry_edit.go /tmp/r11_make_weights.go
    rm -f /tmp/r11_explain_linear.csv /tmp/r11_ensemble.csv
}

cd /app
if [ ! -f /usr/local/bin/mlpipe ] || [ "$(find . -name '*.go' -newer /usr/local/bin/mlpipe 2>/dev/null | head -1)" != "" ]; then
    go build -o /usr/local/bin/mlpipe . 2>/dev/null
fi

cat > /tmp/r11_registry_edit.go <<'EOF_REG'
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
EOF_REG

cat > /tmp/r11_make_weights.go <<'EOF_W'
package main

import (
	"encoding/binary"
	"os"
	"strconv"
	"strings"
)

func parseList(s string) []float64 {
	if s == "" {
		return nil
	}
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

ENS_MODEL_A="round11_ens_a"
ENS_MODEL_B="round11_ens_b"
PRUNE_MODEL="round11_prune_model"
ENS_NAME="round11_order_check"
trap cleanup EXIT

mkdir -p /app/models/ensembles
rm -f "/app/models/ensembles/$ENS_NAME.json"
rm -rf "/app/models/$ENS_MODEL_A" "/app/models/$ENS_MODEL_B" "/app/models/$PRUNE_MODEL"
registry_remove "$ENS_MODEL_A" 2>/dev/null || true
registry_remove "$ENS_MODEL_B" 2>/dev/null || true
registry_remove "$PRUNE_MODEL" 2>/dev/null || true

mkdir -p "/app/models/$ENS_MODEL_A"
cat > "/app/models/$ENS_MODEL_A/model.meta" <<EOF_A
name=$ENS_MODEL_A
type=linear
version=1
created=2026-04-21
features=4
outputs=1
description=First ensemble model with neutral postprocess
EOF_A
cat > "/app/models/$ENS_MODEL_A/pipeline.cfg" <<'EOF_A2'
[preprocess]
normalize=false
scale_range=0.0,1.0
missing_strategy=zero

[postprocess]
round_digits=4
clip_min=-100.0
clip_max=100.0
EOF_A2
write_weights "/app/models/$ENS_MODEL_A/weights.bin" "1" "0" "4" "1" "1.0,0.0,0.0,0.0" "0.0"
registry_add "$ENS_MODEL_A" "/app/models/$ENS_MODEL_A" "linear" "1" "2026-04-21"

mkdir -p "/app/models/$ENS_MODEL_B"
cat > "/app/models/$ENS_MODEL_B/model.meta" <<EOF_B
name=$ENS_MODEL_B
type=linear
version=1
created=2026-04-21
features=4
outputs=1
format_version=2
description=Second ensemble model with sigmoid activation and clipping
EOF_B
cat > "/app/models/$ENS_MODEL_B/pipeline.cfg" <<'EOF_B2'
[preprocess]
normalize=true
scale_range=0.0,1.0
missing_strategy=zero

[postprocess]
round_digits=4
clip_min=-100.0
clip_max=0.5
EOF_B2
write_weights "/app/models/$ENS_MODEL_B/weights.bin" "2" "1" "4" "1" "1.0,0.0,0.0,0.0" "0.0"
registry_add "$ENS_MODEL_B" "/app/models/$ENS_MODEL_B" "linear" "1" "2026-04-21"

cat > "/app/models/ensembles/$ENS_NAME.json" <<EOF_E
{
  "name": "$ENS_NAME",
  "models": ["$ENS_MODEL_A", "$ENS_MODEL_B"],
  "strategy": "average",
  "weights": [1.0, 1.0],
  "created": "2026-04-21"
}
EOF_E

cp -R /app/models/linear_v1 "/app/models/$PRUNE_MODEL"
rm -rf "/app/models/$PRUNE_MODEL/.checkpoints"
sed -i "s/^name=.*/name=$PRUNE_MODEL/" "/app/models/$PRUNE_MODEL/model.meta"
registry_add "$PRUNE_MODEL" "/app/models/$PRUNE_MODEL" "linear" "1" "2026-04-21"

cat > /tmp/r11_explain_linear.csv <<'EOF_X'
f1,f2,f3,f4
1.0,2.0,3.0,4.0
5.0,6.0,7.0,8.0
EOF_X

cat > /tmp/r11_ensemble.csv <<'EOF_Y'
f1,f2,f3,f4
0.0,0.0,0.0,0.0
10.0,0.0,0.0,0.0
EOF_Y

echo "=== Test 1: Explain default row ==="
OUTPUT=$(mlpipe explain linear_v1 --input /tmp/r11_explain_linear.csv 2>&1)
EXIT=$?
check_exit_code "explain default exits 0" "$EXIT" "0"
check "explain defaults to row 1" "$OUTPUT" "Explaining prediction for row 1:"
check "explain shows input" "$OUTPUT" "Input:"
check "explain shows preprocessed values" "$OUTPUT" "Preprocessed:"
check "explain shows computation section" "$OUTPUT" "Computation:"
check "explain shows raw output label" "$OUTPUT" "raw output"
check_line_numeric_approx "explain raw output is 0.1" "$OUTPUT" "raw output" "0.1" "0.0001"
check_numeric_approx "explain preserves negative weight sign" "$OUTPUT" "-0.3" "0.0001"
check "explain shows final output label" "$OUTPUT" "Final output:"
check_line_numeric_approx "explain final output is 0.1" "$OUTPUT" "Final output:" "0.1" "0.0001"

echo ""
echo "=== Test 2: Explain specific row ==="
OUTPUT=$(mlpipe explain linear_v1 --input /tmp/r11_explain_linear.csv --row 2 2>&1)
EXIT=$?
check_exit_code "explain row 2 exits 0" "$EXIT" "0"
check "explain row 2 header" "$OUTPUT" "Explaining prediction for row 2:"
check "explain row 2 final output label" "$OUTPUT" "Final output:"
check_line_numeric_approx "explain row 2 final output is 1.3" "$OUTPUT" "Final output:" "1.3" "0.0001"

echo ""
echo "=== Test 3: Explain activation and postprocess ==="
OUTPUT=$(mlpipe explain "$ENS_MODEL_B" --input /tmp/r11_ensemble.csv --row 2 2>&1)
EXIT=$?
check_exit_code "explain activated model exits 0" "$EXIT" "0"
check "explain activated model shows row 2" "$OUTPUT" "Explaining prediction for row 2:"
check "explain activated model shows preprocessed label" "$OUTPUT" "Preprocessed:"
check_line_numeric_approx "explain activated model shows normalized feature" "$OUTPUT" "Preprocessed:" "1" "0.0001"
check "explain activated model shows raw output label" "$OUTPUT" "raw output"
check_line_numeric_approx "explain activated model raw output is 1" "$OUTPUT" "raw output" "1" "0.0001"
check "explain activated model shows sigmoid activation label" "$OUTPUT" "activation(sigmoid)"
check_line_numeric_approx "explain activated model sigmoid output is about 0.7311" "$OUTPUT" "activation(sigmoid)" "0.7311" "0.001"
check "explain activated model shows final output label" "$OUTPUT" "Final output:"
check_line_numeric_approx "explain activated model final output is clipped to 0.5" "$OUTPUT" "Final output:" "0.5" "0.0001"

echo ""
echo "=== Test 4: Explain row out of range ==="
OUTPUT=$(mlpipe explain linear_v1 --input /tmp/r11_explain_linear.csv --row 99 2>&1)
EXIT=$?
check_exit_code "explain row out of range exits 1" "$EXIT" "1"
check "explain row out of range error" "$OUTPUT" "row out of range"

echo ""
echo "=== Test 5: Explain nonexistent model ==="
OUTPUT=$(mlpipe explain nonexistent --input /tmp/r11_explain_linear.csv 2>&1)
EXIT=$?
check_exit_code "explain nonexistent exits 1" "$EXIT" "1"
check "explain nonexistent says not found" "$OUTPUT" "not found"

echo ""
echo "=== Test 6: Profile reflects pruning ==="
OUTPUT=$(mlpipe profile "$PRUNE_MODEL" 2>&1)
EXIT=$?
check_exit_code "profile before prune exits 0" "$EXIT" "0"
check "profile before prune shows 0 sparsity" "$OUTPUT" "0.0%"

OUTPUT=$(mlpipe prune "$PRUNE_MODEL" --threshold 0.25 2>&1)
EXIT=$?
check_exit_code "prune exits 0" "$EXIT" "0"
check "prune reports one weight removed" "$OUTPUT" "Pruned:         1 (25.0%)"

OUTPUT=$(mlpipe profile "$PRUNE_MODEL" 2>&1)
EXIT=$?
check_exit_code "profile after prune exits 0" "$EXIT" "0"
check "profile after prune shows updated sparsity" "$OUTPUT" "25.0%"

echo ""
echo "=== Test 7: Ensemble run uses per-model preprocess/activation and postprocess-once ==="
OUTPUT=$(mlpipe ensemble run "$ENS_NAME" --input /tmp/r11_ensemble.csv --format json 2>&1)
EXIT=$?
check_exit_code "ensemble run exits 0" "$EXIT" "0"
check_numeric_approx "ensemble row 1 average is 0.25" "$OUTPUT" "0.25" "0.001"
check_numeric_approx "ensemble row 2 uses raw activated output before final postprocess" "$OUTPUT" "5.3655" "0.01"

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
echo "=============================="
echo "Results: $PASS/$TOTAL passed, $FAIL failed"
echo "=============================="
mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then
    echo "1" > /logs/verifier/reward.txt
else
    echo "0" > /logs/verifier/reward.txt
fi
