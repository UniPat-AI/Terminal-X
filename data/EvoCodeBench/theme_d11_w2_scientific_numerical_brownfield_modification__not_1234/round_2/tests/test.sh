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

check_error "Unknown solver name" ./nlsolve --input /tmp/test3x3.mtx --rhs /tmp/test3x3_rhs.vec --solver gmres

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

# --- IC(0) on matrix with zero diagonal ---

cat > /tmp/zero_diag.mtx << 'EOF'
%%MatrixMarket matrix coordinate real symmetric
3 3 4
1 1 4.0
2 1 -1.0
3 2 -1.0
3 3 4.0
EOF

check_error "IC(0) on matrix with zero diagonal" ./nlsolve --input /tmp/zero_diag.mtx --rhs /tmp/test3x3_rhs.vec --solver cg --precond ic0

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

# --- CG on non-positive-definite matrix ---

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

STDOUT_NPD=$(./nlsolve --input /tmp/indef.mtx --rhs /tmp/indef_rhs.vec --solver cg --tol 1e-10 2>/tmp/errtest_npd_stderr)
EXITCODE_NPD=$?
STDERR_NPD=$(cat /tmp/errtest_npd_stderr)

	if [ "$EXITCODE_NPD" -eq 1 ]; then
	    check "CG non-SPD detection exits with code 1" 0
	else
	    check "CG non-SPD detection exits with code 1" 1
	fi

	printf '%s' "$STDERR_NPD" | grep -qE '^error: .+'
	check "CG non-SPD stderr is a single error line" $?

	if [ "$(printf '%s' "$STDERR_NPD" | grep -c '^')" -eq 1 ]; then
	    check "CG non-SPD stderr has exactly one line" 0
	else
	    check "CG non-SPD stderr has exactly one line" 1
	fi

	echo "$STDERR_NPD" | grep -qi "not positive definite"
	check "CG non-SPD stderr contains 'not positive definite'" $?

if [ -z "$STDOUT_NPD" ]; then
    check "CG non-SPD stdout is empty" 0
else
    check "CG non-SPD stdout is empty" 1
fi

# --- BiCGSTAB numerical breakdown ---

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

STDOUT_BK=$(./nlsolve --input /tmp/singular.mtx --rhs /tmp/singular_rhs.vec --solver bicgstab --tol 1e-10 2>/tmp/errtest_bk_stderr)
EXITCODE_BK=$?
STDERR_BK=$(cat /tmp/errtest_bk_stderr)

	if [ "$EXITCODE_BK" -eq 1 ]; then
	    check "BiCGSTAB breakdown exits with code 1" 0
	else
	    check "BiCGSTAB breakdown exits with code 1" 1
	fi

	printf '%s' "$STDERR_BK" | grep -qE '^error: .+'
	check "BiCGSTAB breakdown stderr is a single error line" $?

	if [ "$(printf '%s' "$STDERR_BK" | grep -c '^')" -eq 1 ]; then
	    check "BiCGSTAB breakdown stderr has exactly one line" 0
	else
	    check "BiCGSTAB breakdown stderr has exactly one line" 1
	fi

	echo "$STDERR_BK" | grep -qi "breakdown"
	check "BiCGSTAB breakdown stderr contains 'breakdown'" $?

if [ -z "$STDOUT_BK" ]; then
    check "BiCGSTAB breakdown stdout is empty" 0
else
    check "BiCGSTAB breakdown stdout is empty" 1
fi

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
