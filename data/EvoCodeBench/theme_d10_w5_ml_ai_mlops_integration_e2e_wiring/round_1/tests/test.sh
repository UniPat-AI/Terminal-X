#!/bin/bash
# Test suite for mlpipe ML Pipeline Orchestrator
# Runs all tests and writes reward to /logs/verifier/reward.txt

PASS=0
FAIL=0
TOTAL=0

check() {
    local desc="$1"
    local actual="$2"
    TOTAL=$((TOTAL+1))
    if [ "$actual" = "0" ]; then
        PASS=$((PASS+1))
        echo "PASS: $desc"
    else
        FAIL=$((FAIL+1))
        echo "FAIL: $desc"
    fi
}

# Build if needed
cd /app
if [ ! -f mlpipe ]; then
    go build -o mlpipe ./... 2>&1
    if [ $? -ne 0 ]; then
        echo "FAIL: Build failed"
        mkdir -p /logs/verifier
        echo "0.0" > /logs/verifier/reward.txt
        exit 0
    fi
fi

# Clean state
rm -rf /app/.mlpipe
mkdir -p /tmp/mlpipe_test

###############################################
# Create test data
###############################################

cat > /tmp/mlpipe_test/classify.csv << 'CSVEOF'
f1,f2,f3,category,label
1.0,2.0,10,A,0
2.0,3.0,20,B,0
3.0,4.0,30,A,1
4.0,5.0,40,C,1
5.0,6.0,50,B,1
6.0,7.0,60,A,1
7.0,8.0,70,C,0
8.0,9.0,80,B,1
9.0,10.0,90,A,1
10.0,11.0,100,C,1
CSVEOF

cat > /tmp/mlpipe_test/regression.csv << 'CSVEOF'
x,y
1,3
2,5
3,7
4,9
5,11
6,13
7,15
8,17
9,19
10,21
CSVEOF

cat > /tmp/mlpipe_test/small_class.csv << 'CSVEOF'
a,b,target
1,1,0
2,2,0
3,3,0
10,10,1
11,11,1
12,12,1
CSVEOF

###############################################
# Test 1: Validate valid pipeline
###############################################
cat > /tmp/mlpipe_test/valid.json << 'EOF'
{
  "pipeline": {"name": "valid-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/classify.csv"}},
    {"name": "transform", "type": "transform", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"operations": [{"op": "zscore", "columns": ["f1"]}]}}
  ]
}
EOF

OUTPUT=$(/app/mlpipe validate /tmp/mlpipe_test/valid.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['valid']==True, f'expected valid=True, got {d}'
print(0)
" 2>/dev/null || echo 1)
check "Validate: valid pipeline returns valid=true" "$RESULT"

###############################################
# Test 2: Validate pipeline with cycle
###############################################
cat > /tmp/mlpipe_test/cycle.json << 'EOF'
{
  "pipeline": {"name": "cycle-test"},
  "stages": [
    {"name": "a", "type": "transform", "depends_on": ["b"], "params": {"operations": []}},
    {"name": "b", "type": "transform", "depends_on": ["a"], "params": {"operations": []}}
  ]
}
EOF

OUTPUT=$(/app/mlpipe validate /tmp/mlpipe_test/cycle.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['valid']==False, 'expected valid=False'
found_cycle=any('cycle' in e.lower() for e in d.get('errors',[]))
assert found_cycle, f'expected cycle error, got {d[\"errors\"]}'
print(0)
" 2>/dev/null || echo 1)
check "Validate: cycle detected" "$RESULT"

###############################################
# Test 3: Validate missing dependency
###############################################
cat > /tmp/mlpipe_test/missing_dep.json << 'EOF'
{
  "pipeline": {"name": "missing-dep"},
  "stages": [
    {"name": "a", "type": "transform", "depends_on": ["nonexistent"], "params": {"operations": []}}
  ]
}
EOF

OUTPUT=$(/app/mlpipe validate /tmp/mlpipe_test/missing_dep.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['valid']==False
assert len(d['errors'])>0
print(0)
" 2>/dev/null || echo 1)
check "Validate: missing dependency" "$RESULT"

###############################################
# Test 4: Validate duplicate stage names
###############################################
cat > /tmp/mlpipe_test/dup.json << 'EOF'
{
  "pipeline": {"name": "dup-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/x.csv"}},
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/y.csv"}}
  ]
}
EOF

OUTPUT=$(/app/mlpipe validate /tmp/mlpipe_test/dup.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['valid']==False
assert any('duplicate' in e.lower() for e in d.get('errors',[]))
print(0)
" 2>/dev/null || echo 1)
check "Validate: duplicate stage names" "$RESULT"

###############################################
# Test 5: Validate unknown stage type
###############################################
cat > /tmp/mlpipe_test/unknown_type.json << 'EOF'
{
  "pipeline": {"name": "unknown-type"},
  "stages": [
    {"name": "x", "type": "magic-stage", "depends_on": [], "params": {}}
  ]
}
EOF

OUTPUT=$(/app/mlpipe validate /tmp/mlpipe_test/unknown_type.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['valid']==False
assert any('unknown' in e.lower() or 'type' in e.lower() for e in d.get('errors',[]))
print(0)
" 2>/dev/null || echo 1)
check "Validate: unknown stage type" "$RESULT"

###############################################
# Test 6: Run data-source pipeline
###############################################
cat > /tmp/mlpipe_test/load_only.json << 'EOF'
{
  "pipeline": {"name": "load-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/classify.csv"}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/load_only.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success', f'pipeline failed: {d}'
assert d['stages']['load']['status']=='success'
arts=d['artifacts']
assert len(arts)>0, 'no artifacts'
art=list(arts.values())[0]
assert art['type']=='dataset'
assert art['summary']['rows']==10
assert art['summary']['columns']==5
print(0)
" 2>/dev/null || echo 1)
check "Run: data-source loads CSV correctly" "$RESULT"

###############################################
# Test 7: Z-score transform
###############################################
cat > /tmp/mlpipe_test/zscore_data.csv << 'CSVEOF'
val
10
20
30
40
50
CSVEOF

cat > /tmp/mlpipe_test/zscore_pipe.json << 'EOF'
{
  "pipeline": {"name": "zscore-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/zscore_data.csv"}},
    {"name": "t", "type": "transform", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"operations": [{"op": "zscore", "columns": ["val"]}]}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/zscore_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success', f'failed: {d}'
# zscore of [10,20,30,40,50]: mean=30, std=sqrt(200)=14.142
# zscore(10) = (10-30)/14.142 = -1.414
# Just check pipeline succeeded and artifact has 5 rows
arts=d['artifacts']
t_arts = [a for a in arts.values() if a['stage']=='t']
assert len(t_arts)>0
assert t_arts[0]['summary']['rows']==5
print(0)
" 2>/dev/null || echo 1)
check "Run: z-score transform" "$RESULT"

###############################################
# Test 8: One-hot encoding
###############################################
cat > /tmp/mlpipe_test/onehot_data.csv << 'CSVEOF'
id,color,value
1,red,10
2,blue,20
3,green,30
4,red,40
CSVEOF

cat > /tmp/mlpipe_test/onehot_pipe.json << 'EOF'
{
  "pipeline": {"name": "onehot-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/onehot_data.csv"}},
    {"name": "t", "type": "transform", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"operations": [{"op": "onehot", "columns": ["color"]}]}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/onehot_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success', f'failed: {d}'
t_arts=[a for a in d['artifacts'].values() if a['stage']=='t']
assert len(t_arts)>0
cols=t_arts[0]['summary']['column_names']
# original: id, color, value -> after onehot: id, color_blue, color_green, color_red, value
assert 'color_blue' in cols, f'missing color_blue in {cols}'
assert 'color_green' in cols, f'missing color_green in {cols}'
assert 'color_red' in cols, f'missing color_red in {cols}'
assert 'color' not in cols, f'original color column should be removed'
print(0)
" 2>/dev/null || echo 1)
check "Run: one-hot encoding creates correct columns" "$RESULT"

###############################################
# Test 9: Min-max scaling
###############################################
cat > /tmp/mlpipe_test/minmax_pipe.json << 'EOF'
{
  "pipeline": {"name": "minmax-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/zscore_data.csv"}},
    {"name": "t", "type": "transform", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"operations": [{"op": "minmax", "columns": ["val"], "min": 0, "max": 1}]}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/minmax_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success'
print(0)
" 2>/dev/null || echo 1)
check "Run: min-max scaling" "$RESULT"

###############################################
# Test 10: Label encoding
###############################################
cat > /tmp/mlpipe_test/label_pipe.json << 'EOF'
{
  "pipeline": {"name": "label-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/onehot_data.csv"}},
    {"name": "t", "type": "transform", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"operations": [{"op": "label_encode", "columns": ["color"]}]}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/label_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success'
print(0)
" 2>/dev/null || echo 1)
check "Run: label encoding" "$RESULT"

###############################################
# Test 11: Window aggregation
###############################################
cat > /tmp/mlpipe_test/window_pipe.json << 'EOF'
{
  "pipeline": {"name": "window-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/zscore_data.csv"}},
    {"name": "t", "type": "transform", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"operations": [{"op": "window_agg", "column": "val", "window": 3, "agg": "mean"}]}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/window_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success'
t_arts=[a for a in d['artifacts'].values() if a['stage']=='t']
assert len(t_arts)>0
cols=t_arts[0]['summary']['column_names']
assert 'val_mean_w3' in cols, f'missing val_mean_w3 in {cols}'
print(0)
" 2>/dev/null || echo 1)
check "Run: window aggregation creates column" "$RESULT"

###############################################
# Test 12: Data split with correct sizes
###############################################
cat > /tmp/mlpipe_test/split_pipe.json << 'EOF'
{
  "pipeline": {"name": "split-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/classify.csv"}},
    {"name": "split", "type": "split", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"ratio": 0.8, "seed": 42}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/split_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success'
arts=d['artifacts']
train_art=[a for a in arts.values() if a['port']=='train']
test_art=[a for a in arts.values() if a['port']=='test']
assert len(train_art)==1, 'missing train artifact'
assert len(test_art)==1, 'missing test artifact'
assert train_art[0]['summary']['rows']==8, f'train rows={train_art[0][\"summary\"][\"rows\"]}, expected 8'
assert test_art[0]['summary']['rows']==2, f'test rows={test_art[0][\"summary\"][\"rows\"]}, expected 2'
print(0)
" 2>/dev/null || echo 1)
check "Run: data split with 80/20 ratio" "$RESULT"

###############################################
# Test 13: Linear regression on y=2x+1
###############################################
cat > /tmp/mlpipe_test/linreg_pipe.json << 'EOF'
{
  "pipeline": {"name": "linreg-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/regression.csv"}},
    {"name": "train", "type": "train", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"algorithm": "linear-regression", "target": "y", "features": ["x"], "hyperparams": {}}},
    {"name": "eval", "type": "evaluate", "depends_on": ["train", "load"], "inputs": {"model": "train.model", "data": "load.data"}, "params": {"metrics": ["mse", "r2", "mae"]}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/linreg_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success', f'pipeline failed: {d}'
report_arts=[a for a in d['artifacts'].values() if a['type']=='report']
assert len(report_arts)>0, 'no report artifact'
metrics=report_arts[0]['summary']['metrics']
# y=2x+1 is perfectly linear, R2 should be very close to 1
r2=float(metrics['r2'])
assert r2>0.99, f'R2={r2}, expected > 0.99 for perfect linear data'
mse_val=float(metrics['mse'])
assert mse_val<0.1, f'MSE={mse_val}, expected < 0.1'
print(0)
" 2>/dev/null || echo 1)
check "Run: linear regression R2 > 0.99 on y=2x+1" "$RESULT"

###############################################
# Test 14: KNN k=1 accuracy on training data
###############################################
cat > /tmp/mlpipe_test/knn_pipe.json << 'EOF'
{
  "pipeline": {"name": "knn-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/small_class.csv"}},
    {"name": "train", "type": "train", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"algorithm": "knn", "target": "target", "features": ["a", "b"], "hyperparams": {"k": 1}}},
    {"name": "eval", "type": "evaluate", "depends_on": ["train", "load"], "inputs": {"model": "train.model", "data": "load.data"}, "params": {"metrics": ["accuracy", "precision", "recall", "f1"]}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/knn_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success', f'pipeline failed: {d}'
report_arts=[a for a in d['artifacts'].values() if a['type']=='report']
assert len(report_arts)>0
metrics=report_arts[0]['summary']['metrics']
acc=float(metrics['accuracy'])
assert acc==1.0, f'KNN k=1 accuracy={acc}, expected 1.0 on training data'
print(0)
" 2>/dev/null || echo 1)
check "Run: KNN k=1 perfect accuracy on training data" "$RESULT"

###############################################
# Test 15: Decision tree classification
###############################################
cat > /tmp/mlpipe_test/tree_pipe.json << 'EOF'
{
  "pipeline": {"name": "tree-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/small_class.csv"}},
    {"name": "train", "type": "train", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"algorithm": "decision-tree", "target": "target", "features": ["a", "b"], "hyperparams": {"max_depth": 5}}},
    {"name": "eval", "type": "evaluate", "depends_on": ["train", "load"], "inputs": {"model": "train.model", "data": "load.data"}, "params": {"metrics": ["accuracy"]}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/tree_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success', f'failed: {d}'
report_arts=[a for a in d['artifacts'].values() if a['type']=='report']
assert len(report_arts)>0
acc=float(report_arts[0]['summary']['metrics']['accuracy'])
assert acc>=0.8, f'Decision tree accuracy={acc}, expected >= 0.8'
print(0)
" 2>/dev/null || echo 1)
check "Run: decision tree accuracy >= 0.8" "$RESULT"

###############################################
# Test 16: Logistic regression
###############################################
cat > /tmp/mlpipe_test/logistic_pipe.json << 'EOF'
{
  "pipeline": {"name": "logistic-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/small_class.csv"}},
    {"name": "train", "type": "train", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"algorithm": "logistic-regression", "target": "target", "features": ["a", "b"], "hyperparams": {"learning_rate": 0.01, "epochs": 2000}}},
    {"name": "eval", "type": "evaluate", "depends_on": ["train", "load"], "inputs": {"model": "train.model", "data": "load.data"}, "params": {"metrics": ["accuracy", "confusion_matrix"]}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/logistic_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success', f'failed: {d}'
report_arts=[a for a in d['artifacts'].values() if a['type']=='report']
assert len(report_arts)>0
metrics=report_arts[0]['summary']['metrics']
assert 'confusion_matrix' in metrics, 'missing confusion_matrix'
cm=metrics['confusion_matrix']
assert 'tp' in cm and 'fp' in cm and 'tn' in cm and 'fn' in cm, f'bad confusion_matrix: {cm}'
print(0)
" 2>/dev/null || echo 1)
check "Run: logistic regression with confusion matrix" "$RESULT"

###############################################
# Test 17: Full pipeline end-to-end
###############################################
cat > /tmp/mlpipe_test/full_pipe.json << 'EOF'
{
  "pipeline": {"name": "full-pipeline"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/classify.csv"}},
    {"name": "transform", "type": "transform", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"operations": [{"op": "label_encode", "columns": ["category"]}, {"op": "minmax", "columns": ["f1", "f2", "f3"], "min": 0, "max": 1}]}},
    {"name": "split", "type": "split", "depends_on": ["transform"], "inputs": {"data": "transform.data"}, "params": {"ratio": 0.8, "seed": 42}},
    {"name": "train", "type": "train", "depends_on": ["split"], "inputs": {"data": "split.train"}, "params": {"algorithm": "knn", "target": "label", "features": ["f1", "f2", "f3", "category"], "hyperparams": {"k": 3}}},
    {"name": "eval", "type": "evaluate", "depends_on": ["train", "split"], "inputs": {"model": "train.model", "data": "split.test"}, "params": {"metrics": ["accuracy", "precision", "recall", "f1"]}},
    {"name": "register", "type": "register", "depends_on": ["train", "eval"], "inputs": {"model": "train.model", "report": "eval.report"}, "params": {"model_name": "classifier-v1", "tags": ["test", "knn"], "stage": "staging"}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/full_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success', f'pipeline status={d[\"status\"]}'
assert d['pipeline']=='full-pipeline'
for stage in ['load','transform','split','train','eval','register']:
    assert stage in d['stages'], f'missing stage {stage}'
    assert d['stages'][stage]['status']=='success', f'stage {stage} failed: {d[\"stages\"][stage]}'
# Check we have various artifact types
types_found=set(a['type'] for a in d['artifacts'].values())
assert 'dataset' in types_found, f'no dataset artifact, types={types_found}'
assert 'model' in types_found, f'no model artifact, types={types_found}'
assert 'report' in types_found, f'no report artifact, types={types_found}'
assert 'entry' in types_found, f'no entry artifact, types={types_found}'
print(0)
" 2>/dev/null || echo 1)
check "Run: full end-to-end pipeline succeeds" "$RESULT"

###############################################
# Test 18: Failed stage skips downstream
###############################################
cat > /tmp/mlpipe_test/fail_pipe.json << 'EOF'
{
  "pipeline": {"name": "fail-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/nonexistent.csv"}},
    {"name": "transform", "type": "transform", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"operations": []}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/fail_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='failed', f'expected failed status'
assert d['stages']['load']['status']=='failed', 'load should fail'
assert d['stages']['transform']['status']=='skipped', 'transform should be skipped'
print(0)
" 2>/dev/null || echo 1)
check "Run: failed stage causes downstream to skip" "$RESULT"

###############################################
# Test 19: Parameter substitution
###############################################
cat > /tmp/mlpipe_test/param_pipe.json << 'EOF'
{
  "pipeline": {"name": "param-test", "params": {"data_path": "/tmp/mlpipe_test/regression.csv"}},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "${data_path}"}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/param_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success', f'param substitution failed: {d}'
print(0)
" 2>/dev/null || echo 1)
check "Run: parameter substitution works" "$RESULT"

###############################################
# Test 20: CLI param override
###############################################
rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/param_pipe.json --param data_path=/tmp/mlpipe_test/classify.csv 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success'
# Should load classify.csv which has 10 rows, not regression.csv which has 10 rows too
# Both have 10 rows so just check success
print(0)
" 2>/dev/null || echo 1)
check "Run: CLI param override works" "$RESULT"

###############################################
# Test 21: Registry list (empty)
###############################################
rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe registry list 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert isinstance(d, list)
assert len(d)==0
print(0)
" 2>/dev/null || echo 1)
check "Registry: empty list initially" "$RESULT"

###############################################
# Test 22: Registry after pipeline run
###############################################
rm -rf /app/.mlpipe
/app/mlpipe run /tmp/mlpipe_test/full_pipe.json >/dev/null 2>/dev/null
OUTPUT=$(/app/mlpipe registry list 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert isinstance(d, list)
assert len(d)>=1, f'expected at least 1 entry, got {len(d)}'
entry=d[0]
assert entry['name']=='classifier-v1'
assert entry['version']==1
assert entry['stage']=='staging'
assert 'test' in entry['tags']
assert 'knn' in entry['tags']
print(0)
" 2>/dev/null || echo 1)
check "Registry: list shows registered model" "$RESULT"

###############################################
# Test 23: Registry info
###############################################
OUTPUT=$(/app/mlpipe registry info classifier-v1:1 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['name']=='classifier-v1'
assert d['version']==1
assert d['stage']=='staging'
assert 'registered_at' in d
print(0)
" 2>/dev/null || echo 1)
check "Registry: info returns model details" "$RESULT"

###############################################
# Test 24: Registry promote staging -> production
###############################################
OUTPUT=$(/app/mlpipe registry promote classifier-v1:1 production 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['success']==True, f'promote failed: {d}'
assert d['previous_stage']=='staging'
assert d['new_stage']=='production'
print(0)
" 2>/dev/null || echo 1)
check "Registry: promote staging to production" "$RESULT"

###############################################
# Test 25: Registry promote invalid (skip stage)
###############################################
# Register a new model in staging
rm -rf /app/.mlpipe
/app/mlpipe run /tmp/mlpipe_test/full_pipe.json >/dev/null 2>/dev/null
OUTPUT=$(/app/mlpipe registry promote classifier-v1:1 archived 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['success']==False, f'should fail: {d}'
print(0)
" 2>/dev/null || echo 1)
check "Registry: reject skipping stages (staging->archived)" "$RESULT"

###############################################
# Test 26: Registry compare
###############################################
# Run pipeline twice to create two versions
rm -rf /app/.mlpipe
/app/mlpipe run /tmp/mlpipe_test/full_pipe.json >/dev/null 2>/dev/null
/app/mlpipe run /tmp/mlpipe_test/full_pipe.json >/dev/null 2>/dev/null

OUTPUT=$(/app/mlpipe registry compare classifier-v1:1 classifier-v1:2 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['model_name']=='classifier-v1'
assert d['versions']==[1,2]
assert 'metrics_diff' in d
assert 'hyperparams_diff' in d
print(0)
" 2>/dev/null || echo 1)
check "Registry: compare two versions" "$RESULT"

###############################################
# Test 27: Registry list with filters
###############################################
OUTPUT=$(/app/mlpipe registry list --stage staging 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert isinstance(d, list)
for entry in d:
    assert entry['stage']=='staging', f'expected staging, got {entry[\"stage\"]}'
print(0)
" 2>/dev/null || echo 1)
check "Registry: list with stage filter" "$RESULT"

###############################################
# Test 28: Registry promote with rules
###############################################
cat > /tmp/mlpipe_test/rules_pipe.json << 'EOF'
{
  "pipeline": {"name": "rules-pipeline"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/small_class.csv"}},
    {"name": "train", "type": "train", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"algorithm": "knn", "target": "target", "features": ["a", "b"], "hyperparams": {"k": 1}}},
    {"name": "eval", "type": "evaluate", "depends_on": ["train", "load"], "inputs": {"model": "train.model", "data": "load.data"}, "params": {"metrics": ["accuracy", "f1"]}},
    {"name": "register", "type": "register", "depends_on": ["train", "eval"], "inputs": {"model": "train.model", "report": "eval.report"}, "params": {"model_name": "strict-model", "stage": "staging", "promotion_rules": {"production": {"accuracy": 0.99, "f1": 100.0}}}}
  ]
}
EOF

rm -rf /app/.mlpipe
/app/mlpipe run /tmp/mlpipe_test/rules_pipe.json >/dev/null 2>/dev/null
# Try to promote - should fail because f1 threshold is impossibly high
OUTPUT=$(/app/mlpipe registry promote strict-model:1 production 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['success']==False, f'should fail due to threshold: {d}'
print(0)
" 2>/dev/null || echo 1)
check "Registry: promotion rules enforce metric thresholds" "$RESULT"

###############################################
# Test 29: Lineage query
###############################################
rm -rf /app/.mlpipe
/app/mlpipe run /tmp/mlpipe_test/full_pipe.json >/dev/null 2>/dev/null

# Get artifact IDs from artifacts.json
RESULT=$(python3 -c "
import json,subprocess,sys
try:
    with open('/app/.mlpipe/artifacts.json') as f:
        arts=json.load(f)
    if not arts:
        print(1)
        sys.exit(0)
    aid=list(arts.keys())[0]
    out=subprocess.check_output(['/app/mlpipe','lineage',aid], stderr=subprocess.DEVNULL).decode()
    d=json.loads(out)
    assert 'artifact_id' in d
    assert 'lineage' in d
    assert isinstance(d['lineage'], list)
    assert len(d['lineage'])>0
    print(0)
except Exception as e:
    print(1, file=sys.stderr)
    print(str(e), file=sys.stderr)
    print(1)
" 2>/dev/null)
check "Lineage: query returns lineage chain" "$RESULT"

###############################################
# Test 30: Random forest training
###############################################
cat > /tmp/mlpipe_test/rf_pipe.json << 'EOF'
{
  "pipeline": {"name": "rf-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/small_class.csv"}},
    {"name": "train", "type": "train", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"algorithm": "random-forest", "target": "target", "features": ["a", "b"], "hyperparams": {"n_estimators": 10, "max_depth": 5}}},
    {"name": "eval", "type": "evaluate", "depends_on": ["train", "load"], "inputs": {"model": "train.model", "data": "load.data"}, "params": {"metrics": ["accuracy"]}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/rf_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success', f'failed: {d}'
report_arts=[a for a in d['artifacts'].values() if a['type']=='report']
assert len(report_arts)>0
acc=float(report_arts[0]['summary']['metrics']['accuracy'])
assert acc>=0.5, f'RF accuracy={acc}, expected >= 0.5'
print(0)
" 2>/dev/null || echo 1)
check "Run: random forest training" "$RESULT"

###############################################
# Test 31: Gradient boost training
###############################################
cat > /tmp/mlpipe_test/gb_pipe.json << 'EOF'
{
  "pipeline": {"name": "gb-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/regression.csv"}},
    {"name": "train", "type": "train", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"algorithm": "gradient-boost", "target": "y", "features": ["x"], "hyperparams": {"n_estimators": 50, "learning_rate": 0.1, "max_depth": 3}}},
    {"name": "eval", "type": "evaluate", "depends_on": ["train", "load"], "inputs": {"model": "train.model", "data": "load.data"}, "params": {"metrics": ["mse", "r2"]}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/gb_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success', f'failed: {d}'
report_arts=[a for a in d['artifacts'].values() if a['type']=='report']
assert len(report_arts)>0
r2=float(report_arts[0]['summary']['metrics']['r2'])
assert r2>0.8, f'GB R2={r2}, expected > 0.8'
print(0)
" 2>/dev/null || echo 1)
check "Run: gradient boost R2 > 0.8 on linear data" "$RESULT"

###############################################
# Test 32: Evaluation threshold pass/fail
###############################################
cat > /tmp/mlpipe_test/threshold_pipe.json << 'EOF'
{
  "pipeline": {"name": "threshold-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/small_class.csv"}},
    {"name": "train", "type": "train", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"algorithm": "knn", "target": "target", "features": ["a", "b"], "hyperparams": {"k": 1}}},
    {"name": "eval", "type": "evaluate", "depends_on": ["train", "load"], "inputs": {"model": "train.model", "data": "load.data"}, "params": {"metrics": ["accuracy", "f1"], "threshold": {"accuracy": 0.9, "f1": 0.9}}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/threshold_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success'
report_arts=[a for a in d['artifacts'].values() if a['type']=='report']
assert len(report_arts)>0
assert report_arts[0]['summary']['pass']==True, f'threshold should pass for KNN k=1'
print(0)
" 2>/dev/null || echo 1)
check "Run: evaluation threshold pass for KNN k=1" "$RESULT"

###############################################
# Test 33: Error on invalid file
###############################################
/app/mlpipe run /tmp/mlpipe_test/nonexistent.json 2>/tmp/mlpipe_test/err_output.txt
EXIT_CODE=$?
RESULT=$(python3 -c "
import json
try:
    with open('/tmp/mlpipe_test/err_output.txt') as f:
        d=json.load(f)
    assert 'error' in d
    print(0)
except:
    print(1)
" 2>/dev/null)
if [ "$EXIT_CODE" -ne 0 ] && [ "$RESULT" = "0" ]; then
    check "Error: invalid file returns JSON error on stderr" "0"
else
    check "Error: invalid file returns JSON error on stderr" "1"
fi

###############################################
# Test 34: Polynomial features
###############################################
cat > /tmp/mlpipe_test/poly_data.csv << 'CSVEOF'
a,b,y
1,2,5
2,3,13
3,4,25
CSVEOF

cat > /tmp/mlpipe_test/poly_pipe.json << 'EOF'
{
  "pipeline": {"name": "poly-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/poly_data.csv"}},
    {"name": "t", "type": "transform", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"operations": [{"op": "polynomial", "columns": ["a", "b"], "degree": 2}]}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/poly_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success'
t_arts=[a for a in d['artifacts'].values() if a['stage']=='t']
assert len(t_arts)>0
cols=t_arts[0]['summary']['column_names']
# Should have original a, b, y plus polynomial features
assert len(cols)>=6, f'expected >= 6 columns (a,b,y + a^2,a*b,b^2), got {len(cols)}: {cols}'
print(0)
" 2>/dev/null || echo 1)
check "Run: polynomial features generate correct columns" "$RESULT"

###############################################
# Test 35: Log transform
###############################################
cat > /tmp/mlpipe_test/log_pipe.json << 'EOF'
{
  "pipeline": {"name": "log-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/zscore_data.csv"}},
    {"name": "t", "type": "transform", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"operations": [{"op": "log", "columns": ["val"]}]}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/log_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success'
print(0)
" 2>/dev/null || echo 1)
check "Run: log transform on positive values" "$RESULT"

###############################################
# Test 36: Log transform fails on non-positive
###############################################
cat > /tmp/mlpipe_test/log_neg_data.csv << 'CSVEOF'
val
-1
2
3
CSVEOF

cat > /tmp/mlpipe_test/log_neg_pipe.json << 'EOF'
{
  "pipeline": {"name": "log-neg-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/log_neg_data.csv"}},
    {"name": "t", "type": "transform", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"operations": [{"op": "log", "columns": ["val"]}]}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/log_neg_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='failed', f'expected failed for log of negative'
print(0)
" 2>/dev/null || echo 1)
check "Run: log transform fails on negative values" "$RESULT"

###############################################
# Test 37: Auto-archive on production promotion
###############################################
rm -rf /app/.mlpipe
# Register two models
/app/mlpipe run /tmp/mlpipe_test/full_pipe.json >/dev/null 2>/dev/null
/app/mlpipe run /tmp/mlpipe_test/full_pipe.json >/dev/null 2>/dev/null
# Promote v1 to production
/app/mlpipe registry promote classifier-v1:1 production >/dev/null 2>/dev/null
# Promote v2 to production (should auto-archive v1)
/app/mlpipe registry promote classifier-v1:2 production >/dev/null 2>/dev/null

OUTPUT=$(/app/mlpipe registry info classifier-v1:1 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['stage']=='archived', f'v1 should be archived after v2 promoted to production, got {d[\"stage\"]}'
print(0)
" 2>/dev/null || echo 1)
check "Registry: auto-archive previous production model" "$RESULT"

###############################################
# Test 38: Topological execution order
###############################################
cat > /tmp/mlpipe_test/topo_pipe.json << 'EOF'
{
  "pipeline": {"name": "topo-test"},
  "stages": [
    {"name": "c", "type": "data-source", "depends_on": ["b"], "inputs": {"data": "b.data"}, "params": {"path": "/tmp/mlpipe_test/regression.csv"}},
    {"name": "a", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/regression.csv"}},
    {"name": "b", "type": "transform", "depends_on": ["a"], "inputs": {"data": "a.data"}, "params": {"operations": []}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/topo_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success', f'topo sort failed: {d}'
# All stages should succeed (a before b before c)
for s in ['a','b','c']:
    assert d['stages'][s]['status']=='success', f'stage {s} should succeed'
print(0)
" 2>/dev/null || echo 1)
check "Run: topological execution order respected" "$RESULT"

###############################################
# Test 39: Regression metrics (MSE, RMSE, MAE, R2, MAPE)
###############################################
cat > /tmp/mlpipe_test/regmetrics_pipe.json << 'EOF'
{
  "pipeline": {"name": "regmetrics-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/regression.csv"}},
    {"name": "train", "type": "train", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"algorithm": "linear-regression", "target": "y", "features": ["x"], "hyperparams": {}}},
    {"name": "eval", "type": "evaluate", "depends_on": ["train", "load"], "inputs": {"model": "train.model", "data": "load.data"}, "params": {"metrics": ["mse", "rmse", "mae", "r2", "mape"]}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/regmetrics_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success'
report_arts=[a for a in d['artifacts'].values() if a['type']=='report']
assert len(report_arts)>0
metrics=report_arts[0]['summary']['metrics']
for m in ['mse','rmse','mae','r2','mape']:
    assert m in metrics, f'missing metric {m}'
# For perfect linear data, all error metrics should be near 0
assert float(metrics['mse'])<1.0, f'MSE too high: {metrics[\"mse\"]}'
assert float(metrics['rmse'])<1.0, f'RMSE too high: {metrics[\"rmse\"]}'
assert float(metrics['mae'])<1.0, f'MAE too high: {metrics[\"mae\"]}'
print(0)
" 2>/dev/null || echo 1)
check "Run: all regression metrics computed correctly" "$RESULT"

###############################################
# Test 40: State persistence across commands
###############################################
rm -rf /app/.mlpipe
/app/mlpipe run /tmp/mlpipe_test/full_pipe.json >/dev/null 2>/dev/null
RESULT=$(python3 -c "
import os, json
# Check registry file exists
assert os.path.exists('/app/.mlpipe/registry.json'), 'registry.json missing'
with open('/app/.mlpipe/registry.json') as f:
    entries=json.load(f)
assert len(entries)>=1, 'registry should have entries'
# Check artifacts file exists
assert os.path.exists('/app/.mlpipe/artifacts.json'), 'artifacts.json missing'
with open('/app/.mlpipe/artifacts.json') as f:
    arts=json.load(f)
assert len(arts)>=1, 'artifacts should have entries'
# Check runs directory
assert os.path.exists('/app/.mlpipe/runs'), 'runs directory missing'
print(0)
" 2>/dev/null || echo 1)
check "State: persistence files created correctly" "$RESULT"

###############################################
# Test 41: Stratified split
###############################################
cat > /tmp/mlpipe_test/stratified_data.csv << 'CSVEOF'
x,label
1,0
2,0
3,0
4,0
5,0
6,0
7,0
8,0
9,1
10,1
CSVEOF

cat > /tmp/mlpipe_test/stratified_pipe.json << 'EOF'
{
  "pipeline": {"name": "stratified-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/stratified_data.csv"}},
    {"name": "split", "type": "split", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"ratio": 0.5, "seed": 42, "stratify": "label"}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/stratified_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success', f'pipeline failed: {d}'
# With ratio=0.5 and stratify on label (8 zeros, 2 ones),
# train should have ~4 zeros and ~1 one, test should have ~4 zeros and ~1 one
train_art=[a for a in d['artifacts'].values() if a['port']=='train']
test_art=[a for a in d['artifacts'].values() if a['port']=='test']
assert len(train_art)==1, 'expected train artifact'
assert len(test_art)==1, 'expected test artifact'
train_rows=train_art[0]['summary']['rows']
test_rows=test_art[0]['summary']['rows']
# Total must equal original
assert train_rows + test_rows == 10, f'total rows mismatch: {train_rows}+{test_rows}'
# With stratification, each portion should have mix of classes
# train should have 4+1=5 or close, test should have 4+1=5
assert train_rows == 5, f'expected 5 train rows with stratified split, got {train_rows}'
assert test_rows == 5, f'expected 5 test rows with stratified split, got {test_rows}'
print(0)
" 2>/dev/null || echo 1)
check "Split: stratified split preserves class proportions" "$RESULT"

###############################################
# Test 42: AUC metric
###############################################
cat > /tmp/mlpipe_test/auc_pipe.json << 'EOF'
{
  "pipeline": {"name": "auc-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/small_class.csv"}},
    {"name": "train", "type": "train", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"algorithm": "logistic-regression", "target": "target", "hyperparams": {"learning_rate": 0.1, "epochs": 500}}},
    {"name": "eval", "type": "evaluate", "depends_on": ["train", "load"], "inputs": {"model": "train.model", "data": "load.data"}, "params": {"metrics": ["auc", "accuracy"]}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/auc_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success', f'pipeline failed'
report_arts=[a for a in d['artifacts'].values() if a['type']=='report']
assert len(report_arts)==1, 'expected 1 report'
metrics=report_arts[0]['summary']['metrics']
assert 'auc' in metrics, 'auc metric missing'
auc_val=float(metrics['auc'])
assert 0.0 <= auc_val <= 1.0, f'AUC out of range: {auc_val}'
# With well-separated classes, AUC should be high
assert auc_val >= 0.5, f'AUC too low for separable data: {auc_val}'
print(0)
" 2>/dev/null || echo 1)
check "Eval: AUC metric computed" "$RESULT"

###############################################
# Test 43: Logloss metric
###############################################
cat > /tmp/mlpipe_test/logloss_pipe.json << 'EOF'
{
  "pipeline": {"name": "logloss-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/small_class.csv"}},
    {"name": "train", "type": "train", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"algorithm": "logistic-regression", "target": "target", "hyperparams": {"learning_rate": 0.1, "epochs": 500}}},
    {"name": "eval", "type": "evaluate", "depends_on": ["train", "load"], "inputs": {"model": "train.model", "data": "load.data"}, "params": {"metrics": ["logloss"]}}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/logloss_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success', f'pipeline failed'
report_arts=[a for a in d['artifacts'].values() if a['type']=='report']
assert len(report_arts)==1, 'expected 1 report'
metrics=report_arts[0]['summary']['metrics']
assert 'logloss' in metrics, 'logloss metric missing'
ll_val=float(metrics['logloss'])
assert ll_val >= 0.0, f'logloss should be non-negative: {ll_val}'
assert ll_val < 5.0, f'logloss unreasonably high: {ll_val}'
print(0)
" 2>/dev/null || echo 1)
check "Eval: logloss metric computed" "$RESULT"

###############################################
# Test 44: Lineage direction up
###############################################
rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/full_pipe.json 2>/dev/null)
# Get an artifact from a later stage (eval report)
REPORT_ART_ID=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
for aid,a in d['artifacts'].items():
    if a['type']=='report':
        print(aid)
        break
" 2>/dev/null)

if [ -n "$REPORT_ART_ID" ]; then
    UP_OUTPUT=$(/app/mlpipe lineage "$REPORT_ART_ID" --direction up 2>/dev/null)
    RESULT=$(echo "$UP_OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['artifact_id'] != '', 'artifact_id should be set'
# up direction: should contain ancestors but not descendants
ids=[n['id'] for n in d['lineage']]
# The report artifact itself should be in the lineage
assert d['artifact_id'] in ids, 'queried artifact not in lineage'
print(0)
" 2>/dev/null || echo 1)
    check "Lineage: direction up returns ancestors" "$RESULT"
else
    TOTAL=$((TOTAL+1)); FAIL=$((FAIL+1)); echo "FAIL: Lineage: direction up - no report artifact found"
fi

###############################################
# Test 45: Lineage direction down
###############################################
# Get an artifact from an early stage (data-source)
DATA_ART_ID=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
for aid,a in d['artifacts'].items():
    if a['port']=='data' and a['stage']!='features':
        print(aid)
        break
" 2>/dev/null)

if [ -n "$DATA_ART_ID" ]; then
    DOWN_OUTPUT=$(/app/mlpipe lineage "$DATA_ART_ID" --direction down 2>/dev/null)
    RESULT=$(echo "$DOWN_OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['artifact_id'] != '', 'artifact_id should be set'
ids=[n['id'] for n in d['lineage']]
assert d['artifact_id'] in ids, 'queried artifact not in lineage'
print(0)
" 2>/dev/null || echo 1)
    check "Lineage: direction down returns descendants" "$RESULT"
else
    TOTAL=$((TOTAL+1)); FAIL=$((FAIL+1)); echo "FAIL: Lineage: direction down - no data artifact found"
fi

###############################################
# Test 46: Registry list --name filter
###############################################
rm -rf /app/.mlpipe
/app/mlpipe run /tmp/mlpipe_test/full_pipe.json >/dev/null 2>/dev/null
# Register a second model with different name
cat > /tmp/mlpipe_test/reg2_pipe.json << 'EOF'
{
  "pipeline": {"name": "reg2-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/small_class.csv"}},
    {"name": "train", "type": "train", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"algorithm": "knn", "target": "target", "hyperparams": {"k": 1}}},
    {"name": "eval", "type": "evaluate", "depends_on": ["train", "load"], "inputs": {"model": "train.model", "data": "load.data"}, "params": {"metrics": ["accuracy"]}},
    {"name": "register", "type": "register", "depends_on": ["train", "eval"], "inputs": {"model": "train.model", "report": "eval.report"}, "params": {"model_name": "other-model", "stage": "staging"}}
  ]
}
EOF
/app/mlpipe run /tmp/mlpipe_test/reg2_pipe.json >/dev/null 2>/dev/null

OUTPUT=$(/app/mlpipe registry list --name other-model 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert isinstance(d, list), 'expected list'
for entry in d:
    assert entry['name']=='other-model', f'expected only other-model, got {entry[\"name\"]}'
assert len(d)>=1, 'expected at least 1 entry for other-model'
print(0)
" 2>/dev/null || echo 1)
check "Registry: list --name filter works" "$RESULT"

###############################################
# Test 47: Registry list --tag filter
###############################################
cat > /tmp/mlpipe_test/tagged_pipe.json << 'EOF'
{
  "pipeline": {"name": "tagged-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {"path": "/tmp/mlpipe_test/small_class.csv"}},
    {"name": "train", "type": "train", "depends_on": ["load"], "inputs": {"data": "load.data"}, "params": {"algorithm": "knn", "target": "target", "hyperparams": {"k": 1}}},
    {"name": "eval", "type": "evaluate", "depends_on": ["train", "load"], "inputs": {"model": "train.model", "data": "load.data"}, "params": {"metrics": ["accuracy"]}},
    {"name": "register", "type": "register", "depends_on": ["train", "eval"], "inputs": {"model": "train.model", "report": "eval.report"}, "params": {"model_name": "tagged-model", "stage": "staging", "tags": ["experiment", "v2"]}}
  ]
}
EOF
/app/mlpipe run /tmp/mlpipe_test/tagged_pipe.json >/dev/null 2>/dev/null

OUTPUT=$(/app/mlpipe registry list --tag experiment 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert isinstance(d, list), 'expected list'
assert len(d)>=1, 'expected at least 1 entry with tag experiment'
for entry in d:
    assert 'experiment' in entry.get('tags',[]), f'entry missing experiment tag: {entry}'
print(0)
" 2>/dev/null || echo 1)
check "Registry: list --tag filter works" "$RESULT"

###############################################
# Test 48: Data-source schema parameter
###############################################
cat > /tmp/mlpipe_test/schema_data.csv << 'CSVEOF'
code,value,label
100,1.5,0
200,2.5,0
300,3.5,1
400,4.5,1
CSVEOF

cat > /tmp/mlpipe_test/schema_pipe.json << 'EOF'
{
  "pipeline": {"name": "schema-test"},
  "stages": [
    {"name": "load", "type": "data-source", "depends_on": [], "params": {
      "path": "/tmp/mlpipe_test/schema_data.csv",
      "schema": {"code": "categorical", "value": "numeric", "label": "numeric"}
    }}
  ]
}
EOF

rm -rf /app/.mlpipe
OUTPUT=$(/app/mlpipe run /tmp/mlpipe_test/schema_pipe.json 2>/dev/null)
RESULT=$(echo "$OUTPUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
assert d['status']=='success', f'pipeline failed'
data_arts=[a for a in d['artifacts'].values() if a['type']=='dataset']
assert len(data_arts)==1, 'expected 1 dataset artifact'
summary=data_arts[0]['summary']
col_names=summary['column_names']
col_types=summary['column_types']
# code should be categorical (even though it looks numeric), because schema overrides
code_idx=col_names.index('code')
assert col_types[code_idx]=='categorical', f'code should be categorical per schema, got {col_types[code_idx]}'
# value should be numeric
value_idx=col_names.index('value')
assert col_types[value_idx]=='numeric', f'value should be numeric, got {col_types[value_idx]}'
print(0)
" 2>/dev/null || echo 1)
check "DataSource: schema parameter overrides type detection" "$RESULT"

###############################################
# Summary and reward
###############################################
echo ""
echo "============================================"
echo "Test Results: $PASS passed, $FAIL failed out of $TOTAL total"
echo "============================================"

mkdir -p /logs/verifier
if [ $FAIL -eq 0 ]; then
    echo "1.0" > /logs/verifier/reward.txt
    echo "REWARD: 1.0"
else
    echo "0.0" > /logs/verifier/reward.txt
    echo "REWARD: 0.0"
fi
