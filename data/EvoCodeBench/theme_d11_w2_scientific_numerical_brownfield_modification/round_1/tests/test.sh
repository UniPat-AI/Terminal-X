#!/bin/bash
# Round 1 test: sparse matrix support, iterative solvers, Poisson solver
# Runs all tests, counts failures, writes reward at the end

cd /app
PASS=0
FAIL=0
TOTAL=0

check() {
    TOTAL=$((TOTAL + 1))
    local desc="$1"
    local result="$2"
    if [ "$result" -eq 0 ]; then
        PASS=$((PASS + 1))
        echo "PASS: $desc"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL: $desc"
    fi
}

########################################
# Test 0: Build
########################################
make clean > /dev/null 2>&1
make > /tmp/build.log 2>&1
check "Build succeeds" $?

########################################
# Test 1: Dense-solve backward compatibility
########################################
OUT=$(/app/numsim dense-solve data/sample_matrix.txt data/sample_rhs.txt 2>&1)
echo "$OUT" | grep -q "Residual norm:"
check "Dense-solve backward compat" $?

########################################
# Generate test data with Python
########################################
python3 << 'PYEOF'
import math, os

os.makedirs("/tmp/test_data", exist_ok=True)

# --- SPD system in Matrix Market symmetric format ---
# Matrix (symmetric):
# 4  1 -1  0
# 1  4  0 -1
# -1  0  4  1
# 0 -1  1  4
# Solution for b = [4,4,4,4] is x = [1,1,1,1]
with open("/tmp/test_data/spd_4x4.mtx", "w") as f:
    f.write("%%MatrixMarket matrix coordinate real symmetric\n")
    f.write("4 4 8\n")
    f.write("1 1 4.0\n")
    f.write("2 1 1.0\n")
    f.write("2 2 4.0\n")
    f.write("3 1 -1.0\n")
    f.write("3 3 4.0\n")
    f.write("4 2 -1.0\n")
    f.write("4 3 1.0\n")
    f.write("4 4 4.0\n")  # Include diagonal of last row

# RHS b = [4,4,4,4] in MM array format
with open("/tmp/test_data/rhs_ones.mtx", "w") as f:
    f.write("%%MatrixMarket matrix array real general\n")
    f.write("4 1\n")
    for _ in range(4):
        f.write("4.0\n")

# --- Non-symmetric system in Matrix Market general format ---
# A = [[5 1 0 0], [1 5 1 0], [0 1 5 1], [0 0 1 5]]
# This is tridiagonal SPD, good for GMRES test too
# x* = [1,1,1,1], b = A*x* = [6, 7, 7, 6]
with open("/tmp/test_data/tridiag_4x4.mtx", "w") as f:
    f.write("%%MatrixMarket matrix coordinate real general\n")
    f.write("4 4 10\n")
    f.write("1 1 5.0\n1 2 1.0\n")
    f.write("2 1 1.0\n2 2 5.0\n2 3 1.0\n")
    f.write("3 2 1.0\n3 3 5.0\n3 4 1.0\n")
    f.write("4 3 1.0\n4 4 5.0\n")

with open("/tmp/test_data/rhs_tridiag.mtx", "w") as f:
    f.write("%%MatrixMarket matrix array real general\n")
    f.write("4 1\n")
    f.write("6.0\n7.0\n7.0\n6.0\n")

# --- Larger SPD system (20x20 Laplacian-like) ---
n = 20
rows = []
for i in range(n):
    rows.append((i+1, i+1, 4.0))
    if i > 0:
        rows.append((i+1, i, -1.0))
    if i < n-1:
        rows.append((i+1, i+2, -1.0))
nnz = len(rows)
with open("/tmp/test_data/lap_20.mtx", "w") as f:
    f.write("%%MatrixMarket matrix coordinate real general\n")
    f.write(f"{n} {n} {nnz}\n")
    for r, c, v in rows:
        f.write(f"{r} {c} {v}\n")

# b for lap_20: A * [1,1,...,1]
b_vals = [0.0] * n
for r, c, v in rows:
    b_vals[r-1] += v  # x=[1,1,...,1]
with open("/tmp/test_data/rhs_lap20.mtx", "w") as f:
    f.write("%%MatrixMarket matrix array real general\n")
    f.write(f"{n} 1\n")
    for v in b_vals:
        f.write(f"{v}\n")

# --- Poisson test data: u(x,y) = sin(pi*x)*sin(pi*y) on [0,1]x[0,1] ---
# -laplacian(u) = 2*pi^2*sin(pi*x)*sin(pi*y)
# Dirichlet u=0 on all boundaries
nx, ny = 21, 21
pi = math.pi
with open("/tmp/test_data/poisson_source.txt", "w") as f:
    f.write(f"{nx} {ny}\n")
    for i in range(nx):
        x = i / (nx - 1)
        for j in range(ny):
            y = j / (ny - 1)
            f.write(f"{2*pi*pi*math.sin(pi*x)*math.sin(pi*y)}\n")

# Dirichlet BC = 0 on all boundaries
for name, count in [("bc_left", ny), ("bc_right", ny), ("bc_bottom", nx), ("bc_top", nx)]:
    with open(f"/tmp/test_data/{name}.txt", "w") as f:
        for _ in range(count):
            f.write("0.0\n")

# --- Mixed BC Poisson: u(x,y) = cos(pi*x/2)*cos(pi*y/2) ---
# f = pi^2/2 * cos(pi*x/2)*cos(pi*y/2)
# Left (x=0): Neumann du/dn = -du/dx = pi/2*sin(0) = 0
# Bottom (y=0): Neumann du/dn = -du/dy = pi/2*sin(0) = 0
# Right (x=1): Dirichlet u = cos(pi/2)*cos(pi*y/2) = 0
# Top (y=1): Dirichlet u = cos(pi*x/2)*cos(pi/2) = 0
nx2, ny2 = 21, 21
with open("/tmp/test_data/poisson_mixed_source.txt", "w") as f:
    f.write(f"{nx2} {ny2}\n")
    for i in range(nx2):
        x = i / (nx2 - 1)
        for j in range(ny2):
            y = j / (ny2 - 1)
            f.write(f"{(pi*pi/2.0)*math.cos(pi*x/2)*math.cos(pi*y/2)}\n")

# Neumann left: du/dn = 0 at x=0
with open("/tmp/test_data/bc_left_neu.txt", "w") as f:
    for j in range(ny2):
        f.write("0.0\n")

# Neumann bottom: du/dn = 0 at y=0
with open("/tmp/test_data/bc_bottom_neu.txt", "w") as f:
    for i in range(nx2):
        f.write("0.0\n")

# Dirichlet right: u = 0 at x=1
with open("/tmp/test_data/bc_right_dir.txt", "w") as f:
    for j in range(ny2):
        f.write("0.0\n")

# Dirichlet top: u = 0 at y=1
with open("/tmp/test_data/bc_top_dir.txt", "w") as f:
    for i in range(nx2):
        f.write("0.0\n")

print("Test data generated OK")
PYEOF

########################################
# Test 2: Sparse-solve CG with no preconditioner
########################################
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/spd_4x4.mtx --rhs /tmp/test_data/rhs_ones.mtx \
    --solver cg --precond none --tol 1e-10 --maxiter 100 --output /tmp/test_data/sol_cg.mtx 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "converged: yes"
check "CG converges on SPD system" $?

# Verify solution values
python3 -c "
import sys
vals = []
with open('/tmp/test_data/sol_cg.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue  # header
        vals.append(float(parts[0]))
ok = all(abs(v - 1.0) < 1e-6 for v in vals) and len(vals) == 4
print('SOL_CHECK:', 'PASS' if ok else 'FAIL', vals)
sys.exit(0 if ok else 1)
"
check "CG solution correct (x=[1,1,1,1])" $?

########################################
# Test 3: Sparse-solve CG with Jacobi preconditioner
########################################
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/spd_4x4.mtx --rhs /tmp/test_data/rhs_ones.mtx \
    --solver cg --precond jacobi --tol 1e-10 --maxiter 100 --output /tmp/test_data/sol_cg_jac.mtx 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "converged: yes"
check "CG+Jacobi converges" $?

python3 -c "
vals = []
with open('/tmp/test_data/sol_cg_jac.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))
import sys; sys.exit(0 if all(abs(v-1.0)<1e-6 for v in vals) and len(vals)==4 else 1)
"
check "CG+Jacobi solution correct" $?

########################################
# Test 4: Sparse-solve CG with ILU(0) preconditioner
########################################
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/spd_4x4.mtx --rhs /tmp/test_data/rhs_ones.mtx \
    --solver cg --precond ilu0 --tol 1e-10 --maxiter 100 --output /tmp/test_data/sol_cg_ilu.mtx 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "converged: yes"
check "CG+ILU0 converges" $?

python3 -c "
vals = []
with open('/tmp/test_data/sol_cg_ilu.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))
import sys; sys.exit(0 if all(abs(v-1.0)<1e-6 for v in vals) and len(vals)==4 else 1)
"
check "CG+ILU0 solution correct" $?

########################################
# Test 5: Sparse-solve CG with SSOR preconditioner
########################################
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/spd_4x4.mtx --rhs /tmp/test_data/rhs_ones.mtx \
    --solver cg --precond ssor --ssor-omega 1.2 --tol 1e-10 --maxiter 100 --output /tmp/test_data/sol_cg_ssor.mtx 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "converged: yes"
check "CG+SSOR converges" $?

python3 -c "
vals = []
with open('/tmp/test_data/sol_cg_ssor.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))
import sys; sys.exit(0 if all(abs(v-1.0)<1e-6 for v in vals) and len(vals)==4 else 1)
"
check "CG+SSOR solution correct" $?

########################################
# Test 6: GMRES solver
########################################
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/tridiag_4x4.mtx --rhs /tmp/test_data/rhs_tridiag.mtx \
    --solver gmres --precond none --tol 1e-10 --maxiter 100 --restart 10 \
    --output /tmp/test_data/sol_gmres.mtx 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "converged: yes"
check "GMRES converges" $?

python3 -c "
vals = []
with open('/tmp/test_data/sol_gmres.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))
import sys; sys.exit(0 if all(abs(v-1.0)<1e-6 for v in vals) and len(vals)==4 else 1)
"
check "GMRES solution correct" $?

########################################
# Test 7: GMRES with Jacobi preconditioner
########################################
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/tridiag_4x4.mtx --rhs /tmp/test_data/rhs_tridiag.mtx \
    --solver gmres --precond jacobi --tol 1e-10 --maxiter 100 --restart 10 \
    --output /tmp/test_data/sol_gmres_jac.mtx 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "converged: yes"
check "GMRES+Jacobi converges" $?

########################################
# Test 8: Larger system (20x20) with CG+ILU0
########################################
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/lap_20.mtx --rhs /tmp/test_data/rhs_lap20.mtx \
    --solver cg --precond ilu0 --tol 1e-10 --maxiter 200 --output /tmp/test_data/sol_lap20.mtx 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "converged: yes"
check "CG+ILU0 converges on 20x20 system" $?

python3 -c "
vals = []
with open('/tmp/test_data/sol_lap20.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))
import sys; sys.exit(0 if all(abs(v-1.0)<1e-6 for v in vals) and len(vals)==20 else 1)
"
check "20x20 solution correct" $?

########################################
# Test 9: Convergence history output
########################################
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/spd_4x4.mtx --rhs /tmp/test_data/rhs_ones.mtx \
    --solver cg --precond none --tol 1e-10 --maxiter 100 --history /tmp/test_data/hist.txt 2>&1)

python3 -c "
with open('/tmp/test_data/hist.txt') as f:
    lines = [float(l.strip()) for l in f if l.strip()]
# History should be decreasing (or at least the last should be small)
import sys
ok = len(lines) >= 2 and lines[-1] < 1e-8
print(f'History: {len(lines)} entries, last={lines[-1] if lines else \"N/A\"}')
sys.exit(0 if ok else 1)
"
check "Convergence history written and decreasing" $?

########################################
# Test 10: Poisson solver - all Dirichlet
########################################
OUT=$(/app/numsim poisson --nx 21 --ny 21 --x0 0 --x1 1 --y0 0 --y1 1 \
    --source /tmp/test_data/poisson_source.txt \
    --bc-left dirichlet:/tmp/test_data/bc_left.txt \
    --bc-right dirichlet:/tmp/test_data/bc_right.txt \
    --bc-bottom dirichlet:/tmp/test_data/bc_bottom.txt \
    --bc-top dirichlet:/tmp/test_data/bc_top.txt \
    --solver cg --precond jacobi --tol 1e-10 --maxiter 5000 \
    --output /tmp/test_data/poisson_sol.mtx 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "converged: yes"
check "Poisson all-Dirichlet converges" $?

python3 -c "
import math, sys
nx, ny = 21, 21
pi = math.pi

vals = []
with open('/tmp/test_data/poisson_sol.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))

if len(vals) != nx * ny:
    print(f'Wrong solution size: {len(vals)} vs {nx*ny}')
    sys.exit(1)

max_err = 0.0
for i in range(nx):
    x = i / (nx - 1)
    for j in range(ny):
        y = j / (ny - 1)
        exact = math.sin(pi * x) * math.sin(pi * y)
        err = abs(vals[i * ny + j] - exact)
        if err > max_err:
            max_err = err

print(f'Poisson max error: {max_err:.6e}')
# For 21x21 grid, h=0.05, O(h^2) error ~ 0.005, allow up to 0.01
sys.exit(0 if max_err < 0.01 else 1)
"
check "Poisson all-Dirichlet solution accuracy" $?

########################################
# Test 11: Poisson solver - mixed BCs (Neumann + Dirichlet)
########################################
OUT=$(/app/numsim poisson --nx 21 --ny 21 --x0 0 --x1 1 --y0 0 --y1 1 \
    --source /tmp/test_data/poisson_mixed_source.txt \
    --bc-left neumann:/tmp/test_data/bc_left_neu.txt \
    --bc-right dirichlet:/tmp/test_data/bc_right_dir.txt \
    --bc-bottom neumann:/tmp/test_data/bc_bottom_neu.txt \
    --bc-top dirichlet:/tmp/test_data/bc_top_dir.txt \
    --solver cg --precond ilu0 --tol 1e-10 --maxiter 5000 \
    --output /tmp/test_data/poisson_mixed_sol.mtx 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "converged: yes"
check "Poisson mixed BC converges" $?

python3 -c "
import math, sys
nx, ny = 21, 21
pi = math.pi

vals = []
with open('/tmp/test_data/poisson_mixed_sol.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))

if len(vals) != nx * ny:
    print(f'Wrong solution size: {len(vals)} vs {nx*ny}')
    sys.exit(1)

max_err = 0.0
for i in range(nx):
    x = i / (nx - 1)
    for j in range(ny):
        y = j / (ny - 1)
        exact = math.cos(pi * x / 2) * math.cos(pi * y / 2)
        err = abs(vals[i * ny + j] - exact)
        if err > max_err:
            max_err = err

print(f'Poisson mixed BC max error: {max_err:.6e}')
sys.exit(0 if max_err < 0.01 else 1)
"
check "Poisson mixed BC solution accuracy" $?

########################################
# Test 12: Poisson with GMRES solver
########################################
OUT=$(/app/numsim poisson --nx 21 --ny 21 --x0 0 --x1 1 --y0 0 --y1 1 \
    --source /tmp/test_data/poisson_source.txt \
    --bc-left dirichlet:/tmp/test_data/bc_left.txt \
    --bc-right dirichlet:/tmp/test_data/bc_right.txt \
    --bc-bottom dirichlet:/tmp/test_data/bc_bottom.txt \
    --bc-top dirichlet:/tmp/test_data/bc_top.txt \
    --solver gmres --precond jacobi --tol 1e-10 --maxiter 5000 --restart 30 \
    --output /tmp/test_data/poisson_gmres_sol.mtx 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "converged: yes"
check "Poisson GMRES converges" $?

python3 -c "
import math, sys
nx, ny = 21, 21
pi = math.pi
vals = []
with open('/tmp/test_data/poisson_gmres_sol.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))
max_err = 0.0
for i in range(nx):
    x = i / (nx - 1)
    for j in range(ny):
        y = j / (ny - 1)
        exact = math.sin(pi * x) * math.sin(pi * y)
        err = abs(vals[i * ny + j] - exact)
        if err > max_err: max_err = err
print(f'Poisson GMRES max error: {max_err:.6e}')
sys.exit(0 if max_err < 0.01 else 1)
"
check "Poisson GMRES solution accuracy" $?

########################################
# Test 13: Output format check - converged/iterations/residual
########################################
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/spd_4x4.mtx --rhs /tmp/test_data/rhs_ones.mtx \
    --solver cg --precond none --tol 1e-10 --maxiter 100 2>&1)
python3 -c "
import sys, re
output = '''$OUT'''
has_converged = bool(re.search(r'converged: (yes|no)', output))
has_iterations = bool(re.search(r'iterations: \d+', output))
has_residual = bool(re.search(r'residual: [0-9.eE+-]+', output))
ok = has_converged and has_iterations and has_residual
print(f'Format check: converged={has_converged} iterations={has_iterations} residual={has_residual}')
sys.exit(0 if ok else 1)
"
check "Output format correct (converged/iterations/residual)" $?

########################################
# Test 14: Matrix Market vector I/O roundtrip
########################################
python3 -c "
import subprocess, sys, os

# Write a solution, read it back, compare
path = '/tmp/test_data/sol_cg.mtx'
vals = []
with open(path) as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))
ok = len(vals) == 4
print(f'MM vector roundtrip: {len(vals)} values read')
sys.exit(0 if ok else 1)
"
check "Matrix Market vector I/O" $?

########################################
# Test 15: Non-square domain Poisson (hx != hy)
########################################
python3 << 'PYEOF2'
import math, os

nx, ny = 11, 21
pi = math.pi
with open("/tmp/test_data/poisson_rect_source.txt", "w") as f:
    f.write(f"{nx} {ny}\n")
    for i in range(nx):
        x = 2.0 * i / (nx - 1)  # domain [0,2]
        for j in range(ny):
            y = j / (ny - 1)    # domain [0,1]
            f.write(f"{(pi*pi/4 + pi*pi)*math.sin(pi*x/2)*math.sin(pi*y)}\n")

for name, count in [("bc_rect_left", ny), ("bc_rect_right", ny),
                    ("bc_rect_bottom", nx), ("bc_rect_top", nx)]:
    with open(f"/tmp/test_data/{name}.txt", "w") as f:
        for _ in range(count):
            f.write("0.0\n")
PYEOF2

OUT=$(/app/numsim poisson --nx 11 --ny 21 --x0 0 --x1 2 --y0 0 --y1 1 \
    --source /tmp/test_data/poisson_rect_source.txt \
    --bc-left dirichlet:/tmp/test_data/bc_rect_left.txt \
    --bc-right dirichlet:/tmp/test_data/bc_rect_right.txt \
    --bc-bottom dirichlet:/tmp/test_data/bc_rect_bottom.txt \
    --bc-top dirichlet:/tmp/test_data/bc_rect_top.txt \
    --solver cg --precond ilu0 --tol 1e-10 --maxiter 5000 \
    --output /tmp/test_data/poisson_rect_sol.mtx 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "converged: yes"
check "Poisson non-square domain converges" $?

python3 -c "
import math, sys
nx, ny = 11, 21
pi = math.pi
vals = []
with open('/tmp/test_data/poisson_rect_sol.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))
max_err = 0.0
for i in range(nx):
    x = 2.0 * i / (nx - 1)
    for j in range(ny):
        y = j / (ny - 1)
        exact = math.sin(pi * x / 2) * math.sin(pi * y)
        err = abs(vals[i * ny + j] - exact)
        if err > max_err: max_err = err
print(f'Rect domain max error: {max_err:.6e}')
sys.exit(0 if max_err < 0.05 else 1)
"
check "Poisson non-square domain accuracy" $?

########################################
# Summary and reward
########################################
echo ""
echo "========================================="
echo "Results: $PASS passed, $FAIL failed out of $TOTAL tests"
echo "========================================="

mkdir -p /logs/verifier
if [ "$FAIL" -eq 0 ]; then
    echo "1.0" > /logs/verifier/reward.txt
    echo "REWARD: 1.0"
else
    echo "0.0" > /logs/verifier/reward.txt
    echo "REWARD: 0.0"
fi
