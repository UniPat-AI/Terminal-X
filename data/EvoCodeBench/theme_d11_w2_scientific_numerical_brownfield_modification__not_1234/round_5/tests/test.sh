#!/bin/bash

PASS=0
FAIL=0
TOTAL=0

check() {
    local desc="$1"
    local result="$2"
    TOTAL=$((TOTAL + 1))
    if [ "$result" -eq 0 ]; then
        PASS=$((PASS + 1))
        echo "PASS: $desc"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $desc"
    fi
}

# Helper: check that a command fails with exit 1, stderr contains "error:", stdout is empty
check_error() {
    local desc="$1"
    shift
    local STDOUT STDERR EXITCODE LINE_COUNT
    STDOUT=$("$@" 2>/tmp/errtest_stderr)
    EXITCODE=$?
    STDERR=$(cat /tmp/errtest_stderr)
    LINE_COUNT=$(printf '%s' "$STDERR" | grep -c '^')

    if [ "$EXITCODE" -eq 1 ]; then
        check "$desc exits with code 1" 0
    else
        check "$desc exits with code 1" 1
    fi

    printf '%s' "$STDERR" | grep -qE '^error: .+'
    check "$desc stderr is a single error line" $?

    if [ "$LINE_COUNT" -eq 1 ]; then
        check "$desc stderr has exactly one line" 0
    else
        check "$desc stderr has exactly one line" 1
    fi

    if [ -z "$STDOUT" ]; then
        check "$desc stdout is empty" 0
    else
        check "$desc stdout is empty" 1
    fi
}

cd /app

# Build
make clean 2>/dev/null; make 2>/dev/null
check "Project builds successfully" $?

# ============================================================
# REGRESSION: All Round 1 tests (functionality must be unchanged)
# ============================================================

# === Generate Commands ===

# Generate 2D Laplacian
GEN_LAP_OUT=$(./nlsolve --generate-laplacian 3 --output /tmp/lap3.mtx 2>/dev/null)
check "Generate 3x3 Laplacian" $?

if [ -z "$GEN_LAP_OUT" ]; then
    check "Generate Laplacian produces no stdout" 0
else
    check "Generate Laplacian produces no stdout" 1
fi

HEAD=$(grep -v '^%' /tmp/lap3.mtx | head -1)
ROWS=$(echo "$HEAD" | awk '{print $1}')
COLS=$(echo "$HEAD" | awk '{print $2}')
NNZ=$(echo "$HEAD" | awk '{print $3}')
if [ "$ROWS" = "9" ] && [ "$COLS" = "9" ]; then
    check "Laplacian 3x3 dimensions are 9x9" 0
else
    check "Laplacian 3x3 dimensions are 9x9 (got ${ROWS}x${COLS})" 1
fi

if [ "$NNZ" = "21" ]; then
    check "Laplacian 3x3 lower-triangle NNZ is 21" 0
else
    check "Laplacian 3x3 lower-triangle NNZ is 21 (got $NNZ)" 1
fi

grep -Eq '^1 1 4(\.0+|\.000000000000000e\+00)?$|^1 1 4\.000000000000000e\+00$' /tmp/lap3.mtx
check "Laplacian contains top-left diagonal entry 4.0" $?

grep -Eq '^2 1 -1(\.0+|\.000000000000000e\+00)?$|^2 1 -1\.000000000000000e\+00$' /tmp/lap3.mtx
check "Laplacian contains horizontal neighbor coupling -1.0" $?

grep -Eq '^4 1 -1(\.0+|\.000000000000000e\+00)?$|^4 1 -1\.000000000000000e\+00$' /tmp/lap3.mtx
check "Laplacian contains vertical neighbor coupling -1.0" $?

# Generate 3D Laplacian
GEN_3D_OUT=$(./nlsolve --generate-laplacian3d 3 --output /tmp/lap3d3.mtx 2>/dev/null)
check "Generate 3x3x3 3D Laplacian" $?

if [ -z "$GEN_3D_OUT" ]; then
    check "Generate 3D Laplacian produces no stdout" 0
else
    check "Generate 3D Laplacian produces no stdout" 1
fi

HEAD3D=$(grep -v '^%' /tmp/lap3d3.mtx | head -1)
ROWS3D=$(echo "$HEAD3D" | awk '{print $1}')
COLS3D=$(echo "$HEAD3D" | awk '{print $2}')
NNZ3D=$(echo "$HEAD3D" | awk '{print $3}')
if [ "$ROWS3D" = "27" ]; then
    check "3D Laplacian 3x3x3 dimension is 27" 0
else
    check "3D Laplacian 3x3x3 dimension is 27 (got $ROWS3D)" 1
fi

if [ "$COLS3D" = "27" ] && [ "$NNZ3D" = "81" ]; then
    check "3D Laplacian 3x3x3 header is 27 27 81" 0
else
    check "3D Laplacian 3x3x3 header is 27 27 81 (got $ROWS3D $COLS3D $NNZ3D)" 1
fi

grep -Eq '^14 14 6(\.0+|\.000000000000000e\+00)?$|^14 14 6\.000000000000000e\+00$' /tmp/lap3d3.mtx
check "3D Laplacian contains center diagonal entry 6.0" $?

grep -Eq '^14 13 -1(\.0+|\.000000000000000e\+00)?$|^14 13 -1\.000000000000000e\+00$' /tmp/lap3d3.mtx
check "3D Laplacian contains center z-neighbor coupling -1.0" $?

grep -Eq '^14 11 -1(\.0+|\.000000000000000e\+00)?$|^14 11 -1\.000000000000000e\+00$' /tmp/lap3d3.mtx
check "3D Laplacian contains center y-neighbor coupling -1.0" $?

grep -Eq '^14 5 -1(\.0+|\.000000000000000e\+00)?$|^14 5 -1\.000000000000000e\+00$' /tmp/lap3d3.mtx
check "3D Laplacian contains center x-neighbor coupling -1.0" $?

# Generate RHS
GEN_RHS_OUT=$(./nlsolve --generate-rhs 9 --output /tmp/rhs9.vec 2>/dev/null)
check "Generate RHS vector (N=9)" $?

if [ -z "$GEN_RHS_OUT" ]; then
    check "Generate RHS produces no stdout" 0
else
    check "Generate RHS produces no stdout" 1
fi

VEC_DIM=$(head -1 /tmp/rhs9.vec)
if [ "$VEC_DIM" = "9" ]; then
    check "RHS vector dimension is 9" 0
else
    check "RHS vector dimension is 9 (got $VEC_DIM)" 1
fi

RHS_FIRST=$(sed -n '2p' /tmp/rhs9.vec)
python3 -c "
import sys, math
val = float('$RHS_FIRST')
expected = math.sin(math.pi / 10)
sys.exit(0 if abs(val - expected) < 1e-8 else 1)
" 2>/dev/null
if [ $? -eq 0 ]; then
    check "RHS first value matches sin(pi/10)" 0
else
    check "RHS first value matches sin(pi/10) (got $RHS_FIRST)" 1
fi

# === CG Solver Tests ===

cat > /tmp/test3x3.mtx << 'EOF'
%%MatrixMarket matrix coordinate real symmetric
3 3 5
1 1 4.0
2 1 -1.0
2 2 4.0
3 2 -1.0
3 3 4.0
EOF

cat > /tmp/test3x3_rhs.vec << 'EOF'
3
3.0
2.0
3.0
EOF

OUTPUT=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver cg --tol 1e-10 2>/dev/null)
check "CG solver runs on 3x3 system" $?

echo "$OUTPUT" | grep -q "^solver: cg$"
check "Output contains solver field" $?

echo "$OUTPUT" | grep -q "^preconditioner: none$"
check "Output contains preconditioner field" $?

echo "$OUTPUT" | grep -q "^dimension: 3$"
check "Output contains dimension field" $?

echo "$OUTPUT" | grep -q "^reordering: none$"
check "Output contains reordering field" $?

echo "$OUTPUT" | grep -q "^iterations:"
check "Output contains iterations field" $?

echo "$OUTPUT" | grep -q "^residual_norm:"
check "Output contains residual_norm field" $?

echo "$OUTPUT" | grep -q "^converged: yes$"
check "CG converged on 3x3 SPD system" $?

echo "$OUTPUT" | grep -q "^solution:$"
check "Output contains solution header" $?

# Analytical solution: [1, 1, 1]
X0=$(echo "$OUTPUT" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
X1=$(echo "$OUTPUT" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
X2=$(echo "$OUTPUT" | grep "^x\[2\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys
vals = ['$X0', '$X1', '$X2']
expected = [1.0, 1.0, 1.0]
ok = True
for i, (v, e) in enumerate(zip(vals, expected)):
    fv = float(v)
    if abs(fv - e) > 1e-6:
        ok = False
sys.exit(0 if ok else 1)
" 2>/dev/null
check "CG solution matches analytical [1,1,1]" $?

# Output format check
echo "$OUTPUT" | grep "^x\[0\]" | grep -qE "[0-9]\.[0-9]{6}e[+-][0-9]+"
check "Solution values use %.6e format" $?

echo "$OUTPUT" | grep "^residual_norm:" | grep -qE "[0-9]\.[0-9]{6}e[+-][0-9]+"
check "Residual norm uses %.6e format" $?

# === Preconditioner Tests ===

OUTPUT_JAC=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver cg --precond jacobi --tol 1e-10 2>/dev/null)
echo "$OUTPUT_JAC" | grep -q "^preconditioner: jacobi$"
check "Jacobi preconditioner reported" $?
echo "$OUTPUT_JAC" | grep -q "^converged: yes$"
check "CG+Jacobi converges" $?

OUTPUT_SSOR=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver cg --precond ssor --tol 1e-10 2>/dev/null)
echo "$OUTPUT_SSOR" | grep -q "^preconditioner: ssor$"
check "SSOR preconditioner reported" $?
echo "$OUTPUT_SSOR" | grep -q "^converged: yes$"
check "CG+SSOR converges" $?

# IC(0) preconditioner
OUTPUT_IC0=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver cg --precond ic0 --tol 1e-10 2>/dev/null)
echo "$OUTPUT_IC0" | grep -q "^preconditioner: ic0$"
check "IC(0) preconditioner reported" $?
echo "$OUTPUT_IC0" | grep -q "^converged: yes$"
check "CG+IC(0) converges on 3x3 system" $?

X0_IC=$(echo "$OUTPUT_IC0" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
X1_IC=$(echo "$OUTPUT_IC0" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
X2_IC=$(echo "$OUTPUT_IC0" | grep "^x\[2\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys
vals = ['$X0_IC', '$X1_IC', '$X2_IC']
expected = [1.0, 1.0, 1.0]
ok = True
for i, (v, e) in enumerate(zip(vals, expected)):
    fv = float(v)
    if abs(fv - e) > 1e-6:
        ok = False
sys.exit(0 if ok else 1)
" 2>/dev/null
check "CG+IC(0) solution matches analytical [1,1,1]" $?

# IC(0) on larger Laplacian system
./nlsolve --generate-laplacian 5 --output /tmp/lap5.mtx 2>/dev/null
./nlsolve --generate-rhs 25 --output /tmp/rhs25.vec 2>/dev/null
OUTPUT_IC_LAP=$(./nlsolve --input /tmp/lap5.mtx --rhs /tmp/rhs25.vec --solver cg --precond ic0 --tol 1e-8 2>/dev/null)
echo "$OUTPUT_IC_LAP" | grep -q "^converged: yes$"
check "CG+IC(0) converges on 25x25 Laplacian" $?

RESID_IC=$(echo "$OUTPUT_IC_LAP" | grep "^residual_norm:" | awk '{print $2}')
python3 -c "import sys; sys.exit(0 if float('$RESID_IC') < 1e-8 else 1)" 2>/dev/null
check "IC(0) residual below tolerance on Laplacian" $?

# === BiCGSTAB Tests ===

OUTPUT_BICG=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver bicgstab --tol 1e-10 2>/dev/null)
echo "$OUTPUT_BICG" | grep -q "^solver: bicgstab$"
check "BiCGSTAB solver name in output" $?
echo "$OUTPUT_BICG" | grep -q "^converged: yes$"
check "BiCGSTAB converges on 3x3 system" $?

# Non-symmetric system
cat > /tmp/nonsym.mtx << 'EOF'
%%MatrixMarket matrix coordinate real general
3 3 7
1 1 4.0
1 2 -1.0
2 1 -2.0
2 2 5.0
2 3 -1.0
3 2 -1.0
3 3 3.0
EOF

cat > /tmp/nonsym_rhs.vec << 'EOF'
3
7.0
4.0
5.0
EOF

OUTPUT_NS=$(./nlsolve --input /tmp/nonsym.mtx --rhs /tmp/nonsym_rhs.vec --solver bicgstab --tol 1e-10 2>/dev/null)
echo "$OUTPUT_NS" | grep -q "^converged: yes$"
check "BiCGSTAB converges on non-symmetric system" $?

X0_NS=$(echo "$OUTPUT_NS" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
X1_NS=$(echo "$OUTPUT_NS" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
X2_NS=$(echo "$OUTPUT_NS" | grep "^x\[2\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys
vals = ['$X0_NS', '$X1_NS', '$X2_NS']
expected = [2.3, 2.2, 2.4]
ok = True
for i, (v, e) in enumerate(zip(vals, expected)):
    fv = float(v)
    if abs(fv - e) > 1e-5:
        ok = False
sys.exit(0 if ok else 1)
" 2>/dev/null
check "BiCGSTAB non-symmetric solution matches analytical" $?

# === RCM Reordering Tests ===

OUTPUT_RCM=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver cg --tol 1e-10 --reorder rcm 2>/dev/null)
echo "$OUTPUT_RCM" | grep -q "^reordering: rcm$"
check "RCM reordering reported in output" $?
echo "$OUTPUT_RCM" | grep -q "^converged: yes$"
check "CG+RCM converges on 3x3 system" $?

X0_RCM=$(echo "$OUTPUT_RCM" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
X1_RCM=$(echo "$OUTPUT_RCM" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
X2_RCM=$(echo "$OUTPUT_RCM" | grep "^x\[2\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys
vals = ['$X0_RCM', '$X1_RCM', '$X2_RCM']
expected = [1.0, 1.0, 1.0]
ok = True
for i, (v, e) in enumerate(zip(vals, expected)):
    fv = float(v)
    if abs(fv - e) > 1e-6:
        ok = False
sys.exit(0 if ok else 1)
" 2>/dev/null
check "CG+RCM solution matches analytical [1,1,1]" $?

# RCM on larger Laplacian
OUTPUT_RCM_LAP=$(./nlsolve --input /tmp/lap5.mtx --rhs /tmp/rhs25.vec --solver cg --precond ic0 --tol 1e-8 --reorder rcm 2>/dev/null)
echo "$OUTPUT_RCM_LAP" | grep -q "^converged: yes$"
check "CG+IC(0)+RCM converges on 25x25 Laplacian" $?

# Verify RCM solution matches non-RCM solution
OUTPUT_NORC=$(./nlsolve --input /tmp/lap5.mtx --rhs /tmp/rhs25.vec --solver cg --precond ic0 --tol 1e-8 2>/dev/null)
python3 -c "
import sys
lines_rcm = '''$(echo "$OUTPUT_RCM_LAP")'''.strip().split('\n')
lines_nrc = '''$(echo "$OUTPUT_NORC")'''.strip().split('\n')
sol_rcm = {}
sol_nrc = {}
for l in lines_rcm:
    if l.startswith('x['):
        idx = int(l.split('[')[1].split(']')[0])
        val = float(l.split('= ')[1])
        sol_rcm[idx] = val
for l in lines_nrc:
    if l.startswith('x['):
        idx = int(l.split('[')[1].split(']')[0])
        val = float(l.split('= ')[1])
        sol_nrc[idx] = val
ok = True
for i in sol_rcm:
    if abs(sol_rcm[i] - sol_nrc.get(i, 0)) > 1e-6:
        ok = False
sys.exit(0 if ok else 1)
" 2>/dev/null
check "RCM solution matches non-RCM solution on Laplacian" $?

# === Matrix Analysis Tests ===

ANALYSIS=$(./nlsolve --input /tmp/test3x3.mtx --analyze 2>/dev/null)
check "Analyze mode runs" $?

echo "$ANALYSIS" | grep -q "^dimension: 3$"
check "Analysis reports dimension 3" $?

echo "$ANALYSIS" | grep -q "^nonzeros: 7$"
check "Analysis reports 7 nonzeros for expanded tridiagonal" $?

echo "$ANALYSIS" | grep -q "^symmetric: yes$"
check "Analysis detects symmetry" $?

echo "$ANALYSIS" | grep -q "^bandwidth: 1$"
check "Analysis reports bandwidth 1 for tridiagonal" $?

echo "$ANALYSIS" | grep -q "^diag_dominant: strict$"
check "Analysis reports strict diagonal dominance" $?

echo "$ANALYSIS" | grep -q "^profile: 2$"
check "Analysis reports profile 2 for tridiagonal" $?

# Analysis on non-symmetric matrix
ANALYSIS_NS=$(./nlsolve --input /tmp/nonsym.mtx --analyze 2>/dev/null)
echo "$ANALYSIS_NS" | grep -q "^nonzeros: 7$"
check "Analysis reports 7 nonzeros for non-symmetric matrix" $?
echo "$ANALYSIS_NS" | grep -q "^symmetric: no$"
check "Analysis detects non-symmetric matrix" $?

# Laplacian analysis (5x5 = 25x25)
ANALYSIS_LAP=$(./nlsolve --input /tmp/lap5.mtx --analyze 2>/dev/null)
echo "$ANALYSIS_LAP" | grep -q "^dimension: 25$"
check "Laplacian analysis dimension" $?
echo "$ANALYSIS_LAP" | grep -q "^nonzeros: 105$"
check "Laplacian analysis nonzeros" $?
echo "$ANALYSIS_LAP" | grep -q "^symmetric: yes$"
check "Laplacian analysis symmetry" $?
echo "$ANALYSIS_LAP" | grep -q "^bandwidth: 5$"
check "Laplacian analysis bandwidth" $?

# === 3D Laplacian Solver Test ===

./nlsolve --generate-laplacian3d 3 --output /tmp/lap3d3_solve.mtx 2>/dev/null
./nlsolve --generate-rhs 27 --output /tmp/rhs27.vec 2>/dev/null
OUTPUT_3D=$(./nlsolve --input /tmp/lap3d3_solve.mtx --rhs /tmp/rhs27.vec --solver cg --precond jacobi --tol 1e-8 2>/dev/null)
echo "$OUTPUT_3D" | grep -q "^dimension: 27$"
check "3D Laplacian solve has dimension 27" $?
echo "$OUTPUT_3D" | grep -q "^converged: yes$"
check "CG+Jacobi converges on 3D Laplacian" $?

# === History Mode Test ===

OUTPUT_HIST=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver cg --tol 1e-10 --history 2>/dev/null)
echo "$OUTPUT_HIST" | grep -q "^iter 1: residual ="
check "History mode prints iter 1 residual" $?

HIST_COUNT=$(echo "$OUTPUT_HIST" | grep -c "^iter [0-9]*: residual =")
if [ "$HIST_COUNT" -ge 1 ]; then
    check "History mode has at least 1 iteration line" 0
else
    check "History mode has at least 1 iteration line" 1
fi

echo "$OUTPUT_HIST" | grep "^iter 1:" | grep -qE "[0-9]\.[0-9]{6}e[+-][0-9]+"
check "History residual uses %.6e format" $?

# === Default Parameters Test ===

OUTPUT_DEF=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver cg 2>/dev/null)
echo "$OUTPUT_DEF" | grep -q "^converged: yes$"
check "CG with default parameters converges" $?

# === Non-convergence Test ===

OUTPUT_NOCONV=$(./nlsolve --input /tmp/lap5.mtx --rhs /tmp/rhs25.vec --solver cg --maxiter 2 --tol 1e-12 2>/dev/null)
echo "$OUTPUT_NOCONV" | grep -q "^converged: no$"
check "CG reports non-convergence when maxiter too low" $?
echo "$OUTPUT_NOCONV" | grep -q "^iterations: 2$"
check "Iterations equals maxiter when not converged" $?

# === Matrix I/O round-trip ===

./nlsolve --generate-laplacian 4 --output /tmp/lap4_out.mtx 2>/dev/null
./nlsolve --generate-rhs 16 --output /tmp/rhs16.vec 2>/dev/null
OUTPUT_RT=$(./nlsolve --input /tmp/lap4_out.mtx --rhs /tmp/rhs16.vec --solver cg --tol 1e-8 2>/dev/null)
echo "$OUTPUT_RT" | grep -q "^dimension: 16$"
check "Generated matrix readable (4x4 Laplacian = dim 16)" $?
echo "$OUTPUT_RT" | grep -q "^converged: yes$"
check "CG converges on generated 4x4 Laplacian" $?

# ============================================================
# ROUND 2: Error Handling Tests
# ============================================================

# --- Missing / unreadable files ---

check_error "Missing input file" ./nlsolve --input /tmp/nonexistent.mtx --rhs /tmp/test3x3_rhs.vec --solver cg

check_error "Missing RHS file" ./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/nonexistent.vec --solver cg

check_error "Missing output file for analyze" ./nlsolve --input /tmp/nonexistent.mtx --analyze

# --- Malformed Matrix Market header ---

cat > /tmp/bad_header.mtx << 'EOF'
This is not a valid header
3 3 5
1 1 4.0
2 1 -1.0
2 2 4.0
3 2 -1.0
3 3 4.0
EOF

check_error "Malformed Matrix Market header" ./nlsolve --input /tmp/bad_header.mtx --rhs /tmp/test3x3_rhs.vec --solver cg

# --- NNZ count mismatch ---

cat > /tmp/bad_nnz.mtx << 'EOF'
%%MatrixMarket matrix coordinate real symmetric
3 3 10
1 1 4.0
2 1 -1.0
2 2 4.0
EOF

check_error "NNZ count mismatch" ./nlsolve --input /tmp/bad_nnz.mtx --rhs /tmp/test3x3_rhs.vec --solver cg

# --- Matrix-RHS dimension mismatch ---

cat > /tmp/rhs_wrong_dim.vec << 'EOF'
5
1.0
2.0
3.0
4.0
5.0
EOF

check_error "Matrix-RHS dimension mismatch" ./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/rhs_wrong_dim.vec --solver cg

# --- Unknown solver ---

check_error "Unknown solver name" ./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver foobar

# --- Unknown preconditioner ---

check_error "Unknown preconditioner name" ./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver cg --precond ilu0

# --- Unknown reordering ---

check_error "Unknown reordering name" ./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver cg --reorder amd

# --- Missing required arguments ---

check_error "Solver without input" ./nlsolve --solver cg --rhs /tmp/test3x3_rhs.vec

check_error "Solver without rhs" ./nlsolve --input /tmp/test3x3.mtx --solver cg

check_error "Input and rhs without solver" ./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec

check_error "Analyze without input" ./nlsolve --analyze

check_error "Generate laplacian without output" ./nlsolve --generate-laplacian 3

check_error "Generate laplacian3d without output" ./nlsolve --generate-laplacian3d 3

check_error "Generate rhs without output" ./nlsolve --generate-rhs 9

# --- IC(0) on matrix with zero diagonal => falls back to preconditioner: none ---

cat > /tmp/zero_diag.mtx << 'EOF'
%%MatrixMarket matrix coordinate real symmetric
3 3 4
1 1 4.0
2 1 -1.0
3 2 -1.0
3 3 4.0
EOF

# Round 5: IC(0) failure must fall back to no preconditioner, not exit with error
STDOUT_IC0_FB=$(./nlsolve --input /tmp/zero_diag.mtx --rhs /tmp/test3x3_rhs.vec --solver cg --precond ic0 --tol 1e-10 2>/tmp/errtest_ic0fb_stderr)
EXITCODE_IC0_FB=$?
STDERR_IC0_FB=$(cat /tmp/errtest_ic0fb_stderr)

if [ "$EXITCODE_IC0_FB" -eq 0 ]; then
    check "IC(0) zero-diagonal fallback exits zero" 0
else
    check "IC(0) zero-diagonal fallback exits zero" 1
fi

if [ -z "$STDERR_IC0_FB" ]; then
    check "IC(0) zero-diagonal fallback stderr is empty" 0
else
    check "IC(0) zero-diagonal fallback stderr is empty" 1
fi

echo "$STDOUT_IC0_FB" | grep -q "^preconditioner: none$"
check "IC(0) zero-diagonal fallback reports preconditioner: none" $?

echo "$STDOUT_IC0_FB" | grep -q "^solver: cg$"
check "IC(0) zero-diagonal fallback has solver field" $?

echo "$STDOUT_IC0_FB" | grep -q "^dimension: 3$"
check "IC(0) zero-diagonal fallback has dimension field" $?

echo "$STDOUT_IC0_FB" | grep -q "^converged:"
check "IC(0) zero-diagonal fallback has converged field" $?

echo "$STDOUT_IC0_FB" | grep -q "^solution:$"
check "IC(0) zero-diagonal fallback has solution header" $?

echo "$STDOUT_IC0_FB" | grep -q "^x\[0\]"
check "IC(0) zero-diagonal fallback has solution values" $?

# --- Non-square matrix for solve ---

cat > /tmp/nonsquare.mtx << 'EOF'
%%MatrixMarket matrix coordinate real general
3 4 3
1 1 1.0
2 2 1.0
3 3 1.0
EOF

check_error "Non-square matrix for solve" ./nlsolve --input /tmp/nonsquare.mtx --rhs /tmp/test3x3_rhs.vec --solver cg

# --- Non-numeric data in matrix entries ---

cat > /tmp/bad_numeric_mtx.mtx << 'EOF'
%%MatrixMarket matrix coordinate real symmetric
3 3 5
1 1 4.0
2 1 abc
2 2 4.0
3 2 -1.0
3 3 4.0
EOF

check_error "Non-numeric data in matrix entries" ./nlsolve --input /tmp/bad_numeric_mtx.mtx --rhs /tmp/test3x3_rhs.vec --solver cg

# --- Non-numeric data in vector entries ---

cat > /tmp/bad_numeric_vec.vec << 'EOF'
3
1.0
xyz
3.0
EOF

check_error "Non-numeric data in vector entries" ./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/bad_numeric_vec.vec --solver cg

# --- Invalid generator sizes ---

check_error "Generate laplacian with zero size" ./nlsolve --generate-laplacian 0 --output /tmp/out.mtx

check_error "Generate laplacian with negative size" ./nlsolve --generate-laplacian -1 --output /tmp/out.mtx

check_error "Generate laplacian3d with zero size" ./nlsolve --generate-laplacian3d 0 --output /tmp/out.mtx

check_error "Generate laplacian3d with negative size" ./nlsolve --generate-laplacian3d -1 --output /tmp/out.mtx

check_error "Generate rhs with zero size" ./nlsolve --generate-rhs 0 --output /tmp/out.vec

check_error "Generate rhs with negative size" ./nlsolve --generate-rhs -1 --output /tmp/out.vec

# --- CG on non-positive-definite matrix => partial output ---

cat > /tmp/indef.mtx << 'EOF'
%%MatrixMarket matrix coordinate real symmetric
2 2 3
1 1 1.0
2 1 2.0
2 2 1.0
EOF

cat > /tmp/indef_rhs.vec << 'EOF'
2
1.0
-1.0
EOF

# Round 5: CG non-SPD must produce partial output, exit 0, empty stderr
STDOUT_NPD=$(./nlsolve --input /tmp/indef.mtx --rhs /tmp/indef_rhs.vec --solver cg --tol 1e-10 2>/tmp/errtest_npd_stderr)
EXITCODE_NPD=$?
STDERR_NPD=$(cat /tmp/errtest_npd_stderr)

if [ "$EXITCODE_NPD" -eq 0 ]; then
    check "CG non-SPD partial output exits zero" 0
else
    check "CG non-SPD partial output exits zero" 1
fi

if [ -z "$STDERR_NPD" ]; then
    check "CG non-SPD partial output stderr is empty" 0
else
    check "CG non-SPD partial output stderr is empty" 1
fi

echo "$STDOUT_NPD" | grep -q "^solver: cg$"
check "CG non-SPD partial output has solver: cg" $?

echo "$STDOUT_NPD" | grep -q "^preconditioner: none$"
check "CG non-SPD partial output has preconditioner field" $?

echo "$STDOUT_NPD" | grep -q "^dimension: 2$"
check "CG non-SPD partial output has dimension: 2" $?

echo "$STDOUT_NPD" | grep -q "^reordering: none$"
check "CG non-SPD partial output has reordering field" $?

echo "$STDOUT_NPD" | grep -q "^iterations:"
check "CG non-SPD partial output has iterations field" $?

echo "$STDOUT_NPD" | grep -q "^residual_norm:"
check "CG non-SPD partial output has residual_norm field" $?

echo "$STDOUT_NPD" | grep -q "^converged: no$"
check "CG non-SPD partial output reports converged: no" $?

echo "$STDOUT_NPD" | grep -q "^solution:$"
check "CG non-SPD partial output has solution header" $?

echo "$STDOUT_NPD" | grep -q "^x\[0\]"
check "CG non-SPD partial output has x[0]" $?

echo "$STDOUT_NPD" | grep -q "^x\[1\]"
check "CG non-SPD partial output has x[1]" $?

# Verify residual_norm uses %.6e format
echo "$STDOUT_NPD" | grep "^residual_norm:" | grep -qE "[0-9]\.[0-9]{6}e[+-][0-9]+"
check "CG non-SPD residual_norm uses %.6e format" $?

# --- BiCGSTAB numerical breakdown => partial output ---

cat > /tmp/singular.mtx << 'EOF'
%%MatrixMarket matrix coordinate real general
2 2 4
1 1 1.0
1 2 1.0
2 1 1.0
2 2 1.0
EOF

cat > /tmp/singular_rhs.vec << 'EOF'
2
1.0
0.0
EOF

# Round 5: BiCGSTAB breakdown must produce partial output, exit 0, empty stderr
STDOUT_BK=$(./nlsolve --input /tmp/singular.mtx --rhs /tmp/singular_rhs.vec --solver bicgstab --tol 1e-10 2>/tmp/errtest_bk_stderr)
EXITCODE_BK=$?
STDERR_BK=$(cat /tmp/errtest_bk_stderr)

if [ "$EXITCODE_BK" -eq 0 ]; then
    check "BiCGSTAB breakdown partial output exits zero" 0
else
    check "BiCGSTAB breakdown partial output exits zero" 1
fi

if [ -z "$STDERR_BK" ]; then
    check "BiCGSTAB breakdown partial output stderr is empty" 0
else
    check "BiCGSTAB breakdown partial output stderr is empty" 1
fi

echo "$STDOUT_BK" | grep -q "^solver: bicgstab$"
check "BiCGSTAB breakdown partial output has solver: bicgstab" $?

echo "$STDOUT_BK" | grep -q "^dimension: 2$"
check "BiCGSTAB breakdown partial output has dimension: 2" $?

echo "$STDOUT_BK" | grep -q "^converged: no$"
check "BiCGSTAB breakdown partial output reports converged: no" $?

echo "$STDOUT_BK" | grep -q "^iterations:"
check "BiCGSTAB breakdown partial output has iterations field" $?

echo "$STDOUT_BK" | grep -q "^residual_norm:"
check "BiCGSTAB breakdown partial output has residual_norm field" $?

echo "$STDOUT_BK" | grep -q "^solution:$"
check "BiCGSTAB breakdown partial output has solution header" $?

echo "$STDOUT_BK" | grep -q "^x\[0\]"
check "BiCGSTAB breakdown partial output has x[0]" $?

echo "$STDOUT_BK" | grep -q "^x\[1\]"
check "BiCGSTAB breakdown partial output has x[1]" $?

echo "$STDOUT_BK" | grep -q "^preconditioner:"
check "BiCGSTAB breakdown partial output has preconditioner field" $?

echo "$STDOUT_BK" | grep -q "^reordering:"
check "BiCGSTAB breakdown partial output has reordering field" $?

# Verify residual_norm uses %.6e format
echo "$STDOUT_BK" | grep "^residual_norm:" | grep -qE "[0-9]\.[0-9]{6}e[+-][0-9]+"
check "BiCGSTAB breakdown residual_norm uses %.6e format" $?

# --- Extra trailing data in vector file ---

cat > /tmp/extra_vec.vec << 'EOF'
3
1.0
2.0
3.0
4.0
EOF

check_error "Extra trailing data in vector file" ./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/extra_vec.vec --solver cg

# --- Extra trailing data in matrix file ---

cat > /tmp/extra_mtx.mtx << 'EOF'
%%MatrixMarket matrix coordinate real symmetric
3 3 5
1 1 4.0
2 1 -1.0
2 2 4.0
3 2 -1.0
3 3 4.0
1 2 99.0
EOF

check_error "Extra trailing data in matrix file" ./nlsolve --input /tmp/extra_mtx.mtx --rhs /tmp/test3x3_rhs.vec --solver cg

# --- Conflicting CLI modes ---

check_error "Analyze with solver" ./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver cg --analyze

check_error "Two generator flags" ./nlsolve --generate-laplacian 3 --generate-rhs 9 --output /tmp/out.mtx

check_error "Generator with solver" ./nlsolve --generate-laplacian 3 --output /tmp/out.mtx --solver cg --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec

# ============================================================
# ROUND 3: Numerical Correctness Tests
# ============================================================

# --- True residual reporting ---

# Solve a system and verify residual_norm matches independently computed true residual
OUTPUT_TR=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver cg --tol 1e-10 2>/dev/null)
TR_RNORM=$(echo "$OUTPUT_TR" | grep "^residual_norm:" | awk '{print $2}')
TR_X0=$(echo "$OUTPUT_TR" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
TR_X1=$(echo "$OUTPUT_TR" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
TR_X2=$(echo "$OUTPUT_TR" | grep "^x\[2\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys, math
A = [[4,-1,0],[-1,4,-1],[0,-1,4]]
x = [float('$TR_X0'), float('$TR_X1'), float('$TR_X2')]
b = [3.0, 2.0, 3.0]
Ax = [sum(A[i][j]*x[j] for j in range(3)) for i in range(3)]
r = [b[i] - Ax[i] for i in range(3)]
rnorm = math.sqrt(sum(ri**2 for ri in r))
bnorm = math.sqrt(sum(bi**2 for bi in b))
true_res = rnorm / bnorm
reported = float('$TR_RNORM')
sys.exit(0 if abs(true_res - reported) < 1e-10 else 1)
" 2>/dev/null
check "True residual matches independently computed value" $?

# True residual on non-converged system (maxiter=2): residual_norm should be true residual of partial solution
OUTPUT_TR2=$(./nlsolve --input /tmp/lap5.mtx --rhs /tmp/rhs25.vec --solver cg --maxiter 2 --tol 1e-12 2>/dev/null)
TR2_RNORM=$(echo "$OUTPUT_TR2" | grep "^residual_norm:" | awk '{print $2}')
# Extract all 25 solution values
TR2_XVALS=""
for i in $(seq 0 24); do
    val=$(echo "$OUTPUT_TR2" | grep "^x\[$i\]" | awk -F'= ' '{print $2}')
    TR2_XVALS="$TR2_XVALS $val"
done
python3 -c "
import sys, math

# Read 25x25 Laplacian from file
def read_mtx(fn):
    rows, cols, vals = [], [], []
    with open(fn) as f:
        sym = 'symmetric' in f.readline()
        for line in f:
            if line.startswith('%'): continue
            parts = line.split()
            if len(parts) == 3 and '.' in parts[2]:
                r, c, v = int(parts[0])-1, int(parts[1])-1, float(parts[2])
                rows.append(r); cols.append(c); vals.append(v)
                if sym and r != c:
                    rows.append(c); cols.append(r); vals.append(v)
            elif len(parts) == 3:
                n, m, nnz = int(parts[0]), int(parts[1]), int(parts[2])
    return n, rows, cols, vals

n, rows, cols, vals = read_mtx('/tmp/lap5.mtx')
x_str = '$TR2_XVALS'.split()
x = [float(v) for v in x_str]

# Read RHS
with open('/tmp/rhs25.vec') as f:
    dim = int(f.readline())
    b = [float(f.readline()) for _ in range(dim)]

# Compute Ax
Ax = [0.0] * n
for r, c, v in zip(rows, cols, vals):
    Ax[r] += v * x[c]

# True residual
r_vec = [b[i] - Ax[i] for i in range(n)]
rnorm = math.sqrt(sum(ri**2 for ri in r_vec))
bnorm = math.sqrt(sum(bi**2 for bi in b))
true_res = rnorm / bnorm
reported = float('$TR2_RNORM')
sys.exit(0 if abs(true_res - reported) / max(true_res, 1e-15) < 1e-6 else 1)
" 2>/dev/null
check "True residual correct for non-converged CG" $?

# True residual for BiCGSTAB
OUTPUT_TR3=$(./nlsolve --input /tmp/nonsym.mtx --rhs /tmp/nonsym_rhs.vec --solver bicgstab --tol 1e-10 2>/dev/null)
TR3_RNORM=$(echo "$OUTPUT_TR3" | grep "^residual_norm:" | awk '{print $2}')
TR3_X0=$(echo "$OUTPUT_TR3" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
TR3_X1=$(echo "$OUTPUT_TR3" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
TR3_X2=$(echo "$OUTPUT_TR3" | grep "^x\[2\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys, math
A = [[4,-1,0],[-2,5,-1],[0,-1,3]]
x = [float('$TR3_X0'), float('$TR3_X1'), float('$TR3_X2')]
b = [7.0, 4.0, 5.0]
Ax = [sum(A[i][j]*x[j] for j in range(3)) for i in range(3)]
r = [b[i] - Ax[i] for i in range(3)]
rnorm = math.sqrt(sum(ri**2 for ri in r))
bnorm = math.sqrt(sum(bi**2 for bi in b))
true_res = rnorm / bnorm
reported = float('$TR3_RNORM')
sys.exit(0 if abs(true_res - reported) < 1e-10 else 1)
" 2>/dev/null
check "True residual correct for BiCGSTAB" $?

# Converged field must use true residual
echo "$OUTPUT_TR" | grep -q "^converged: yes$"
check "Converged field based on true residual (converged case)" $?

echo "$OUTPUT_TR2" | grep -q "^converged: no$"
check "Converged field based on true residual (non-converged case)" $?

# --- Duplicate matrix entries ---

# General matrix with duplicate entries: A should be [[2,-1],[-1,3]] after summing
cat > /tmp/dup_gen.mtx << 'EOF'
%%MatrixMarket matrix coordinate real general
2 2 5
1 1 1.0
1 1 1.0
1 2 -1.0
2 1 -1.0
2 2 3.0
EOF

cat > /tmp/dup_rhs.vec << 'EOF'
2
1.0
1.0
EOF

# System [[2,-1],[-1,3]] * x = [1,1] => x = [0.8, 0.6]
OUTPUT_DUP=$(./nlsolve --input /tmp/dup_gen.mtx --rhs /tmp/dup_rhs.vec --solver cg --tol 1e-10 2>/dev/null)
DUP_EC=$?
check "Duplicate entry matrix solve runs" $DUP_EC

echo "$OUTPUT_DUP" | grep -q "^converged: yes$"
check "Duplicate entry solve converges" $?

DUP_X0=$(echo "$OUTPUT_DUP" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
DUP_X1=$(echo "$OUTPUT_DUP" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys
x0, x1 = float('$DUP_X0'), float('$DUP_X1')
sys.exit(0 if abs(x0 - 0.8) < 1e-6 and abs(x1 - 0.6) < 1e-6 else 1)
" 2>/dev/null
check "Duplicate entry solution correct [0.8, 0.6]" $?

# Symmetric matrix with duplicate lower-triangle entries
# After summing: (1,1)=4, (2,1)=-1 (two -0.5), (2,2)=4
# Expanded: [[4,-1],[-1,4]]
cat > /tmp/dup_sym.mtx << 'EOF'
%%MatrixMarket matrix coordinate real symmetric
2 2 4
1 1 4.0
2 1 -0.5
2 1 -0.5
2 2 4.0
EOF

cat > /tmp/dup_sym_rhs.vec << 'EOF'
2
3.0
3.0
EOF

# System [[4,-1],[-1,4]] * x = [3,3] => x = [1,1]
OUTPUT_DSYM=$(./nlsolve --input /tmp/dup_sym.mtx --rhs /tmp/dup_sym_rhs.vec --solver cg --tol 1e-10 2>/dev/null)
check "Symmetric duplicate entry solve runs" $?

DSYM_X0=$(echo "$OUTPUT_DSYM" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
DSYM_X1=$(echo "$OUTPUT_DSYM" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys
x0, x1 = float('$DSYM_X0'), float('$DSYM_X1')
sys.exit(0 if abs(x0 - 1.0) < 1e-6 and abs(x1 - 1.0) < 1e-6 else 1)
" 2>/dev/null
check "Symmetric duplicate solution correct [1, 1]" $?

# Analyze with duplicate entries: verify correct nonzero count
ANALYSIS_DUP=$(./nlsolve --input /tmp/dup_gen.mtx --analyze 2>/dev/null)
echo "$ANALYSIS_DUP" | grep -q "^nonzeros: 4$"
check "Analyze with duplicates reports correct nnz (4 after merge)" $?

echo "$ANALYSIS_DUP" | grep -q "^dimension: 2$"
check "Analyze with duplicates reports correct dimension" $?

# --- Zero RHS vector ---

cat > /tmp/zero_rhs.vec << 'EOF'
3
0.0
0.0
0.0
EOF

# CG with zero RHS
OUTPUT_ZERO_CG=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/zero_rhs.vec --solver cg 2>/dev/null)
check "CG with zero RHS runs" $?

echo "$OUTPUT_ZERO_CG" | grep -q "^iterations: 0$"
check "CG zero RHS reports iterations: 0" $?

echo "$OUTPUT_ZERO_CG" | grep -q "^converged: yes$"
check "CG zero RHS reports converged: yes" $?

echo "$OUTPUT_ZERO_CG" | grep -q "^residual_norm: 0\.000000e+00$"
check "CG zero RHS reports residual_norm: 0.000000e+00" $?

ZR_X0=$(echo "$OUTPUT_ZERO_CG" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
ZR_X1=$(echo "$OUTPUT_ZERO_CG" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
ZR_X2=$(echo "$OUTPUT_ZERO_CG" | grep "^x\[2\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys
x = [float('$ZR_X0'), float('$ZR_X1'), float('$ZR_X2')]
sys.exit(0 if all(abs(v) < 1e-15 for v in x) else 1)
" 2>/dev/null
check "CG zero RHS solution is all zeros" $?

# BiCGSTAB with zero RHS
OUTPUT_ZERO_BICG=$(./nlsolve --input /tmp/nonsym.mtx --rhs /tmp/zero_rhs.vec --solver bicgstab 2>/dev/null)
check "BiCGSTAB with zero RHS runs" $?

echo "$OUTPUT_ZERO_BICG" | grep -q "^iterations: 0$"
check "BiCGSTAB zero RHS reports iterations: 0" $?

echo "$OUTPUT_ZERO_BICG" | grep -q "^converged: yes$"
check "BiCGSTAB zero RHS reports converged: yes" $?

echo "$OUTPUT_ZERO_BICG" | grep -q "^residual_norm: 0\.000000e+00$"
check "BiCGSTAB zero RHS reports residual_norm: 0.000000e+00" $?

# Zero RHS with format checks
echo "$OUTPUT_ZERO_CG" | grep -q "^solver: cg$"
check "CG zero RHS has solver field" $?

echo "$OUTPUT_ZERO_CG" | grep -q "^dimension: 3$"
check "CG zero RHS has dimension field" $?

echo "$OUTPUT_ZERO_CG" | grep -q "^solution:$"
check "CG zero RHS has solution header" $?

# --- SSOR with zero diagonal ---

# Matrix with zero diagonal at row 1: [[1,0,0],[0,0,1],[0,1,1]]
cat > /tmp/zerodiag_ssor.mtx << 'EOF'
%%MatrixMarket matrix coordinate real general
3 3 5
1 1 1.0
2 3 1.0
3 2 1.0
3 3 1.0
3 1 0.5
EOF

cat > /tmp/zerodiag_ssor_rhs.vec << 'EOF'
3
1.0
1.0
1.0
EOF

# Use BiCGSTAB+SSOR (not CG since matrix is non-symmetric)
OUTPUT_SSOR_ZD=$(./nlsolve --input /tmp/zerodiag_ssor.mtx --rhs /tmp/zerodiag_ssor_rhs.vec --solver bicgstab --precond ssor --maxiter 500 --tol 1e-6 2>/dev/null)
SSOR_ZD_EC=$?
check "SSOR with zero diagonal does not crash" $SSOR_ZD_EC

# Verify no NaN or Inf in output
echo "$OUTPUT_SSOR_ZD" | grep -qiE "nan|inf"
if [ $? -ne 0 ]; then
    check "SSOR zero diagonal output has no NaN/Inf" 0
else
    check "SSOR zero diagonal output has no NaN/Inf" 1
fi

# Verify it has proper output format
echo "$OUTPUT_SSOR_ZD" | grep -q "^solver: bicgstab$"
check "SSOR zero diagonal has solver field" $?

echo "$OUTPUT_SSOR_ZD" | grep -q "^preconditioner: ssor$"
check "SSOR zero diagonal has preconditioner field" $?

echo "$OUTPUT_SSOR_ZD" | grep -q "^residual_norm:"
check "SSOR zero diagonal has residual_norm field" $?

# --- True residual with RCM reordering ---

# The true residual must still be correct when RCM reordering is active.
# Run CG+RCM on 25x25 Laplacian and compare residual_norm with non-RCM solve.
# Both should report the same (or very close) true residual since it's coordinate-independent.
OUTPUT_TR_NO_RCM=$(./nlsolve --input /tmp/lap5.mtx --rhs /tmp/rhs25.vec --solver cg --tol 1e-10 2>/dev/null)
TR_NO_RCM_RNORM=$(echo "$OUTPUT_TR_NO_RCM" | grep "^residual_norm:" | awk '{print $2}')

OUTPUT_TR_RCM=$(./nlsolve --input /tmp/lap5.mtx --rhs /tmp/rhs25.vec --solver cg --reorder rcm --tol 1e-10 2>/dev/null)
TR_RCM_RNORM=$(echo "$OUTPUT_TR_RCM" | grep "^residual_norm:" | awk '{print $2}')
echo "$OUTPUT_TR_RCM" | grep -q "^converged: yes$"
check "CG+RCM converges on 25x25 Laplacian with true residual" $?

python3 -c "
import sys
no_rcm = float('$TR_NO_RCM_RNORM')
rcm = float('$TR_RCM_RNORM')
# Both are true residuals of the same system; should be very close
diff = abs(no_rcm - rcm)
# Accept if absolute difference < 1e-8 or relative difference < 1e-3
ok = diff < 1e-8 or diff / max(abs(no_rcm), 1e-15) < 1e-3
sys.exit(0 if ok else 1)
" 2>/dev/null
check "True residual with RCM matches non-RCM residual" $?

# --- Zero RHS with --history ---

# When RHS is zero, the solver should be short-circuited before any iterations.
# Therefore --history should produce NO iteration lines.
OUTPUT_ZH_CG=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/zero_rhs.vec --solver cg --history 2>/dev/null)
ZH_CG_EC=$?
check "CG zero RHS with --history runs" $ZH_CG_EC

HIST_LINES_ZH=$(echo "$OUTPUT_ZH_CG" | grep -c "^iter ")
if [ "$HIST_LINES_ZH" -eq 0 ]; then
    check "CG zero RHS with --history produces no iteration lines" 0
else
    check "CG zero RHS with --history produces no iteration lines" 1
fi

OUTPUT_ZH_BICG=$(./nlsolve --input /tmp/nonsym.mtx --rhs /tmp/zero_rhs.vec --solver bicgstab --history 2>/dev/null)
ZH_BICG_EC=$?
check "BiCGSTAB zero RHS with --history runs" $ZH_BICG_EC

HIST_LINES_ZH_BICG=$(echo "$OUTPUT_ZH_BICG" | grep -c "^iter ")
if [ "$HIST_LINES_ZH_BICG" -eq 0 ]; then
    check "BiCGSTAB zero RHS with --history produces no iteration lines" 0
else
    check "BiCGSTAB zero RHS with --history produces no iteration lines" 1
fi

# --- Zero RHS with preconditioner and reordering ---

# Zero RHS with preconditioner: verify correct output fields
cat > /tmp/zero_rhs_25.vec << 'EOF'
25
0.0
0.0
0.0
0.0
0.0
0.0
0.0
0.0
0.0
0.0
0.0
0.0
0.0
0.0
0.0
0.0
0.0
0.0
0.0
0.0
0.0
0.0
0.0
0.0
0.0
EOF

OUTPUT_ZR_PRECOND=$(./nlsolve --input /tmp/lap5.mtx --rhs /tmp/zero_rhs_25.vec --solver cg --precond jacobi --reorder rcm 2>/dev/null)
check "CG zero RHS with preconditioner+reordering runs" $?

echo "$OUTPUT_ZR_PRECOND" | grep -q "^preconditioner: jacobi$"
check "Zero RHS reports preconditioner: jacobi" $?

echo "$OUTPUT_ZR_PRECOND" | grep -q "^reordering: rcm$"
check "Zero RHS reports reordering: rcm" $?

echo "$OUTPUT_ZR_PRECOND" | grep -q "^iterations: 0$"
check "Zero RHS with precond+reorder reports iterations: 0" $?

echo "$OUTPUT_ZR_PRECOND" | grep -q "^converged: yes$"
check "Zero RHS with precond+reorder reports converged: yes" $?

echo "$OUTPUT_ZR_PRECOND" | grep -q "^residual_norm: 0\.000000e+00$"
check "Zero RHS with precond+reorder reports residual_norm: 0.000000e+00" $?

# Verify all 25 solution values are zero
ZR_PRECOND_NZERO=$(echo "$OUTPUT_ZR_PRECOND" | grep "^x\[" | grep -cv "0\.000000e+00$")
if [ "$ZR_PRECOND_NZERO" -eq 0 ]; then
    check "Zero RHS with precond+reorder all solution values zero" 0
else
    check "Zero RHS with precond+reorder all solution values zero" 1
fi

# --- IC(0) with duplicate diagonal entries ---

# If duplicates are not merged (summed), IC(0) factorization may get wrong diagonal
cat > /tmp/dup_ic0.mtx << 'EOF'
%%MatrixMarket matrix coordinate real general
2 2 5
1 1 1.0
1 1 2.0
1 2 -1.0
2 1 -1.0
2 2 3.0
EOF

cat > /tmp/dup_ic0_rhs.vec << 'EOF'
2
2.0
2.0
EOF

# A = [[3,-1],[-1,3]] (after summing dups), x = [1,1]
OUTPUT_DUP_IC=$(./nlsolve --input /tmp/dup_ic0.mtx --rhs /tmp/dup_ic0_rhs.vec --solver cg --precond ic0 --tol 1e-10 2>/dev/null)
echo "$OUTPUT_DUP_IC" | grep -q "^converged: yes$"
check "CG+IC(0) converges with duplicate diagonal entries" $?

DUP_IC_X0=$(echo "$OUTPUT_DUP_IC" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
DUP_IC_X1=$(echo "$OUTPUT_DUP_IC" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys
x0, x1 = float('$DUP_IC_X0'), float('$DUP_IC_X1')
sys.exit(0 if abs(x0 - 1.0) < 1e-6 and abs(x1 - 1.0) < 1e-6 else 1)
" 2>/dev/null
check "Duplicate diagonal merge correct for IC(0) solve [1,1]" $?

# --- Converged field interaction with true residual ---

# Run CG with extremely tight tolerance where convergence based on iterative
# residual might differ from true residual. Both converged and residual_norm
# must use the true residual.
OUTPUT_CONV_TIGHT=$(./nlsolve --input /tmp/lap5.mtx --rhs /tmp/rhs25.vec --solver cg --tol 1e-14 --maxiter 200 2>/dev/null)
CONV_TIGHT_STATUS=$(echo "$OUTPUT_CONV_TIGHT" | grep "^converged:" | awk '{print $2}')
CONV_TIGHT_RNORM=$(echo "$OUTPUT_CONV_TIGHT" | grep "^residual_norm:" | awk '{print $2}')
python3 -c "
import sys
rnorm = float('$CONV_TIGHT_RNORM')
status = '$CONV_TIGHT_STATUS'
# Verify: converged iff true residual < tol
tol = 1e-14
if rnorm < tol:
    sys.exit(0 if status == 'yes' else 1)
else:
    sys.exit(0 if status == 'no' else 1)
" 2>/dev/null
check "Converged field consistent with true residual at tight tolerance" $?

# ============================================================
# ROUND 4 TESTS
# ============================================================

# --- RCM on disconnected matrix ---

# Block diagonal: [[4,-1,0,0],[-1,4,0,0],[0,0,3,-1],[0,0,-1,3]]
# Two disconnected 2x2 components: {0,1} and {2,3}
cat > /tmp/disconnected.mtx << 'EOF'
%%MatrixMarket matrix coordinate real symmetric
4 4 6
1 1 4.0
2 1 -1.0
2 2 4.0
3 3 3.0
4 3 -1.0
4 4 3.0
EOF

cat > /tmp/disconnected_rhs.vec << 'EOF'
4
3.0
3.0
2.0
2.0
EOF

# [[4,-1,0,0],[-1,4,0,0],[0,0,3,-1],[0,0,-1,3]] * x = [3,3,2,2] => x = [1,1,1,1]
OUTPUT_DISC_RCM=$(./nlsolve --input /tmp/disconnected.mtx --rhs /tmp/disconnected_rhs.vec --solver cg --reorder rcm --tol 1e-10 2>/dev/null)
check "CG+RCM on disconnected matrix runs" $?

echo "$OUTPUT_DISC_RCM" | grep -q "^converged: yes$"
check "CG+RCM on disconnected matrix converges" $?

echo "$OUTPUT_DISC_RCM" | grep -q "^reordering: rcm$"
check "Disconnected matrix reports RCM reordering" $?

DISC_X0=$(echo "$OUTPUT_DISC_RCM" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
DISC_X1=$(echo "$OUTPUT_DISC_RCM" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
DISC_X2=$(echo "$OUTPUT_DISC_RCM" | grep "^x\[2\]" | awk -F'= ' '{print $2}')
DISC_X3=$(echo "$OUTPUT_DISC_RCM" | grep "^x\[3\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys
x = [float('$DISC_X0'), float('$DISC_X1'), float('$DISC_X2'), float('$DISC_X3')]
sys.exit(0 if all(abs(v - 1.0) < 1e-6 for v in x) else 1)
" 2>/dev/null
check "Disconnected RCM solution correct [1,1,1,1]" $?

# RCM solution on disconnected matrix must match non-RCM solution
OUTPUT_DISC_NO_RCM=$(./nlsolve --input /tmp/disconnected.mtx --rhs /tmp/disconnected_rhs.vec --solver cg --tol 1e-10 2>/dev/null)
DISC_NR_X0=$(echo "$OUTPUT_DISC_NO_RCM" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
DISC_NR_X1=$(echo "$OUTPUT_DISC_NO_RCM" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
DISC_NR_X2=$(echo "$OUTPUT_DISC_NO_RCM" | grep "^x\[2\]" | awk -F'= ' '{print $2}')
DISC_NR_X3=$(echo "$OUTPUT_DISC_NO_RCM" | grep "^x\[3\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys
rcm  = [float('$DISC_X0'), float('$DISC_X1'), float('$DISC_X2'), float('$DISC_X3')]
orig = [float('$DISC_NR_X0'), float('$DISC_NR_X1'), float('$DISC_NR_X2'), float('$DISC_NR_X3')]
sys.exit(0 if all(abs(rcm[i] - orig[i]) < 1e-8 for i in range(4)) else 1)
" 2>/dev/null
check "Disconnected RCM solution matches non-RCM solution" $?

# Analyze bandwidth of disconnected matrix (should be 1 for each 2x2 block)
DISC_ANALYSIS=$(./nlsolve --input /tmp/disconnected.mtx --analyze 2>/dev/null)
echo "$DISC_ANALYSIS" | grep -q "^dimension: 4$"
check "Disconnected matrix analysis dimension" $?

# Three disconnected components: singletons + pairs
cat > /tmp/disc3.mtx << 'EOF'
%%MatrixMarket matrix coordinate real general
5 5 7
1 1 2.0
2 2 3.0
2 3 -1.0
3 2 -1.0
3 3 3.0
4 4 1.0
5 5 5.0
EOF

cat > /tmp/disc3_rhs.vec << 'EOF'
5
2.0
2.0
2.0
1.0
5.0
EOF

# Diagonal blocks: [2], [[3,-1],[-1,3]], [1], [5]
# x = [1, 1, 1, 1, 1]
OUTPUT_DISC3_RCM=$(./nlsolve --input /tmp/disc3.mtx --rhs /tmp/disc3_rhs.vec --solver cg --reorder rcm --tol 1e-10 2>/dev/null)
check "CG+RCM on 3-component matrix runs" $?

echo "$OUTPUT_DISC3_RCM" | grep -q "^converged: yes$"
check "CG+RCM on 3-component matrix converges" $?

python3 -c "
import sys
vals = []
for i in range(5):
    import subprocess
    # Extract x[i] from output
output = '''$OUTPUT_DISC3_RCM'''
lines = output.strip().split('\n')
xs = {}
for line in lines:
    if line.startswith('x['):
        idx = int(line.split('[')[1].split(']')[0])
        val = float(line.split('= ')[1])
        xs[idx] = val
sys.exit(0 if all(abs(xs.get(i,999) - 1.0) < 1e-6 for i in range(5)) else 1)
" 2>/dev/null
check "3-component RCM solution correct [1,1,1,1,1]" $?

# --- GMRES basic functionality ---

# GMRES on 3x3 SPD system
OUTPUT_GMRES=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver gmres --tol 1e-10 2>/dev/null)
check "GMRES runs on 3x3 system" $?

echo "$OUTPUT_GMRES" | grep -q "^solver: gmres$"
check "GMRES output contains solver field" $?

echo "$OUTPUT_GMRES" | grep -q "^dimension: 3$"
check "GMRES output contains dimension field" $?

echo "$OUTPUT_GMRES" | grep -q "^converged: yes$"
check "GMRES converges on 3x3 SPD system" $?

GMRES_X0=$(echo "$OUTPUT_GMRES" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
GMRES_X1=$(echo "$OUTPUT_GMRES" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
GMRES_X2=$(echo "$OUTPUT_GMRES" | grep "^x\[2\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys
x = [float('$GMRES_X0'), float('$GMRES_X1'), float('$GMRES_X2')]
sys.exit(0 if all(abs(v - 1.0) < 1e-6 for v in x) else 1)
" 2>/dev/null
check "GMRES solution matches analytical [1,1,1]" $?

echo "$OUTPUT_GMRES" | grep -q "^iterations:"
check "GMRES output contains iterations field" $?

echo "$OUTPUT_GMRES" | grep -q "^residual_norm:"
check "GMRES output contains residual_norm field" $?

echo "$OUTPUT_GMRES" | grep -q "^solution:$"
check "GMRES output contains solution header" $?

# GMRES on non-symmetric system
OUTPUT_GMRES_NS=$(./nlsolve --input /tmp/nonsym.mtx --rhs /tmp/nonsym_rhs.vec --solver gmres --tol 1e-10 2>/dev/null)
check "GMRES runs on non-symmetric system" $?

echo "$OUTPUT_GMRES_NS" | grep -q "^converged: yes$"
check "GMRES converges on non-symmetric system" $?

GMRES_NS_X0=$(echo "$OUTPUT_GMRES_NS" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
GMRES_NS_X1=$(echo "$OUTPUT_GMRES_NS" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
GMRES_NS_X2=$(echo "$OUTPUT_GMRES_NS" | grep "^x\[2\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys
x = [float('$GMRES_NS_X0'), float('$GMRES_NS_X1'), float('$GMRES_NS_X2')]
sys.exit(0 if abs(x[0]-2.3)<1e-5 and abs(x[1]-2.2)<1e-5 and abs(x[2]-2.4)<1e-5 else 1)
" 2>/dev/null
check "GMRES non-symmetric solution matches analytical" $?

# GMRES with --history
OUTPUT_GMRES_HIST=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver gmres --tol 1e-10 --history 2>/dev/null)
echo "$OUTPUT_GMRES_HIST" | grep -q "^iter 1"
check "GMRES history prints iter 1" $?

GMRES_HIST_LINES=$(echo "$OUTPUT_GMRES_HIST" | grep -c "^iter ")
if [ "$GMRES_HIST_LINES" -ge 1 ]; then
    check "GMRES history has at least 1 iteration line" 0
else
    check "GMRES history has at least 1 iteration line" 1
fi

echo "$OUTPUT_GMRES_HIST" | grep "^iter " | head -1 | grep -qE "[0-9]\.[0-9]+e[+-][0-9]+"
check "GMRES history residual uses scientific notation" $?

# GMRES on 25x25 Laplacian
OUTPUT_GMRES_LAP=$(./nlsolve --input /tmp/lap5.mtx --rhs /tmp/rhs25.vec --solver gmres --tol 1e-8 2>/dev/null)
echo "$OUTPUT_GMRES_LAP" | grep -q "^converged: yes$"
check "GMRES converges on 25x25 Laplacian" $?

echo "$OUTPUT_GMRES_LAP" | grep -q "^dimension: 25$"
check "GMRES Laplacian dimension is 25" $?

# --- GMRES with preconditioners ---

OUTPUT_GMRES_JACOBI=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver gmres --precond jacobi --tol 1e-10 2>/dev/null)
echo "$OUTPUT_GMRES_JACOBI" | grep -q "^preconditioner: jacobi$"
check "GMRES+Jacobi preconditioner reported" $?

echo "$OUTPUT_GMRES_JACOBI" | grep -q "^converged: yes$"
check "GMRES+Jacobi converges" $?

OUTPUT_GMRES_SSOR=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver gmres --precond ssor --tol 1e-10 2>/dev/null)
echo "$OUTPUT_GMRES_SSOR" | grep -q "^preconditioner: ssor$"
check "GMRES+SSOR preconditioner reported" $?

echo "$OUTPUT_GMRES_SSOR" | grep -q "^converged: yes$"
check "GMRES+SSOR converges" $?

OUTPUT_GMRES_IC0=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver gmres --precond ic0 --tol 1e-10 2>/dev/null)
echo "$OUTPUT_GMRES_IC0" | grep -q "^preconditioner: ic0$"
check "GMRES+IC(0) preconditioner reported" $?

echo "$OUTPUT_GMRES_IC0" | grep -q "^converged: yes$"
check "GMRES+IC(0) converges" $?

# --- GMRES with --restart ---

OUTPUT_GMRES_R5=$(./nlsolve --input /tmp/lap5.mtx --rhs /tmp/rhs25.vec --solver gmres --restart 5 --tol 1e-8 --maxiter 200 2>/dev/null)
echo "$OUTPUT_GMRES_R5" | grep -q "^converged: yes$"
check "GMRES with restart=5 converges on Laplacian" $?

OUTPUT_GMRES_R2=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver gmres --restart 2 --tol 1e-10 2>/dev/null)
echo "$OUTPUT_GMRES_R2" | grep -q "^converged: yes$"
check "GMRES with restart=2 converges on 3x3" $?

GMRES_R2_X0=$(echo "$OUTPUT_GMRES_R2" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
GMRES_R2_X1=$(echo "$OUTPUT_GMRES_R2" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
GMRES_R2_X2=$(echo "$OUTPUT_GMRES_R2" | grep "^x\[2\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys
x = [float('$GMRES_R2_X0'), float('$GMRES_R2_X1'), float('$GMRES_R2_X2')]
sys.exit(0 if all(abs(v - 1.0) < 1e-6 for v in x) else 1)
" 2>/dev/null
check "GMRES restart=2 solution correct [1,1,1]" $?

# GMRES history with restart: iteration numbering must be globally sequential
OUTPUT_GMRES_R2_HIST=$(./nlsolve --input /tmp/lap5.mtx --rhs /tmp/rhs25.vec --solver gmres --restart 2 --tol 1e-8 --maxiter 200 --history 2>/dev/null)
GMRES_R2_ITERS=$(echo "$OUTPUT_GMRES_R2_HIST" | grep "^iterations:" | awk '{print $2}')
GMRES_R2_HIST_COUNT=$(echo "$OUTPUT_GMRES_R2_HIST" | grep -c "^iter ")
if [ "$GMRES_R2_HIST_COUNT" -eq "$GMRES_R2_ITERS" ]; then
    check "GMRES history line count matches iterations count" 0
else
    check "GMRES history line count matches iterations count" 1
fi

# Verify first history line is iter 1 and last is iter N (globally sequential)
FIRST_ITER=$(echo "$OUTPUT_GMRES_R2_HIST" | grep "^iter " | head -1 | awk '{print $2}' | tr -d ':')
LAST_ITER=$(echo "$OUTPUT_GMRES_R2_HIST" | grep "^iter " | tail -1 | awk '{print $2}' | tr -d ':')
if [ "$FIRST_ITER" = "1" ]; then
    check "GMRES history starts at iter 1" 0
else
    check "GMRES history starts at iter 1" 1
fi
if [ "$LAST_ITER" = "$GMRES_R2_ITERS" ]; then
    check "GMRES history ends at iter N (sequential numbering)" 0
else
    check "GMRES history ends at iter N (sequential numbering)" 1
fi

# --- GMRES with RCM reordering ---

OUTPUT_GMRES_RCM=$(./nlsolve --input /tmp/lap5.mtx --rhs /tmp/rhs25.vec --solver gmres --reorder rcm --tol 1e-8 2>/dev/null)
echo "$OUTPUT_GMRES_RCM" | grep -q "^converged: yes$"
check "GMRES+RCM converges on Laplacian" $?

echo "$OUTPUT_GMRES_RCM" | grep -q "^reordering: rcm$"
check "GMRES+RCM reports reordering" $?

# --- GMRES with zero RHS ---

OUTPUT_GMRES_ZERO=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/zero_rhs.vec --solver gmres 2>/dev/null)
check "GMRES with zero RHS runs" $?

echo "$OUTPUT_GMRES_ZERO" | grep -q "^iterations: 0$"
check "GMRES zero RHS reports iterations: 0" $?

echo "$OUTPUT_GMRES_ZERO" | grep -q "^converged: yes$"
check "GMRES zero RHS reports converged: yes" $?

echo "$OUTPUT_GMRES_ZERO" | grep -q "^residual_norm: 0\.000000e+00$"
check "GMRES zero RHS reports residual_norm: 0.000000e+00" $?

# --- GMRES non-convergence ---

OUTPUT_GMRES_NC=$(./nlsolve --input /tmp/lap5.mtx --rhs /tmp/rhs25.vec --solver gmres --maxiter 3 --tol 1e-14 2>/dev/null)
echo "$OUTPUT_GMRES_NC" | grep -q "^converged: no$"
check "GMRES reports non-convergence when maxiter too low" $?

GMRES_NC_ITERS=$(echo "$OUTPUT_GMRES_NC" | grep "^iterations:" | awk '{print $2}')
if [ "$GMRES_NC_ITERS" = "3" ]; then
    check "GMRES iterations equals maxiter when not converged" 0
else
    check "GMRES iterations equals maxiter when not converged" 1
fi

# --- GMRES true residual ---

OUTPUT_GMRES_TR=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver gmres --tol 1e-10 2>/dev/null)
GMRES_TR_RNORM=$(echo "$OUTPUT_GMRES_TR" | grep "^residual_norm:" | awk '{print $2}')
GMRES_TR_X0=$(echo "$OUTPUT_GMRES_TR" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
GMRES_TR_X1=$(echo "$OUTPUT_GMRES_TR" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
GMRES_TR_X2=$(echo "$OUTPUT_GMRES_TR" | grep "^x\[2\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys, math
A = [[4,-1,0],[-1,4,-1],[0,-1,4]]
x = [float('$GMRES_TR_X0'), float('$GMRES_TR_X1'), float('$GMRES_TR_X2')]
b = [3.0, 2.0, 3.0]
Ax = [sum(A[i][j]*x[j] for j in range(3)) for i in range(3)]
r = [b[i] - Ax[i] for i in range(3)]
rnorm = math.sqrt(sum(ri**2 for ri in r))
bnorm = math.sqrt(sum(bi**2 for bi in b))
true_res = rnorm / bnorm
reported = float('$GMRES_TR_RNORM')
sys.exit(0 if abs(true_res - reported) < 1e-10 else 1)
" 2>/dev/null
check "GMRES true residual matches independently computed value" $?

# --- GMRES error handling ---

check_error "Invalid restart value (0)" ./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver gmres --restart 0
check_error "Invalid restart value (-1)" ./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver gmres --restart -1
check_error "Restart without GMRES" ./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver cg --restart 5

# Unknown solver 'gmre' still fails
check_error "Unknown solver gmre" ./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver gmre

# --- GMRES on 3D Laplacian ---

OUTPUT_GMRES_3D=$(./nlsolve --input /tmp/lap3d3_solve.mtx --rhs /tmp/rhs27.vec --solver gmres --tol 1e-6 --precond jacobi 2>/dev/null)
echo "$OUTPUT_GMRES_3D" | grep -q "^dimension: 27$"
check "GMRES on 3D Laplacian has dimension 27" $?

echo "$OUTPUT_GMRES_3D" | grep -q "^converged: yes$"
check "GMRES+Jacobi converges on 3D Laplacian" $?

# --- GMRES edge cases ---

# GMRES with restart=1 (edge case — degenerates to restarted 1D Krylov)
OUTPUT_GMRES_R1=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver gmres --restart 1 --tol 1e-8 --maxiter 500 2>/dev/null)
echo "$OUTPUT_GMRES_R1" | grep -q "^converged: yes$"
check "GMRES with restart=1 converges on 3x3" $?

GMRES_R1_X0=$(echo "$OUTPUT_GMRES_R1" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
GMRES_R1_X1=$(echo "$OUTPUT_GMRES_R1" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
GMRES_R1_X2=$(echo "$OUTPUT_GMRES_R1" | grep "^x\[2\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys
x = [float('$GMRES_R1_X0'), float('$GMRES_R1_X1'), float('$GMRES_R1_X2')]
sys.exit(0 if all(abs(v - 1.0) < 1e-6 for v in x) else 1)
" 2>/dev/null
check "GMRES restart=1 solution correct [1,1,1]" $?

# GMRES with restart=1 + history: verify every iter line is sequential
OUTPUT_GMRES_R1_HIST=$(./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver gmres --restart 1 --tol 1e-8 --maxiter 500 --history 2>/dev/null)
python3 -c "
import sys
output = '''$OUTPUT_GMRES_R1_HIST'''
lines = [l for l in output.split('\n') if l.startswith('iter ')]
for i, line in enumerate(lines):
    num = int(line.split(':')[0].split()[1])
    if num != i + 1:
        sys.exit(1)
sys.exit(0)
" 2>/dev/null
check "GMRES restart=1 history has strictly sequential numbering" $?

# GMRES with preconditioner on disconnected matrix
OUTPUT_GMRES_DISC=$(./nlsolve --input /tmp/disconnected.mtx --rhs /tmp/disconnected_rhs.vec --solver gmres --precond jacobi --tol 1e-10 2>/dev/null)
echo "$OUTPUT_GMRES_DISC" | grep -q "^converged: yes$"
check "GMRES+Jacobi on disconnected matrix converges" $?

GMRES_DISC_X0=$(echo "$OUTPUT_GMRES_DISC" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
GMRES_DISC_X3=$(echo "$OUTPUT_GMRES_DISC" | grep "^x\[3\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys
sys.exit(0 if abs(float('$GMRES_DISC_X0') - 1.0) < 1e-6 and abs(float('$GMRES_DISC_X3') - 1.0) < 1e-6 else 1)
" 2>/dev/null
check "GMRES+Jacobi disconnected solution correct" $?

# GMRES+RCM on disconnected matrix
OUTPUT_GMRES_DISC_RCM=$(./nlsolve --input /tmp/disconnected.mtx --rhs /tmp/disconnected_rhs.vec --solver gmres --reorder rcm --tol 1e-10 2>/dev/null)
echo "$OUTPUT_GMRES_DISC_RCM" | grep -q "^converged: yes$"
check "GMRES+RCM on disconnected matrix converges" $?

# GMRES default restart is 30 (verify behavior same as explicit restart=30)
OUTPUT_GMRES_DEFAULT=$(./nlsolve --input /tmp/lap5.mtx --rhs /tmp/rhs25.vec --solver gmres --tol 1e-8 2>/dev/null)
OUTPUT_GMRES_R30=$(./nlsolve --input /tmp/lap5.mtx --rhs /tmp/rhs25.vec --solver gmres --restart 30 --tol 1e-8 2>/dev/null)
GMRES_DEF_ITERS=$(echo "$OUTPUT_GMRES_DEFAULT" | grep "^iterations:" | awk '{print $2}')
GMRES_R30_ITERS=$(echo "$OUTPUT_GMRES_R30" | grep "^iterations:" | awk '{print $2}')
if [ "$GMRES_DEF_ITERS" = "$GMRES_R30_ITERS" ]; then
    check "GMRES default restart matches explicit restart=30" 0
else
    check "GMRES default restart matches explicit restart=30" 1
fi

# ============================================================
# ROUND 5 TESTS: Numerical error partial output / fallback
# ============================================================

# --- CG non-SPD partial output: true residual correctness ---

# The true residual of the partial solution should match reported residual_norm
NPD_RNORM=$(echo "$STDOUT_NPD" | grep "^residual_norm:" | awk '{print $2}')
NPD_X0=$(echo "$STDOUT_NPD" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
NPD_X1=$(echo "$STDOUT_NPD" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys, math
A = [[1,2],[2,1]]
x = [float('$NPD_X0'), float('$NPD_X1')]
b = [1.0, -1.0]
Ax = [sum(A[i][j]*x[j] for j in range(2)) for i in range(2)]
r = [b[i] - Ax[i] for i in range(2)]
rnorm = math.sqrt(sum(ri**2 for ri in r))
bnorm = math.sqrt(sum(bi**2 for bi in b))
true_res = rnorm / bnorm
reported = float('$NPD_RNORM')
# Allow small tolerance since both should be computed from same data
sys.exit(0 if abs(true_res - reported) / max(true_res, 1e-15) < 1e-6 else 1)
" 2>/dev/null
check "CG non-SPD residual_norm matches true residual of partial solution" $?

# --- CG non-SPD with --history: history lines should be output before break ---

STDOUT_NPD_HIST=$(./nlsolve --input /tmp/indef.mtx --rhs /tmp/indef_rhs.vec --solver cg --tol 1e-10 --history 2>/tmp/errtest_npd_hist_stderr)
EXITCODE_NPD_HIST=$?
STDERR_NPD_HIST=$(cat /tmp/errtest_npd_hist_stderr)

if [ "$EXITCODE_NPD_HIST" -eq 0 ]; then
    check "CG non-SPD with --history exits zero" 0
else
    check "CG non-SPD with --history exits zero" 1
fi

if [ -z "$STDERR_NPD_HIST" ]; then
    check "CG non-SPD with --history stderr is empty" 0
else
    check "CG non-SPD with --history stderr is empty" 1
fi

echo "$STDOUT_NPD_HIST" | grep -q "^converged: no$"
check "CG non-SPD with --history reports converged: no" $?

# --- BiCGSTAB breakdown partial output: true residual correctness ---

BK_RNORM=$(echo "$STDOUT_BK" | grep "^residual_norm:" | awk '{print $2}')
BK_X0=$(echo "$STDOUT_BK" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
BK_X1=$(echo "$STDOUT_BK" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys, math
A = [[1,1],[1,1]]
x = [float('$BK_X0'), float('$BK_X1')]
b = [1.0, 0.0]
Ax = [sum(A[i][j]*x[j] for j in range(2)) for i in range(2)]
r = [b[i] - Ax[i] for i in range(2)]
rnorm = math.sqrt(sum(ri**2 for ri in r))
bnorm = math.sqrt(sum(bi**2 for bi in b))
true_res = rnorm / bnorm
reported = float('$BK_RNORM')
sys.exit(0 if abs(true_res - reported) / max(true_res, 1e-15) < 1e-6 else 1)
" 2>/dev/null
check "BiCGSTAB breakdown residual_norm matches true residual of partial solution" $?

# --- BiCGSTAB breakdown with --history ---

STDOUT_BK_HIST=$(./nlsolve --input /tmp/singular.mtx --rhs /tmp/singular_rhs.vec --solver bicgstab --tol 1e-10 --history 2>/tmp/errtest_bk_hist_stderr)
EXITCODE_BK_HIST=$?
STDERR_BK_HIST=$(cat /tmp/errtest_bk_hist_stderr)

if [ "$EXITCODE_BK_HIST" -eq 0 ]; then
    check "BiCGSTAB breakdown with --history exits zero" 0
else
    check "BiCGSTAB breakdown with --history exits zero" 1
fi

if [ -z "$STDERR_BK_HIST" ]; then
    check "BiCGSTAB breakdown with --history stderr is empty" 0
else
    check "BiCGSTAB breakdown with --history stderr is empty" 1
fi

echo "$STDOUT_BK_HIST" | grep -q "^converged: no$"
check "BiCGSTAB breakdown with --history reports converged: no" $?

# --- IC(0) fallback: solution correctness ---

# The zero_diag matrix [[4,-1,0],[0(missing),0,0],[-1,0,4]] has zero at (2,2)
# But the expanded symmetric matrix is [[4,-1,0],[-1,0,-1],[0,-1,4]]
# This is singular (row 2 sums to -2, not diag dominant), so CG may not converge.
# Use a different test: matrix where IC(0) fails at a non-positive pivot during factorization
# but the system is still solvable without preconditioner.

# 3x3 matrix that is SPD but IC(0) factorization encounters non-positive pivot
# Matrix: [[1,-1,0],[-1,2,-1],[0,-1,1]] — this is positive semidefinite (singular), not good
# Use: row 2 has zero diagonal in lower triangle storage (missing entry)
# The zero_diag.mtx already covers this. Let's verify the fallback produces output with correct format.

# Better test: use BiCGSTAB with IC(0) fallback on the zero_diag matrix
STDOUT_IC0_BICG=$(./nlsolve --input /tmp/zero_diag.mtx --rhs /tmp/test3x3_rhs.vec --solver bicgstab --precond ic0 --tol 1e-6 --maxiter 500 2>/tmp/errtest_ic0_bicg_stderr)
EXITCODE_IC0_BICG=$?
STDERR_IC0_BICG=$(cat /tmp/errtest_ic0_bicg_stderr)

if [ "$EXITCODE_IC0_BICG" -eq 0 ]; then
    check "IC(0) fallback with BiCGSTAB exits zero" 0
else
    check "IC(0) fallback with BiCGSTAB exits zero" 1
fi

if [ -z "$STDERR_IC0_BICG" ]; then
    check "IC(0) fallback with BiCGSTAB stderr is empty" 0
else
    check "IC(0) fallback with BiCGSTAB stderr is empty" 1
fi

echo "$STDOUT_IC0_BICG" | grep -q "^preconditioner: none$"
check "IC(0) fallback with BiCGSTAB reports preconditioner: none" $?

echo "$STDOUT_IC0_BICG" | grep -q "^solver: bicgstab$"
check "IC(0) fallback with BiCGSTAB reports solver: bicgstab" $?

# --- IC(0) fallback with GMRES ---

STDOUT_IC0_GMRES=$(./nlsolve --input /tmp/zero_diag.mtx --rhs /tmp/test3x3_rhs.vec --solver gmres --precond ic0 --tol 1e-6 --maxiter 500 2>/tmp/errtest_ic0_gmres_stderr)
EXITCODE_IC0_GMRES=$?
STDERR_IC0_GMRES=$(cat /tmp/errtest_ic0_gmres_stderr)

if [ "$EXITCODE_IC0_GMRES" -eq 0 ]; then
    check "IC(0) fallback with GMRES exits zero" 0
else
    check "IC(0) fallback with GMRES exits zero" 1
fi

if [ -z "$STDERR_IC0_GMRES" ]; then
    check "IC(0) fallback with GMRES stderr is empty" 0
else
    check "IC(0) fallback with GMRES stderr is empty" 1
fi

echo "$STDOUT_IC0_GMRES" | grep -q "^preconditioner: none$"
check "IC(0) fallback with GMRES reports preconditioner: none" $?

echo "$STDOUT_IC0_GMRES" | grep -q "^solver: gmres$"
check "IC(0) fallback with GMRES reports solver: gmres" $?

# --- IC(0) fallback with RCM reordering ---

STDOUT_IC0_RCM=$(./nlsolve --input /tmp/zero_diag.mtx --rhs /tmp/test3x3_rhs.vec --solver cg --precond ic0 --reorder rcm --tol 1e-10 2>/tmp/errtest_ic0_rcm_stderr)
EXITCODE_IC0_RCM=$?
STDERR_IC0_RCM=$(cat /tmp/errtest_ic0_rcm_stderr)

if [ "$EXITCODE_IC0_RCM" -eq 0 ]; then
    check "IC(0) fallback with RCM exits zero" 0
else
    check "IC(0) fallback with RCM exits zero" 1
fi

if [ -z "$STDERR_IC0_RCM" ]; then
    check "IC(0) fallback with RCM stderr is empty" 0
else
    check "IC(0) fallback with RCM stderr is empty" 1
fi

echo "$STDOUT_IC0_RCM" | grep -q "^preconditioner: none$"
check "IC(0) fallback with RCM reports preconditioner: none" $?

echo "$STDOUT_IC0_RCM" | grep -q "^reordering: rcm$"
check "IC(0) fallback with RCM reports reordering: rcm" $?

# --- IC(0) fallback solution correctness with GMRES ---

# The zero_diag matrix [[4,-1,0],[-1,0,-1],[0,-1,4]] is nonsingular (det=-8).
# IC(0) fails (missing diagonal at row 2), falls back to none.
# GMRES can solve non-SPD systems. Verify solution correctness.
# System: [[4,-1,0],[-1,0,-1],[0,-1,4]] * x = [3,2,3]
# Solution: x = [-1, -7, -1]

STDOUT_IC0_CORRECT=$(./nlsolve --input /tmp/zero_diag.mtx --rhs /tmp/test3x3_rhs.vec --solver gmres --precond ic0 --tol 1e-8 --maxiter 500 2>/tmp/errtest_ic0_correct_stderr)
EXITCODE_IC0_CORRECT=$?
STDERR_IC0_CORRECT=$(cat /tmp/errtest_ic0_correct_stderr)

if [ "$EXITCODE_IC0_CORRECT" -eq 0 ]; then
    check "IC(0) fallback GMRES correctness exits zero" 0
else
    check "IC(0) fallback GMRES correctness exits zero" 1
fi

if [ -z "$STDERR_IC0_CORRECT" ]; then
    check "IC(0) fallback GMRES correctness stderr is empty" 0
else
    check "IC(0) fallback GMRES correctness stderr is empty" 1
fi

echo "$STDOUT_IC0_CORRECT" | grep -q "^preconditioner: none$"
check "IC(0) fallback GMRES correctness reports preconditioner: none" $?

echo "$STDOUT_IC0_CORRECT" | grep -q "^converged:"
check "IC(0) fallback GMRES correctness has converged field" $?

IC0_CORR_X0=$(echo "$STDOUT_IC0_CORRECT" | grep "^x\[0\]" | awk -F'= ' '{print $2}')
IC0_CORR_X1=$(echo "$STDOUT_IC0_CORRECT" | grep "^x\[1\]" | awk -F'= ' '{print $2}')
IC0_CORR_X2=$(echo "$STDOUT_IC0_CORRECT" | grep "^x\[2\]" | awk -F'= ' '{print $2}')
python3 -c "
import sys
x = [float('$IC0_CORR_X0'), float('$IC0_CORR_X1'), float('$IC0_CORR_X2')]
expected = [-1.0, -7.0, -1.0]
sys.exit(0 if all(abs(x[i] - expected[i]) < 1e-4 for i in range(3)) else 1)
" 2>/dev/null
check "IC(0) fallback GMRES solution correct [-1,-7,-1]" $?

# --- CG non-SPD with preconditioner (Jacobi): partial output ---

STDOUT_NPD_JAC=$(./nlsolve --input /tmp/indef.mtx --rhs /tmp/indef_rhs.vec --solver cg --precond jacobi --tol 1e-10 2>/tmp/errtest_npd_jac_stderr)
EXITCODE_NPD_JAC=$?
STDERR_NPD_JAC=$(cat /tmp/errtest_npd_jac_stderr)

if [ "$EXITCODE_NPD_JAC" -eq 0 ]; then
    check "CG non-SPD with Jacobi exits zero" 0
else
    check "CG non-SPD with Jacobi exits zero" 1
fi

if [ -z "$STDERR_NPD_JAC" ]; then
    check "CG non-SPD with Jacobi stderr is empty" 0
else
    check "CG non-SPD with Jacobi stderr is empty" 1
fi

echo "$STDOUT_NPD_JAC" | grep -q "^preconditioner: jacobi$"
check "CG non-SPD with Jacobi reports preconditioner: jacobi" $?

echo "$STDOUT_NPD_JAC" | grep -q "^converged: no$"
check "CG non-SPD with Jacobi reports converged: no" $?

# --- Verify input validation errors still work (spot checks) ---

# These must still exit non-zero with stderr error, unchanged from before
check_error "Missing input file still errors" ./nlsolve --input /tmp/truly_nonexistent_file.mtx --rhs /tmp/test3x3_rhs.vec --solver cg

check_error "Unknown solver still errors" ./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver foobar2

check_error "Dimension mismatch still errors" ./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/rhs_wrong_dim.vec --solver cg

check_error "Invalid restart value still errors" ./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver gmres --restart 0

# Summary
echo ""
echo "================================"
echo "Results: $PASS passed, $FAIL failed, $TOTAL total"
echo "================================"

if [ $TOTAL -eq 0 ]; then
    REWARD="0.0"
elif [ $FAIL -eq 0 ]; then
    REWARD="1.0"
else
    if [ "$PASS" -eq "$TOTAL" ]; then REWARD="1.0"; else REWARD="0.0"; fi
fi

mkdir -p /logs/verifier
echo "$REWARD" > /logs/verifier/reward.txt
echo "Reward: $REWARD"
