#!/bin/bash
# Round 5 test: matinfo command
# Cumulative: includes all round 1-4 tests (0-49) plus round 5 tests (50-57)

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
    f.write("4 4 4.0\n")

with open("/tmp/test_data/rhs_ones.mtx", "w") as f:
    f.write("%%MatrixMarket matrix array real general\n")
    f.write("4 1\n")
    for _ in range(4):
        f.write("4.0\n")

# --- Non-symmetric tridiagonal system ---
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

# --- Larger SPD system (20x20) ---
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

b_vals = [0.0] * n
for r, c, v in rows:
    b_vals[r-1] += v
with open("/tmp/test_data/rhs_lap20.mtx", "w") as f:
    f.write("%%MatrixMarket matrix array real general\n")
    f.write(f"{n} 1\n")
    for v in b_vals:
        f.write(f"{v}\n")

# --- Poisson test data ---
pi = math.pi
nx, ny = 21, 21
with open("/tmp/test_data/poisson_source.txt", "w") as f:
    f.write(f"{nx} {ny}\n")
    for i in range(nx):
        x = i / (nx - 1)
        for j in range(ny):
            y = j / (ny - 1)
            f.write(f"{2*pi*pi*math.sin(pi*x)*math.sin(pi*y)}\n")

for name, count in [("bc_left", ny), ("bc_right", ny), ("bc_bottom", nx), ("bc_top", nx)]:
    with open(f"/tmp/test_data/{name}.txt", "w") as f:
        for _ in range(count):
            f.write("0.0\n")

# --- Heat equation test data ---
# Test case: u(x,y,t) = exp(-2*pi^2*alpha*t)*sin(pi*x)*sin(pi*y)
# du/dt = alpha * laplacian(u) = alpha * (-2*pi^2) * u = -2*pi^2*alpha*u
# f(x,y,t) = 0 (homogeneous)
# IC: u(x,y,0) = sin(pi*x)*sin(pi*y)
# BCs: u=0 on all boundaries (Dirichlet)

nx_h, ny_h = 21, 21
with open("/tmp/test_data/heat_ic.txt", "w") as f:
    f.write(f"{nx_h} {ny_h}\n")
    for i in range(nx_h):
        x = i / (nx_h - 1)
        for j in range(ny_h):
            y = j / (ny_h - 1)
            f.write(f"{math.sin(pi*x)*math.sin(pi*y)}\n")

# Zero source
with open("/tmp/test_data/heat_source_zero.txt", "w") as f:
    f.write(f"{nx_h} {ny_h}\n")
    for _ in range(nx_h * ny_h):
        f.write("0.0\n")

for name, count in [("heat_bc_left", ny_h), ("heat_bc_right", ny_h),
                    ("heat_bc_bottom", nx_h), ("heat_bc_top", nx_h)]:
    with open(f"/tmp/test_data/{name}.txt", "w") as f:
        for _ in range(count):
            f.write("0.0\n")

# --- Heat equation with source: manufactured solution ---
# u(x,y,t) = (1+t)*sin(pi*x)*sin(pi*y)
# du/dt = sin(pi*x)*sin(pi*y)
# laplacian(u) = -(1+t)*2*pi^2*sin(pi*x)*sin(pi*y)
# f = du/dt - alpha*laplacian(u) = sin(pi*x)*sin(pi*y) + alpha*(1+t)*2*pi^2*sin(pi*x)*sin(pi*y)
# f = (1 + alpha*2*pi^2*(1+t))*sin(pi*x)*sin(pi*y)
alpha_test = 0.01
dt_test = 0.01
nsteps_test = 10
for step in range(nsteps_test + 1):
    t = step * dt_test
    with open(f"/tmp/test_data/heat_mms_source_{step}.txt", "w") as f:
        f.write(f"{nx_h} {ny_h}\n")
        for i in range(nx_h):
            x = i / (nx_h - 1)
            for j in range(ny_h):
                y = j / (ny_h - 1)
                val = (1 + alpha_test*2*pi*pi*(1+t))*math.sin(pi*x)*math.sin(pi*y)
                f.write(f"{val}\n")

# IC for MMS: u(x,y,0) = sin(pi*x)*sin(pi*y)
# same as heat_ic.txt

# --- CN heat test data ---
# Same test case as above but with Crank-Nicolson
# We'll generate fresh source files for a shorter run
nsteps_cn = 5
dt_cn = 0.02
for step in range(nsteps_cn + 1):
    t = step * dt_cn
    with open(f"/tmp/test_data/heat_cn_source_{step}.txt", "w") as f:
        f.write(f"{nx_h} {ny_h}\n")
        for i in range(nx_h):
            x = i / (nx_h - 1)
            for j in range(ny_h):
                y = j / (ny_h - 1)
                val = (1 + alpha_test*2*pi*pi*(1+t))*math.sin(pi*x)*math.sin(pi*y)
                f.write(f"{val}\n")

# --- Convdiff test data (Round 3) ---

# Test 20: Pure diffusion (vx=vy=0), 11x11, kappa=1.0
# Source: f = 2*pi^2*sin(pi*x)*sin(pi*y) => exact solution sin(pi*x)*sin(pi*y)
nx_cd, ny_cd = 11, 11
with open("/tmp/test_data/convdiff_pure_diff_source.txt", "w") as f:
    f.write(f"{nx_cd} {ny_cd}\n")
    for i in range(nx_cd):
        x = i / (nx_cd - 1)
        for j in range(ny_cd):
            y = j / (ny_cd - 1)
            f.write(f"{2*pi*pi*math.sin(pi*x)*math.sin(pi*y)}\n")

for name, count in [("convdiff_bc_left", ny_cd), ("convdiff_bc_right", ny_cd),
                    ("convdiff_bc_bottom", nx_cd), ("convdiff_bc_top", nx_cd)]:
    with open(f"/tmp/test_data/{name}.txt", "w") as f:
        for _ in range(count):
            f.write("0.0\n")

# Test 22: High Peclet number test, 11x11, kappa=0.001, vx=1.0, vy=0.0
# Simple source: f = 1.0 everywhere (just need it to run, not checking accuracy)
with open("/tmp/test_data/convdiff_peclet_source.txt", "w") as f:
    f.write(f"{nx_cd} {ny_cd}\n")
    for _ in range(nx_cd * ny_cd):
        f.write("1.0\n")

# Test 23: GMRES+ILU0 MMS test, 21x21 grid, kappa=0.1, vx=1.0, vy=0.5
# u_exact = sin(pi*x)*sin(pi*y)
# f = -kappa*laplacian(u) + vx*du/dx + vy*du/dy
#   = kappa*2*pi^2*sin(pi*x)*sin(pi*y)
#     + vx*pi*cos(pi*x)*sin(pi*y)
#     + vy*pi*sin(pi*x)*cos(pi*y)
nx_mms, ny_mms = 21, 21
kappa_mms = 0.1
vx_mms = 1.0
vy_mms = 0.5
with open("/tmp/test_data/convdiff_mms_source.txt", "w") as f:
    f.write(f"{nx_mms} {ny_mms}\n")
    for i in range(nx_mms):
        x = i / (nx_mms - 1)
        for j in range(ny_mms):
            y = j / (ny_mms - 1)
            diff_term = kappa_mms * 2 * pi * pi * math.sin(pi*x) * math.sin(pi*y)
            conv_x = vx_mms * pi * math.cos(pi*x) * math.sin(pi*y)
            conv_y = vy_mms * pi * math.sin(pi*x) * math.cos(pi*y)
            f.write(f"{diff_term + conv_x + conv_y}\n")

for name, count in [("convdiff_mms_bc_left", ny_mms), ("convdiff_mms_bc_right", ny_mms),
                    ("convdiff_mms_bc_bottom", nx_mms), ("convdiff_mms_bc_top", nx_mms)]:
    with open(f"/tmp/test_data/{name}.txt", "w") as f:
        for _ in range(count):
            f.write("0.0\n")

# Test 26: Neumann BC test
# Mixed BCs: Dirichlet on left/bottom, Neumann on right/top
# Simple source f=1.0, just check convergence
# Neumann BC: du/dn = 0 on right and top
with open("/tmp/test_data/convdiff_neumann_source.txt", "w") as f:
    f.write(f"{nx_cd} {ny_cd}\n")
    for _ in range(nx_cd * ny_cd):
        f.write("1.0\n")

# Dirichlet left: u=0
with open("/tmp/test_data/convdiff_neumann_bc_left.txt", "w") as f:
    for _ in range(ny_cd):
        f.write("0.0\n")

# Dirichlet bottom: u=0
with open("/tmp/test_data/convdiff_neumann_bc_bottom.txt", "w") as f:
    for _ in range(nx_cd):
        f.write("0.0\n")

# Neumann right: du/dn = 0
with open("/tmp/test_data/convdiff_neumann_bc_right.txt", "w") as f:
    for _ in range(ny_cd):
        f.write("0.0\n")

# Neumann top: du/dn = 0
with open("/tmp/test_data/convdiff_neumann_bc_top.txt", "w") as f:
    for _ in range(nx_cd):
        f.write("0.0\n")


# --- Eigenvalue test data (Round 4) ---
with open("/tmp/test_data/eigen_diag4.mtx", "w") as f:
    f.write("%%MatrixMarket matrix coordinate real general\n")
    f.write("4 4 4\n")
    f.write("1 1 4.0\n")
    f.write("2 2 3.0\n")
    f.write("3 3 2.0\n")
    f.write("4 4 1.0\n")

n = 20
rows_20 = []
for i in range(n):
    rows_20.append((i+1, i+1, 4.0))
    if i > 0: rows_20.append((i+1, i, -1.0))
    if i < n-1: rows_20.append((i+1, i+2, -1.0))
with open("/tmp/test_data/eigen_tridiag20.mtx", "w") as f:
    f.write("%%MatrixMarket matrix coordinate real general\n")
    f.write(f"{n} {n} {len(rows_20)}\n")
    for r, c, v in rows_20:
        f.write(f"{r} {c} {v}\n")


# --- 50x50 tridiagonal for eigenvalue stress test ---
n50 = 50
rows_50 = []
for i in range(n50):
    rows_50.append((i+1, i+1, 4.0))
    if i > 0: rows_50.append((i+1, i, -1.0))
    if i < n50-1: rows_50.append((i+1, i+2, -1.0))
with open("/tmp/test_data/eigen_tridiag50.mtx", "w") as f:
    f.write("%%MatrixMarket matrix coordinate real general\n")
    f.write(f"{n50} {n50} {len(rows_50)}\n")
    for r, c, v in rows_50:
        f.write(f"{r} {c} {v}\n")


# --- Non-symmetric general matrix (3x3) ---
with open("/tmp/test_data/nonsym_3x3.mtx", "w") as f:
    f.write("%%MatrixMarket matrix coordinate real general\n")
    f.write("3 3 7\n")
    f.write("1 1 2.0\n1 2 1.0\n2 1 3.0\n2 2 5.0\n2 3 1.0\n3 2 1.0\n3 3 4.0\n")

# --- Symmetric MTX format 5x5 tridiag (tests full-matrix nnz counting) ---
with open("/tmp/test_data/sym_tridiag5.mtx", "w") as f:
    f.write("%%MatrixMarket matrix coordinate real symmetric\n")
    f.write("5 5 9\n")
    f.write("1 1 6.0\n2 1 1.0\n2 2 6.0\n3 2 1.0\n3 3 6.0\n4 3 1.0\n4 4 6.0\n5 4 1.0\n5 5 6.0\n")

# --- Weak diagonal dominance (4x4) ---
with open("/tmp/test_data/weak_dd_4x4.mtx", "w") as f:
    f.write("%%MatrixMarket matrix coordinate real general\n")
    f.write("4 4 12\n")
    f.write("1 1 3.0\n1 2 1.0\n1 3 2.0\n")
    f.write("2 1 1.0\n2 2 4.0\n2 4 3.0\n")
    f.write("3 1 2.0\n3 3 5.0\n3 4 3.0\n")
    f.write("4 2 2.0\n4 3 4.0\n4 4 6.0\n")

# --- None diagonal dominance (3x3) ---
with open("/tmp/test_data/none_dd_3x3.mtx", "w") as f:
    f.write("%%MatrixMarket matrix coordinate real general\n")
    f.write("3 3 9\n")
    f.write("1 1 2.0\n1 2 1.5\n1 3 1.5\n")
    f.write("2 1 1.0\n2 2 5.0\n2 3 1.0\n")
    f.write("3 1 1.0\n3 2 2.0\n3 3 2.0\n")

# --- 6x6 symmetric MTX format ---
with open("/tmp/test_data/sym6.mtx", "w") as f:
    f.write("%%MatrixMarket matrix coordinate real symmetric\n")
    f.write("6 6 13\n")
    f.write("1 1 3.0\n2 1 1.0\n2 2 3.0\n3 1 0.5\n3 2 1.0\n3 3 3.0\n")
    f.write("4 3 1.0\n4 4 3.0\n5 4 1.0\n5 5 3.0\n6 4 0.5\n6 5 1.0\n6 6 3.0\n")


# --- 10x10 tridiag stored in symmetric MTX format ---
n10 = 10
with open("/tmp/test_data/sym_tridiag10.mtx", "w") as f:
    f.write("%%MatrixMarket matrix coordinate real symmetric\n")
    stored = n10 + (n10-1)  # 10 diag + 9 sub-diag = 19
    f.write(f"{n10} {n10} {stored}\n")
    for i in range(1, n10+1):
        f.write(f"{i} {i} 4.0\n")
        if i > 1:
            f.write(f"{i} {i-1} -1.0\n")

# --- Matrix with missing diagonal entry (3x3) ---
# Row 1: only off-diag entries (1,2)=5.0 => diag=0, offdiag=5 => not dominant
# Row 2: (2,1)=1, (2,2)=10, (2,3)=2 => diag=10>3 => strict for this row
# Row 3: (3,2)=1, (3,3)=8 => diag=8>1 => strict for this row
# Overall: none (row 1 fails)
with open("/tmp/test_data/missing_diag_3x3.mtx", "w") as f:
    f.write("%%MatrixMarket matrix coordinate real general\n")
    f.write("3 3 5\n")
    f.write("1 2 5.0\n")
    f.write("2 1 1.0\n2 2 10.0\n2 3 2.0\n")
    f.write("3 2 1.0\n3 3 8.0\n")

# --- 5x5 pentadiagonal symmetric format (bandwidth=2) ---
# Diagonal: 10, sub-diag: -2, sub-sub-diag: 0.5
with open("/tmp/test_data/sym_penta5.mtx", "w") as f:
    f.write("%%MatrixMarket matrix coordinate real symmetric\n")
    # stored: 5 diag + 4 sub + 3 sub-sub = 12
    f.write("5 5 12\n")
    for i in range(1, 6):
        f.write(f"{i} {i} 10.0\n")
        if i > 1: f.write(f"{i} {i-1} -2.0\n")
        if i > 2: f.write(f"{i} {i-2} 0.5\n")


# --- Near-weak diagonal dominance matrix (4x4): strict but barely ---
# Row 1: diag=3.1, off=|1|+|2|=3.0 => strict (3.1>3.0)
# Row 2: diag=4.01, off=|1|+|3|=4.0 => strict (4.01>4.0)
# But Row 3: diag=5.0, off=|2|+|3.01|=5.01 => NOT strict, NOT weak (5<5.01)
# Overall: none (row 3 fails)
with open("/tmp/test_data/nearweak_4x4.mtx", "w") as f:
    f.write("%%MatrixMarket matrix coordinate real general\n")
    f.write("4 4 11\n")
    f.write("1 1 3.1\n1 2 1.0\n1 3 2.0\n")
    f.write("2 1 1.0\n2 2 4.01\n2 4 3.0\n")
    f.write("3 1 2.0\n3 3 5.0\n3 4 3.01\n")
    f.write("4 2 2.0\n4 4 6.0\n")

# --- Symmetric file with near-zero off-diagonal entries ---
# Tests min_abs_nonzero precision
with open("/tmp/test_data/sym_tiny_offdiag.mtx", "w") as f:
    f.write("%%MatrixMarket matrix coordinate real symmetric\n")
    f.write("3 3 5\n")
    f.write("1 1 100.0\n")
    f.write("2 1 1e-10\n")
    f.write("2 2 200.0\n")
    f.write("3 2 1e-15\n")
    f.write("3 3 300.0\n")
    # stored: 3 diag + 2 off = 5; full nnz = 3 + 2*2 = 7
    # min_abs_nonzero = 1e-15
    # max_abs = 300
    # frob^2 = 100^2 + 200^2 + 300^2 + 2*(1e-10)^2 + 2*(1e-15)^2
    #        = 10000 + 40000 + 90000 + ~0 = 140000
    # frob = sqrt(140000) = 100*sqrt(14) ~ 374.166

# --- 3x4 rectangular general matrix (non-square) ---
with open("/tmp/test_data/rect_3x4.mtx", "w") as f:
    f.write("%%MatrixMarket matrix coordinate real general\n")
    f.write("3 4 6\n")
    f.write("1 1 2.0\n1 3 1.5\n")
    f.write("2 2 3.0\n2 4 1.0\n")
    f.write("3 1 0.5\n3 3 4.0\n")
    # rows=3, cols=4, nnz=6, bandwidth=max(|1-3|,|2-4|)=2, NOT symmetric

print("Test data generated OK")
PYEOF

########################################
# Test 2: CG on SPD system (round 1 compat)
########################################
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/spd_4x4.mtx --rhs /tmp/test_data/rhs_ones.mtx \
    --solver cg --precond none --tol 1e-10 --maxiter 100 --output /tmp/test_data/sol_cg.mtx 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "converged: yes"
check "CG converges on SPD system" $?

python3 -c "
vals = []
with open('/tmp/test_data/sol_cg.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))
import sys; sys.exit(0 if all(abs(v-1.0)<1e-6 for v in vals) and len(vals)==4 else 1)
"
check "CG solution correct" $?

########################################
# Test 3: CG+Jacobi (round 1 compat)
########################################
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/spd_4x4.mtx --rhs /tmp/test_data/rhs_ones.mtx \
    --solver cg --precond jacobi --tol 1e-10 --maxiter 100 --output /tmp/test_data/sol_cg_jac.mtx 2>&1)
echo "$OUT" | grep -q "converged: yes"
check "CG+Jacobi converges" $?

########################################
# Test 4: GMRES (round 1 compat)
########################################
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/tridiag_4x4.mtx --rhs /tmp/test_data/rhs_tridiag.mtx \
    --solver gmres --precond none --tol 1e-10 --maxiter 100 --restart 10 \
    --output /tmp/test_data/sol_gmres.mtx 2>&1)
echo "$OUT" | grep -q "converged: yes"
check "GMRES converges" $?

########################################
# Test 5: Poisson all-Dirichlet (round 1 compat)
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
    sys.exit(1)
max_err = 0.0
for i in range(nx):
    x = i / (nx - 1)
    for j in range(ny):
        y = j / (ny - 1)
        exact = math.sin(pi * x) * math.sin(pi * y)
        err = abs(vals[i * ny + j] - exact)
        if err > max_err: max_err = err
print(f'Poisson max error: {max_err:.6e}')
sys.exit(0 if max_err < 0.01 else 1)
"
check "Poisson solution accuracy" $?

########################################
# Test 6: 20x20 system (round 1 compat)
########################################
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/lap_20.mtx --rhs /tmp/test_data/rhs_lap20.mtx \
    --solver cg --precond ilu0 --tol 1e-10 --maxiter 200 --output /tmp/test_data/sol_lap20.mtx 2>&1)
echo "$OUT" | grep -q "converged: yes"
check "CG+ILU0 on 20x20 converges" $?

########################################
# ROUND 2 CORRECTION TESTS
########################################

########################################
# Test 7: true_residual output field present
########################################
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/spd_4x4.mtx --rhs /tmp/test_data/rhs_ones.mtx \
    --solver cg --precond none --tol 1e-10 --maxiter 100 2>&1)
echo "$OUT"
python3 -c "
import sys, re
output = '''$OUT'''
has_converged = bool(re.search(r'converged: (yes|no)', output))
has_iterations = bool(re.search(r'iterations: \d+', output))
has_residual = bool(re.search(r'residual: [0-9.eE+-]+', output))
has_true_residual = bool(re.search(r'true_residual: [0-9.eE+-]+', output))
ok = has_converged and has_iterations and has_residual and has_true_residual
print(f'Format: converged={has_converged} iterations={has_iterations} residual={has_residual} true_residual={has_true_residual}')
sys.exit(0 if ok else 1)
"
check "Output has true_residual field" $?

########################################
# Test 8: true_residual is absolute norm
########################################
python3 -c "
import sys, re
output = '''$OUT'''
# residual is relative, true_residual is absolute
# For a well-converged system, true_residual should be very small
m = re.search(r'true_residual:\s*([0-9.eE+-]+)', output)
if not m:
    sys.exit(1)
true_res = float(m.group(1))
# Also get relative residual
m2 = re.search(r'residual:\s*([0-9.eE+-]+)', output)
if not m2:
    sys.exit(1)
rel_res = float(m2.group(1))
# For this system b=[4,4,4,4], ||b|| = 8.0
# true_residual = ||b-Ax|| (absolute), residual = ||b-Ax||/||b|| (relative)
# So true_residual should be approximately residual * ||b||
# ||b|| = sqrt(4*16) = 8
b_norm = 8.0
ratio = true_res / (rel_res * b_norm) if rel_res > 0 else 0
print(f'true_res={true_res:.6e}, rel_res={rel_res:.6e}, ratio={ratio:.4f}')
# ratio should be close to 1
ok = abs(ratio - 1.0) < 0.1 or true_res < 1e-8
sys.exit(0 if ok else 1)
"
check "true_residual is absolute norm" $?

########################################
# Test 9: residual is TRUE relative residual (recomputed)
########################################
# Solve and check that reported residual matches recomputed ||b-Ax||/||b||
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/spd_4x4.mtx --rhs /tmp/test_data/rhs_ones.mtx \
    --solver cg --precond jacobi --tol 1e-10 --maxiter 100 --output /tmp/test_data/sol_true_res.mtx 2>&1)
python3 -c "
import sys, re, math

output = '''$OUT'''
m = re.search(r'residual:\s*([0-9.eE+-]+)', output)
if not m: sys.exit(1)
reported_rel = float(m.group(1))

# Read solution and recompute
vals = []
with open('/tmp/test_data/sol_true_res.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))

# A = [[4,1,-1,0],[1,4,0,-1],[-1,0,4,1],[0,-1,1,4]], b = [4,4,4,4]
A = [[4,1,-1,0],[1,4,0,-1],[-1,0,4,1],[0,-1,1,4]]
b = [4.0]*4
x = vals
r = [b[i] - sum(A[i][j]*x[j] for j in range(4)) for i in range(4)]
r_norm = math.sqrt(sum(v*v for v in r))
b_norm = math.sqrt(sum(v*v for v in b))
true_rel = r_norm / b_norm

print(f'Reported rel={reported_rel:.6e}, Recomputed rel={true_rel:.6e}')
# They should be very close
ok = abs(reported_rel - true_rel) / max(true_rel, 1e-15) < 0.01 or true_rel < 1e-10
sys.exit(0 if ok else 1)
"
check "Residual is true relative residual" $?

########################################
# Test 10: History format: iter_num<TAB>true_residual
########################################
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/spd_4x4.mtx --rhs /tmp/test_data/rhs_ones.mtx \
    --solver cg --precond none --tol 1e-10 --maxiter 100 --history /tmp/test_data/hist2.txt 2>&1)

python3 -c "
import sys
with open('/tmp/test_data/hist2.txt') as f:
    lines = [l.strip() for l in f if l.strip()]

# Check format: each line has two tab-separated values
ok = True
prev_iter = -1
for line in lines:
    parts = line.split('\t')
    if len(parts) != 3:
        print(f'Bad format line (expected 3 cols): {repr(line)}')
        ok = False
        break
    try:
        iter_num = int(parts[0])
        residual = float(parts[1])
        precond_res = float(parts[2])
    except ValueError:
        print(f'Parse error: {repr(line)}')
        ok = False
        break
    if iter_num <= prev_iter:
        print(f'Non-increasing iteration: {iter_num}')
        ok = False
        break
    prev_iter = iter_num

print(f'History: {len(lines)} entries, format_ok={ok}')
# Must have at least 2 entries and last residual small
if ok and len(lines) >= 2:
    last_res = float(lines[-1].split('\t')[1])
    ok = last_res < 1e-8
sys.exit(0 if ok else 1)
"
check "History format: 3 cols (iter<TAB>res<TAB>precond)" $?

########################################
# Test 11: SSOR omega validation
########################################
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/spd_4x4.mtx --rhs /tmp/test_data/rhs_ones.mtx \
    --solver cg --precond ssor --ssor-omega 2.5 --tol 1e-10 --maxiter 100 2>&1)
EXITCODE=$?
echo "$OUT" | grep -qi "error.*ssor.omega.*\(0.*2\)"
GREP_STATUS=$?
[ "$EXITCODE" -eq 1 ] && [ "$GREP_STATUS" -eq 0 ]
check "SSOR omega > 2 rejected" $?

OUT=$(/app/numsim sparse-solve --input /tmp/test_data/spd_4x4.mtx --rhs /tmp/test_data/rhs_ones.mtx \
    --solver cg --precond ssor --ssor-omega -0.5 --tol 1e-10 --maxiter 100 2>&1)
EXITCODE=$?
echo "$OUT" | grep -qi "error.*ssor.omega.*\(0.*2\)"
GREP_STATUS=$?
[ "$EXITCODE" -eq 1 ] && [ "$GREP_STATUS" -eq 0 ]
check "SSOR omega < 0 rejected" $?

# Valid omega should still work
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/spd_4x4.mtx --rhs /tmp/test_data/rhs_ones.mtx \
    --solver cg --precond ssor --ssor-omega 1.2 --tol 1e-10 --maxiter 100 2>&1)
echo "$OUT" | grep -q "converged: yes"
check "SSOR valid omega works" $?

########################################
# Test 12: Poisson also has true_residual
########################################
# Regenerate source for 11x11
python3 << 'PYEOF3'
import math
nx, ny = 11, 11
pi = math.pi
with open("/tmp/test_data/poisson_source_11.txt", "w") as f:
    f.write(f"{nx} {ny}\n")
    for i in range(nx):
        x = i / (nx - 1)
        for j in range(ny):
            y = j / (ny - 1)
            f.write(f"{2*pi*pi*math.sin(pi*x)*math.sin(pi*y)}\n")
for name, count in [("bc11_left", ny), ("bc11_right", ny), ("bc11_bottom", nx), ("bc11_top", nx)]:
    with open(f"/tmp/test_data/{name}.txt", "w") as f:
        for _ in range(count):
            f.write("0.0\n")
PYEOF3

OUT=$(/app/numsim poisson --nx 11 --ny 11 --x0 0 --x1 1 --y0 0 --y1 1 \
    --source /tmp/test_data/poisson_source_11.txt \
    --bc-left dirichlet:/tmp/test_data/bc11_left.txt \
    --bc-right dirichlet:/tmp/test_data/bc11_right.txt \
    --bc-bottom dirichlet:/tmp/test_data/bc11_bottom.txt \
    --bc-top dirichlet:/tmp/test_data/bc11_top.txt \
    --solver cg --precond jacobi --tol 1e-10 --maxiter 5000 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "true_residual:"
check "Poisson outputs true_residual" $?

########################################
# ROUND 2 EXTENSION TESTS: HEAT EQUATION
########################################

########################################
# Test 13: Heat equation - Backward Euler, zero source, decay test
########################################
# u(x,y,t) = exp(-2*pi^2*alpha*t)*sin(pi*x)*sin(pi*y)
# With alpha=0.01, dt=0.01, nsteps=10 => t_final=0.1
# u_exact(0.1) = exp(-2*pi^2*0.01*0.1)*sin(pi*x)*sin(pi*y)
#              = exp(-0.0197...) * sin(pi*x)*sin(pi*y)
#              ~ 0.9805 * sin(pi*x)*sin(pi*y)
OUT=$(/app/numsim heat --nx 21 --ny 21 --x0 0 --x1 1 --y0 0 --y1 1 \
    --alpha 0.01 --dt 0.01 --nsteps 10 \
    --scheme backward-euler \
    --ic /tmp/test_data/heat_ic.txt \
    --source /tmp/test_data/heat_source_zero.txt \
    --bc-left dirichlet:/tmp/test_data/heat_bc_left.txt \
    --bc-right dirichlet:/tmp/test_data/heat_bc_right.txt \
    --bc-bottom dirichlet:/tmp/test_data/heat_bc_bottom.txt \
    --bc-top dirichlet:/tmp/test_data/heat_bc_top.txt \
    --solver cg --precond jacobi --tol 1e-10 --maxiter 5000 \
    --output /tmp/test_data/heat_be_sol.mtx 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "timesteps: 10"
check "Heat BE: timesteps correct" $?
echo "$OUT" | grep -q "converged_all: yes"
check "Heat BE: all solves converged" $?

python3 -c "
import math, sys
nx, ny = 21, 21
pi = math.pi
alpha = 0.01
t_final = 0.1
decay = math.exp(-2*pi*pi*alpha*t_final)

vals = []
with open('/tmp/test_data/heat_be_sol.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))

if len(vals) != nx*ny:
    print(f'Wrong size: {len(vals)}')
    sys.exit(1)

max_err = 0.0
for i in range(nx):
    x = i / (nx - 1)
    for j in range(ny):
        y = j / (ny - 1)
        exact = decay * math.sin(pi*x) * math.sin(pi*y)
        err = abs(vals[i*ny+j] - exact)
        if err > max_err: max_err = err

print(f'Heat BE max error: {max_err:.6e} (decay={decay:.6f})')
# Backward Euler has O(dt) + O(h^2) error, allow up to 0.05
sys.exit(0 if max_err < 0.05 else 1)
"
check "Heat BE: solution accuracy" $?

########################################
# Test 14: Heat equation - output format
########################################
python3 -c "
import sys, re
output = '''$OUT'''
has_timesteps = bool(re.search(r'timesteps: \d+', output))
has_final_time = bool(re.search(r'final_time: [0-9.eE+-]+', output))
has_solver_calls = bool(re.search(r'solver_calls: \d+', output))
has_converged_all = bool(re.search(r'converged_all: (yes|no)', output))
has_max_residual = bool(re.search(r'max_residual: [0-9.eE+-]+', output))
ok = has_timesteps and has_final_time and has_solver_calls and has_converged_all and has_max_residual
print(f'Heat format: timesteps={has_timesteps} final_time={has_final_time} solver_calls={has_solver_calls} converged_all={has_converged_all} max_residual={has_max_residual}')
sys.exit(0 if ok else 1)
"
check "Heat output format correct" $?

########################################
# Test 15: Heat equation - solver_calls count
########################################
python3 -c "
import sys, re
output = '''$OUT'''
m = re.search(r'solver_calls: (\d+)', output)
if not m: sys.exit(1)
sc = int(m.group(1))
print(f'solver_calls={sc}')
# Should be exactly nsteps=10
sys.exit(0 if sc == 10 else 1)
"
check "Heat BE: solver_calls == nsteps" $?

########################################
# Test 16: Heat equation - Crank-Nicolson
########################################
# Build source file list
SOURCE_LIST=""
for i in $(seq 0 5); do
    if [ -z "$SOURCE_LIST" ]; then
        SOURCE_LIST="/tmp/test_data/heat_cn_source_$i.txt"
    else
        SOURCE_LIST="$SOURCE_LIST,/tmp/test_data/heat_cn_source_$i.txt"
    fi
done

OUT=$(/app/numsim heat --nx 21 --ny 21 --x0 0 --x1 1 --y0 0 --y1 1 \
    --alpha 0.01 --dt 0.02 --nsteps 5 \
    --scheme crank-nicolson \
    --ic /tmp/test_data/heat_ic.txt \
    --source "$SOURCE_LIST" \
    --bc-left dirichlet:/tmp/test_data/heat_bc_left.txt \
    --bc-right dirichlet:/tmp/test_data/heat_bc_right.txt \
    --bc-bottom dirichlet:/tmp/test_data/heat_bc_bottom.txt \
    --bc-top dirichlet:/tmp/test_data/heat_bc_top.txt \
    --solver cg --precond jacobi --tol 1e-10 --maxiter 5000 \
    --output /tmp/test_data/heat_cn_sol.mtx 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "converged_all: yes"
check "Heat CN: all solves converged" $?

python3 -c "
import math, sys
nx, ny = 21, 21
pi = math.pi
t_final = 0.1  # dt=0.02 * nsteps=5
# u_exact(x,y,t) = (1+t)*sin(pi*x)*sin(pi*y)
vals = []
with open('/tmp/test_data/heat_cn_sol.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))
if len(vals) != nx*ny:
    print(f'Wrong size: {len(vals)}')
    sys.exit(1)
max_err = 0.0
for i in range(nx):
    x = i / (nx - 1)
    for j in range(ny):
        y = j / (ny - 1)
        exact = (1 + t_final) * math.sin(pi*x) * math.sin(pi*y)
        err = abs(vals[i*ny+j] - exact)
        if err > max_err: max_err = err
print(f'Heat CN max error: {max_err:.6e}')
# CN is O(dt^2) + O(h^2), allow up to 0.05
sys.exit(0 if max_err < 0.05 else 1)
"
check "Heat CN: solution accuracy" $?

########################################
# Test 17: Heat equation - MMS with Backward Euler
########################################
SOURCE_LIST=""
for i in $(seq 0 10); do
    if [ -z "$SOURCE_LIST" ]; then
        SOURCE_LIST="/tmp/test_data/heat_mms_source_$i.txt"
    else
        SOURCE_LIST="$SOURCE_LIST,/tmp/test_data/heat_mms_source_$i.txt"
    fi
done

OUT=$(/app/numsim heat --nx 21 --ny 21 --x0 0 --x1 1 --y0 0 --y1 1 \
    --alpha 0.01 --dt 0.01 --nsteps 10 \
    --scheme backward-euler \
    --ic /tmp/test_data/heat_ic.txt \
    --source "$SOURCE_LIST" \
    --bc-left dirichlet:/tmp/test_data/heat_bc_left.txt \
    --bc-right dirichlet:/tmp/test_data/heat_bc_right.txt \
    --bc-bottom dirichlet:/tmp/test_data/heat_bc_bottom.txt \
    --bc-top dirichlet:/tmp/test_data/heat_bc_top.txt \
    --solver cg --precond ilu0 --tol 1e-10 --maxiter 5000 \
    --output /tmp/test_data/heat_mms_sol.mtx 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "converged_all: yes"
check "Heat MMS BE: converged" $?

python3 -c "
import math, sys
nx, ny = 21, 21
pi = math.pi
t_final = 0.1  # dt=0.01 * nsteps=10
# u_exact(x,y,t_final) = (1+t_final)*sin(pi*x)*sin(pi*y) = 1.1*sin(pi*x)*sin(pi*y)
vals = []
with open('/tmp/test_data/heat_mms_sol.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))
if len(vals) != nx*ny:
    print(f'Wrong size: {len(vals)}')
    sys.exit(1)
max_err = 0.0
for i in range(nx):
    x = i / (nx - 1)
    for j in range(ny):
        y = j / (ny - 1)
        exact = (1 + t_final) * math.sin(pi*x) * math.sin(pi*y)
        err = abs(vals[i*ny+j] - exact)
        if err > max_err: max_err = err
print(f'Heat MMS BE max error: {max_err:.6e}')
# BE is O(dt) so with dt=0.01, expect ~0.01 error plus O(h^2)
sys.exit(0 if max_err < 0.05 else 1)
"
check "Heat MMS BE: solution accuracy" $?

########################################
# Test 18: Heat with single source (constant in time)
########################################
OUT=$(/app/numsim heat --nx 21 --ny 21 --x0 0 --x1 1 --y0 0 --y1 1 \
    --alpha 0.01 --dt 0.01 --nsteps 5 \
    --scheme backward-euler \
    --ic /tmp/test_data/heat_ic.txt \
    --source /tmp/test_data/heat_source_zero.txt \
    --bc-left dirichlet:/tmp/test_data/heat_bc_left.txt \
    --bc-right dirichlet:/tmp/test_data/heat_bc_right.txt \
    --bc-bottom dirichlet:/tmp/test_data/heat_bc_bottom.txt \
    --bc-top dirichlet:/tmp/test_data/heat_bc_top.txt \
    --solver cg --precond none --tol 1e-10 --maxiter 5000 \
    --output /tmp/test_data/heat_single_src.mtx 2>&1)
echo "$OUT" | grep -q "converged_all: yes"
check "Heat single source file works" $?

########################################
# Test 19: Heat with GMRES solver
########################################
OUT=$(/app/numsim heat --nx 21 --ny 21 --x0 0 --x1 1 --y0 0 --y1 1 \
    --alpha 0.01 --dt 0.01 --nsteps 3 \
    --scheme backward-euler \
    --ic /tmp/test_data/heat_ic.txt \
    --source /tmp/test_data/heat_source_zero.txt \
    --bc-left dirichlet:/tmp/test_data/heat_bc_left.txt \
    --bc-right dirichlet:/tmp/test_data/heat_bc_right.txt \
    --bc-bottom dirichlet:/tmp/test_data/heat_bc_bottom.txt \
    --bc-top dirichlet:/tmp/test_data/heat_bc_top.txt \
    --solver gmres --precond jacobi --tol 1e-10 --maxiter 5000 --restart 30 \
    --output /tmp/test_data/heat_gmres_sol.mtx 2>&1)
echo "$OUT" | grep -q "converged_all: yes"
check "Heat with GMRES converges" $?

########################################
# ROUND 3 TESTS: CONVECTION-DIFFUSION
########################################

########################################
# Test 20: Convdiff with pure diffusion (vx=vy=0)
########################################
# Should reduce to Poisson: -kappa*laplacian(u) = f
# kappa=1.0, f=2*pi^2*sin(pi*x)*sin(pi*y), all Dirichlet=0
# Exact solution: u = sin(pi*x)*sin(pi*y)
OUT=$(/app/numsim convdiff --nx 11 --ny 11 --x0 0 --x1 1 --y0 0 --y1 1 \
    --kappa 1.0 --vx 0.0 --vy 0.0 \
    --source /tmp/test_data/convdiff_pure_diff_source.txt \
    --bc-left dirichlet:/tmp/test_data/convdiff_bc_left.txt \
    --bc-right dirichlet:/tmp/test_data/convdiff_bc_right.txt \
    --bc-bottom dirichlet:/tmp/test_data/convdiff_bc_bottom.txt \
    --bc-top dirichlet:/tmp/test_data/convdiff_bc_top.txt \
    --solver cg --precond jacobi --tol 1e-10 --maxiter 5000 \
    --output /tmp/test_data/convdiff_pure_diff_sol.mtx 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "converged: yes"
check "Convdiff pure diffusion converges" $?

# Also verify solution matches Poisson (sin(pi*x)*sin(pi*y))
python3 -c "
import math, sys
nx, ny = 11, 11
pi = math.pi
vals = []
with open('/tmp/test_data/convdiff_pure_diff_sol.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))
if len(vals) != nx*ny:
    print(f'Wrong size: {len(vals)}')
    sys.exit(1)
max_err = 0.0
for i in range(nx):
    x = i / (nx - 1)
    for j in range(ny):
        y = j / (ny - 1)
        exact = math.sin(pi*x) * math.sin(pi*y)
        err = abs(vals[i*ny+j] - exact)
        if err > max_err: max_err = err
print(f'Convdiff pure diffusion max error: {max_err:.6e}')
# On an 11x11 grid, h=0.1, expect O(h^2) ~ 0.01 error
sys.exit(0 if max_err < 0.02 else 1)
"
check "Convdiff pure diffusion accuracy matches Poisson" $?

########################################
# Test 21: Convdiff output format
########################################
# Check all 5 output lines: converged, iterations, residual, true_residual, peclet
python3 -c "
import sys, re
output = '''$OUT'''
has_converged = bool(re.search(r'converged: (yes|no)', output))
has_iterations = bool(re.search(r'iterations: \d+', output))
has_residual = bool(re.search(r'residual: [0-9.eE+-]+', output))
has_true_residual = bool(re.search(r'true_residual: [0-9.eE+-]+', output))
has_peclet = bool(re.search(r'peclet: [0-9.eE+-]+', output))
ok = has_converged and has_iterations and has_residual and has_true_residual and has_peclet
print(f'Convdiff format: converged={has_converged} iterations={has_iterations} residual={has_residual} true_residual={has_true_residual} peclet={has_peclet}')
sys.exit(0 if ok else 1)
"
check "Convdiff output format has all 5 fields" $?

########################################
# Test 22: Convdiff Peclet number value and warning
########################################
# kappa=0.001, vx=1.0, vy=0.0, 11 points on [0,1] => hx=0.1
# Pe = max(|vx|*hx, |vy|*hy) / (2*kappa) = |1.0|*0.1 / (2*0.001) = 50
OUT_PECLET=$(/app/numsim convdiff --nx 11 --ny 11 --x0 0 --x1 1 --y0 0 --y1 1 \
    --kappa 0.001 --vx 1.0 --vy 0.0 \
    --source /tmp/test_data/convdiff_peclet_source.txt \
    --bc-left dirichlet:/tmp/test_data/convdiff_bc_left.txt \
    --bc-right dirichlet:/tmp/test_data/convdiff_bc_right.txt \
    --bc-bottom dirichlet:/tmp/test_data/convdiff_bc_bottom.txt \
    --bc-top dirichlet:/tmp/test_data/convdiff_bc_top.txt \
    --solver gmres --precond ilu0 --tol 1e-8 --maxiter 5000 --restart 30 \
    --output /tmp/test_data/convdiff_peclet_sol.mtx 2>/tmp/test_data/convdiff_peclet_stderr.txt)
echo "$OUT_PECLET"

# Check peclet value is approximately 50
python3 -c "
import sys, re
output = '''$OUT_PECLET'''
m = re.search(r'peclet:\s*([0-9.eE+-]+)', output)
if not m:
    print('No peclet field found in output')
    sys.exit(1)
pe = float(m.group(1))
print(f'Reported Peclet: {pe:.6e}, expected ~50')
# Allow 1% tolerance
sys.exit(0 if abs(pe - 50.0) / 50.0 < 0.01 else 1)
"
check "Convdiff Peclet number value correct (~50)" $?

# Check stderr warning about high Peclet
STDERR_CONTENT=$(cat /tmp/test_data/convdiff_peclet_stderr.txt)
echo "$STDERR_CONTENT" | grep -qi "warning.*peclet"
check "Convdiff Peclet warning on stderr" $?

########################################
# Test 23: Convdiff with GMRES+ILU0, MMS accuracy
########################################
# u_exact = sin(pi*x)*sin(pi*y), kappa=0.1, vx=1.0, vy=0.5
# 21x21 grid
OUT=$(/app/numsim convdiff --nx 21 --ny 21 --x0 0 --x1 1 --y0 0 --y1 1 \
    --kappa 0.1 --vx 1.0 --vy 0.5 \
    --source /tmp/test_data/convdiff_mms_source.txt \
    --bc-left dirichlet:/tmp/test_data/convdiff_mms_bc_left.txt \
    --bc-right dirichlet:/tmp/test_data/convdiff_mms_bc_right.txt \
    --bc-bottom dirichlet:/tmp/test_data/convdiff_mms_bc_bottom.txt \
    --bc-top dirichlet:/tmp/test_data/convdiff_mms_bc_top.txt \
    --solver gmres --precond ilu0 --tol 1e-10 --maxiter 5000 --restart 30 \
    --output /tmp/test_data/convdiff_mms_sol.mtx 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "converged: yes"
check "Convdiff GMRES+ILU0 MMS converges" $?

python3 -c "
import math, sys
nx, ny = 21, 21
pi = math.pi
vals = []
with open('/tmp/test_data/convdiff_mms_sol.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))
if len(vals) != nx*ny:
    print(f'Wrong size: {len(vals)}')
    sys.exit(1)
max_err = 0.0
for i in range(nx):
    x = i / (nx - 1)
    for j in range(ny):
        y = j / (ny - 1)
        exact = math.sin(pi*x) * math.sin(pi*y)
        err = abs(vals[i*ny+j] - exact)
        if err > max_err: max_err = err
print(f'Convdiff MMS max error: {max_err:.6e}')
# Upwind introduces O(h) numerical diffusion; with h=0.05 and convection, allow up to 0.15
sys.exit(0 if max_err < 0.15 else 1)
"
check "Convdiff GMRES+ILU0 MMS accuracy (max err < 0.15)" $?

########################################
# Test 24: Convdiff history file format
########################################
OUT=$(/app/numsim convdiff --nx 11 --ny 11 --x0 0 --x1 1 --y0 0 --y1 1 \
    --kappa 1.0 --vx 0.0 --vy 0.0 \
    --source /tmp/test_data/convdiff_pure_diff_source.txt \
    --bc-left dirichlet:/tmp/test_data/convdiff_bc_left.txt \
    --bc-right dirichlet:/tmp/test_data/convdiff_bc_right.txt \
    --bc-bottom dirichlet:/tmp/test_data/convdiff_bc_bottom.txt \
    --bc-top dirichlet:/tmp/test_data/convdiff_bc_top.txt \
    --solver cg --precond jacobi --tol 1e-10 --maxiter 5000 \
    --history /tmp/test_data/convdiff_hist.txt \
    --output /tmp/test_data/convdiff_hist_sol.mtx 2>&1)

python3 -c "
import sys
with open('/tmp/test_data/convdiff_hist.txt') as f:
    lines = [l.strip() for l in f if l.strip()]

ok = True
prev_iter = -1
for line in lines:
    parts = line.split('\t')
    if len(parts) != 3:
        print(f'Bad format line (expected 3 cols): {repr(line)}')
        ok = False
        break
    try:
        iter_num = int(parts[0])
        residual = float(parts[1])
        precond_res = float(parts[2])
    except ValueError:
        print(f'Parse error: {repr(line)}')
        ok = False
        break
    if iter_num <= prev_iter:
        print(f'Non-increasing iteration: {iter_num}')
        ok = False
        break
    prev_iter = iter_num

print(f'Convdiff history: {len(lines)} entries, format_ok={ok}')
if ok and len(lines) >= 2:
    last_res = float(lines[-1].split('\t')[1])
    ok = last_res < 1e-8
sys.exit(0 if ok else 1)
"
check "Convdiff history: 3 cols (iter<TAB>res<TAB>precond)" $?

########################################
# Test 25: Convdiff SSOR omega validation
########################################
# omega=3.0 should fail with error message (must be in (0,2))
OUT=$(/app/numsim convdiff --nx 11 --ny 11 --x0 0 --x1 1 --y0 0 --y1 1 \
    --kappa 1.0 --vx 0.0 --vy 0.0 \
    --source /tmp/test_data/convdiff_pure_diff_source.txt \
    --bc-left dirichlet:/tmp/test_data/convdiff_bc_left.txt \
    --bc-right dirichlet:/tmp/test_data/convdiff_bc_right.txt \
    --bc-bottom dirichlet:/tmp/test_data/convdiff_bc_bottom.txt \
    --bc-top dirichlet:/tmp/test_data/convdiff_bc_top.txt \
    --solver gmres --precond ssor --ssor-omega 3.0 --tol 1e-10 --maxiter 100 --restart 10 \
    --output /tmp/test_data/convdiff_ssor_bad.mtx 2>&1)
EXITCODE=$?
echo "$OUT" | grep -qi "error.*ssor.omega.*\(0.*2\)"
GREP_STATUS=$?
[ "$EXITCODE" -eq 1 ] && [ "$GREP_STATUS" -eq 0 ]
check "Convdiff SSOR omega=3.0 rejected with error" $?

########################################
# Test 26: Convdiff with Neumann BC
########################################
# Mixed BCs: Dirichlet on left/bottom, Neumann on right/top
# vx=0.5, vy=0.3, kappa=1.0, f=1.0
OUT=$(/app/numsim convdiff --nx 11 --ny 11 --x0 0 --x1 1 --y0 0 --y1 1 \
    --kappa 1.0 --vx 0.5 --vy 0.3 \
    --source /tmp/test_data/convdiff_neumann_source.txt \
    --bc-left dirichlet:/tmp/test_data/convdiff_neumann_bc_left.txt \
    --bc-right neumann:/tmp/test_data/convdiff_neumann_bc_right.txt \
    --bc-bottom dirichlet:/tmp/test_data/convdiff_neumann_bc_bottom.txt \
    --bc-top neumann:/tmp/test_data/convdiff_neumann_bc_top.txt \
    --solver gmres --precond ilu0 --tol 1e-10 --maxiter 5000 --restart 30 \
    --output /tmp/test_data/convdiff_neumann_sol.mtx 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "converged: yes"
check "Convdiff with Neumann BCs converges" $?

########################################
# Test 27: History format 3 columns
########################################
/app/numsim sparse-solve --input /tmp/test_data/spd_4x4.mtx --rhs /tmp/test_data/rhs_ones.mtx \
    --solver cg --precond jacobi --tol 1e-10 --maxiter 100 --history /tmp/test_data/hist3col.txt \
    --output /tmp/test_data/hist3col_sol.mtx > /dev/null 2>&1
python3 -c "
import sys
with open('/tmp/test_data/hist3col.txt') as f:
    lines = [l.strip() for l in f if l.strip()]
ok = True
for line in lines:
    parts = line.split('\t')
    if len(parts) != 3:
        print(f'Expected 3 cols, got {len(parts)}')
        ok = False; break
    try:
        int(parts[0]); float(parts[1]); float(parts[2])
    except ValueError:
        ok = False; break
print(f'3-column history: {len(lines)} entries, ok={ok}')
sys.exit(0 if ok and len(lines) >= 2 else 1)
"
check "History has 3 tab-separated columns" $?

########################################
# Test 28: Preconditioned residual differs from true residual
########################################
python3 -c "
import sys
with open('/tmp/test_data/hist3col.txt') as f:
    lines = [l.strip() for l in f if l.strip()]
found_diff = False
for line in lines:
    parts = line.split('\t')
    true_res = float(parts[1])
    precond_res = float(parts[2])
    if abs(true_res - precond_res) > 1e-15 * max(abs(true_res), abs(precond_res), 1e-30):
        found_diff = True; break
print(f'Found difference: {found_diff}')
sys.exit(0 if found_diff else 1)
"
check "Preconditioned residual differs from true residual" $?

########################################
# Test 29: Power iteration on diagonal matrix
########################################
OUT=$(/app/numsim eigenvalue --input /tmp/test_data/eigen_diag4.mtx \
    --method power --tol 1e-8 --maxiter 1000 \
    --solver cg --precond none 2>&1)
echo "$OUT"
echo "$OUT" | grep -q "converged: yes"
check "Power iteration converges" $?

########################################
# Test 30: Power iteration eigenvalue accuracy
########################################
echo "$OUT" > /tmp/test_data/ev_power_out.txt
python3 << 'PYEOF_EV1'
import sys, re
with open('/tmp/test_data/ev_power_out.txt') as f:
    output = f.read()
m = re.search(r'eigenvalue:\s*([0-9.eE+-]+)', output)
if not m: sys.exit(1)
ev = float(m.group(1))
print(f'Power eigenvalue: {ev:.6e}, expected ~4.0')
sys.exit(0 if abs(ev - 4.0) / 4.0 < 0.01 else 1)
PYEOF_EV1
check "Power iteration: largest eigenvalue ~4.0" $?

########################################
# Test 31: Power iteration output format
########################################
python3 << 'PYEOF_EV2'
import sys, re
with open('/tmp/test_data/ev_power_out.txt') as f:
    output = f.read()
ok = all([
    re.search(r'method: power', output),
    re.search(r'converged: (yes|no)', output),
    re.search(r'iterations: \d+', output),
    re.search(r'eigenvalue: [0-9.eE+-]+', output)
])
sys.exit(0 if ok else 1)
PYEOF_EV2
check "Eigenvalue power output format" $?

########################################
# Test 32: Inverse iteration - smallest eigenvalue
########################################
OUT=$(/app/numsim eigenvalue --input /tmp/test_data/eigen_diag4.mtx \
    --method inverse --tol 1e-8 --maxiter 1000 \
    --solver cg --precond none 2>&1)
echo "$OUT"
echo "$OUT" > /tmp/test_data/ev_inverse_out.txt
python3 << 'PYEOF_EV3'
import sys, re
with open('/tmp/test_data/ev_inverse_out.txt') as f:
    output = f.read()
m = re.search(r'eigenvalue:\s*([0-9.eE+-]+)', output)
if not m: sys.exit(1)
ev = float(m.group(1))
print(f'Inverse eigenvalue: {ev:.6e}, expected ~1.0')
sys.exit(0 if abs(ev - 1.0) / 1.0 < 0.01 else 1)
PYEOF_EV3
check "Inverse iteration: smallest eigenvalue ~1.0" $?

########################################
# Test 33: Shifted inverse iteration
########################################
OUT=$(/app/numsim eigenvalue --input /tmp/test_data/eigen_diag4.mtx \
    --method shifted-inverse --shift 2.8 --tol 1e-8 --maxiter 1000 \
    --solver gmres --precond none --restart 4 2>&1)
echo "$OUT"
echo "$OUT" > /tmp/test_data/ev_shifted_out.txt
python3 << 'PYEOF_EV4'
import sys, re
with open('/tmp/test_data/ev_shifted_out.txt') as f:
    output = f.read()
m = re.search(r'eigenvalue:\s*([0-9.eE+-]+)', output)
if not m: sys.exit(1)
ev = float(m.group(1))
print(f'Shifted inverse eigenvalue: {ev:.6e}, expected ~3.0')
sys.exit(0 if abs(ev - 3.0) / 3.0 < 0.05 else 1)
PYEOF_EV4
check "Shifted inverse: eigenvalue nearest 2.8 ~3.0" $?

echo "$OUT" | grep -q "shift:"
check "Shifted inverse: shift output line present" $?

########################################
# Test 34: Eigenvalue SSOR omega validation
########################################
OUT=$(/app/numsim eigenvalue --input /tmp/test_data/eigen_diag4.mtx \
    --method power --tol 1e-8 --maxiter 100 \
    --solver cg --precond ssor --ssor-omega 5.0 2>&1)
EXITCODE=$?
echo "$OUT" | grep -qi "error.*ssor.omega.*\(0.*2\)"
GREP_STATUS=$?
[ "$EXITCODE" -eq 1 ] && [ "$GREP_STATUS" -eq 0 ]
check "Eigenvalue SSOR omega=5.0 rejected" $?

########################################
# Test 35: Power iteration on 20x20 tridiagonal
########################################
OUT=$(/app/numsim eigenvalue --input /tmp/test_data/eigen_tridiag20.mtx \
    --method power --tol 1e-10 --maxiter 5000 \
    --solver cg --precond none 2>&1)
echo "$OUT"
echo "$OUT" > /tmp/test_data/ev_tridiag_out.txt
python3 << 'PYEOF_EV5'
import sys, re, math
with open('/tmp/test_data/ev_tridiag_out.txt') as f:
    output = f.read()
m = re.search(r'eigenvalue:\s*([0-9.eE+-]+)', output)
if not m: sys.exit(1)
ev = float(m.group(1))
n = 20
expected = 4 - 2*math.cos(n*math.pi/(n+1))
print(f'Tridiag eigenvalue: {ev:.6e}, expected ~{expected:.6f}')
sys.exit(0 if abs(ev - expected) / expected < 0.01 else 1)
PYEOF_EV5
check "Power iteration on 20x20 tridiag" $?

########################################
# Test 50: Inverse iteration on 20x20 tridiag - smallest eigenvalue
########################################
OUT=$(/app/numsim eigenvalue --input /tmp/test_data/eigen_tridiag20.mtx \
    --method inverse --tol 1e-10 --maxiter 5000 \
    --solver cg --precond jacobi --solver-tol 1e-12 --solver-maxiter 1000 2>&1)
echo "$OUT"
echo "$OUT" > /tmp/test_data/ev_inv_tridiag_out.txt
python3 << 'PYEOF_EV6'
import sys, re, math
with open('/tmp/test_data/ev_inv_tridiag_out.txt') as f:
    output = f.read()
m = re.search(r'eigenvalue:\s*([0-9.eE+-]+)', output)
if not m:
    print('No eigenvalue found')
    sys.exit(1)
ev = float(m.group(1))
n = 20
expected = 4 - 2*math.cos(math.pi/(n+1))
print(f'Inverse tridiag eigenvalue: {ev:.6e}, expected ~{expected:.6f}')
sys.exit(0 if abs(ev - expected) / expected < 0.01 else 1)
PYEOF_EV6
check "Inverse iteration: smallest eigenvalue of 20x20 tridiag" $?

########################################
# Test 51: Poisson history file has 3 columns
########################################
/app/numsim poisson --nx 11 --ny 11 --x0 0 --x1 1 --y0 0 --y1 1 \
    --source /tmp/test_data/poisson_source_11.txt \
    --bc-left dirichlet:/tmp/test_data/bc11_left.txt \
    --bc-right dirichlet:/tmp/test_data/bc11_right.txt \
    --bc-bottom dirichlet:/tmp/test_data/bc11_bottom.txt \
    --bc-top dirichlet:/tmp/test_data/bc11_top.txt \
    --solver cg --precond jacobi --tol 1e-10 --maxiter 5000 \
    --history /tmp/test_data/poisson_hist.txt \
    --output /tmp/test_data/poisson_hist_sol.mtx > /dev/null 2>&1

python3 -c "
import sys
with open('/tmp/test_data/poisson_hist.txt') as f:
    lines = [l.strip() for l in f if l.strip()]
ok = True
for line in lines:
    parts = line.split('\t')
    if len(parts) != 3:
        print(f'Expected 3 cols, got {len(parts)}: {repr(line)}')
        ok = False; break
    try:
        int(parts[0]); float(parts[1]); float(parts[2])
    except ValueError:
        ok = False; break
print(f'Poisson history: {len(lines)} entries, 3-col format ok={ok}')
sys.exit(0 if ok and len(lines) >= 2 else 1)
"
check "Poisson history file has 3 tab-separated columns" $?

########################################
# Test 52: History last entry matches reported residual
########################################
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/lap_20.mtx --rhs /tmp/test_data/rhs_lap20.mtx \
    --solver cg --precond ilu0 --tol 1e-10 --maxiter 200 \
    --history /tmp/test_data/hist_cross.txt \
    --output /tmp/test_data/hist_cross_sol.mtx 2>&1)
echo "$OUT" > /tmp/test_data/hist_cross_out.txt
python3 << 'PYEOF_CROSS1'
import sys, re
with open('/tmp/test_data/hist_cross_out.txt') as f:
    output = f.read()
m = re.search(r'residual:\s*([0-9.eE+-]+)', output)
if not m:
    print('No residual in output')
    sys.exit(1)
reported_res = float(m.group(1))

with open('/tmp/test_data/hist_cross.txt') as f:
    lines = [l.strip() for l in f if l.strip()]
if not lines:
    print('Empty history file')
    sys.exit(1)
last_true_res = float(lines[-1].split('\t')[1])

ratio = abs(reported_res - last_true_res) / max(reported_res, 1e-30)
print(f'Reported residual: {reported_res:.6e}, history last: {last_true_res:.6e}, diff_ratio: {ratio:.6e}')
sys.exit(0 if ratio < 0.01 else 1)
PYEOF_CROSS1
check "History last entry matches reported residual" $?

########################################
# Test 53: Eigenvalue determinism (srand(42))
########################################
OUT1=$(/app/numsim eigenvalue --input /tmp/test_data/eigen_tridiag20.mtx \
    --method power --tol 1e-10 --maxiter 5000 \
    --solver cg --precond none 2>&1)
echo "$OUT1" > /tmp/test_data/ev_det1.txt
OUT2=$(/app/numsim eigenvalue --input /tmp/test_data/eigen_tridiag20.mtx \
    --method power --tol 1e-10 --maxiter 5000 \
    --solver cg --precond none 2>&1)
echo "$OUT2" > /tmp/test_data/ev_det2.txt
python3 << 'PYEOF_DET'
import sys, re
with open('/tmp/test_data/ev_det1.txt') as f:
    out1 = f.read()
with open('/tmp/test_data/ev_det2.txt') as f:
    out2 = f.read()
m1 = re.search(r'eigenvalue:\s*([0-9.eE+-]+)', out1)
m2 = re.search(r'eigenvalue:\s*([0-9.eE+-]+)', out2)
if not m1 or not m2:
    print('Could not parse eigenvalue from both runs')
    sys.exit(1)
ev1 = float(m1.group(1))
ev2 = float(m2.group(1))
it1 = re.search(r'iterations:\s*(\d+)', out1)
it2 = re.search(r'iterations:\s*(\d+)', out2)
if it1 and it2:
    print(f'Run1: ev={ev1:.15e}, iter={it1.group(1)}')
    print(f'Run2: ev={ev2:.15e}, iter={it2.group(1)}')
sys.exit(0 if ev1 == ev2 else 1)
PYEOF_DET
check "Eigenvalue deterministic (srand(42)): identical results" $?

########################################
# Test 54: Shifted inverse on tridiag20 with GMRES+ILU0
########################################
OUT=$(/app/numsim eigenvalue --input /tmp/test_data/eigen_tridiag20.mtx \
    --method shifted-inverse --shift 3.5 --tol 1e-8 --maxiter 5000 \
    --solver gmres --precond ilu0 --restart 20 \
    --solver-tol 1e-12 --solver-maxiter 1000 2>&1)
echo "$OUT"
echo "$OUT" > /tmp/test_data/ev_shifted_tridiag_out.txt
python3 << 'PYEOF_EV7'
import sys, re, math
with open('/tmp/test_data/ev_shifted_tridiag_out.txt') as f:
    output = f.read()
m = re.search(r'eigenvalue:\s*([0-9.eE+-]+)', output)
if not m:
    print('No eigenvalue found')
    sys.exit(1)
ev = float(m.group(1))
n = 20
candidates = [4 - 2*math.cos(k*math.pi/(n+1)) for k in range(1, n+1)]
nearest = min(candidates, key=lambda x: abs(x - 3.5))
print(f'Shifted inverse eigenvalue: {ev:.6e}, expected ~{nearest:.6f}')
sys.exit(0 if abs(ev - nearest) / nearest < 0.02 else 1)
PYEOF_EV7
check "Shifted inverse on tridiag20: eigenvalue nearest 3.5" $?

########################################
# Test 55: Preconditioned residual quantitative check (Jacobi)
########################################
# For spd_4x4 (diag all 4.0, b=[4,4,4,4], ||b||=8), Jacobi M^{-1}=diag(0.25)
# hist col2 = ||r||/||b|| (true rel), col3 = ||M^{-1}r|| = 0.25*||r|| (abs)
# Ratio col3/col2 = 0.25*||b|| = 2.0 (constant across all iterations)
python3 -c "
import sys
with open('/tmp/test_data/hist3col.txt') as f:
    lines = [l.strip() for l in f if l.strip()]
ok = True
for i, line in enumerate(lines):
    parts = line.split('\t')
    true_rel = float(parts[1])
    precond_abs = float(parts[2])
    if true_rel > 1e-12 and precond_abs > 1e-12:
        ratio = precond_abs / true_rel
        if abs(ratio - 2.0) > 0.1:
            print(f'Iter {i}: ratio={ratio:.6f} (expected 2.0)')
            ok = False
            break
if ok:
    print(f'All {len(lines)} entries: precond/true_rel ratio ~2.0 (correct)')
sys.exit(0 if ok else 1)
"
check "Preconditioned residual: Jacobi on uniform diagonal, ratio=2.0" $?

########################################
# Test 50: eigenvector_residual output field present
########################################
python3 << 'PYEOF_EVR1'
import sys, re
with open('/tmp/test_data/ev_power_out.txt') as f:
    output = f.read()
m = re.search(r'eigenvector_residual:\s*([0-9.eE+-]+|nan|inf)', output)
if not m:
    print('No eigenvector_residual field found')
    sys.exit(1)
print(f'eigenvector_residual: {m.group(1)}')
sys.exit(0)
PYEOF_EVR1
check "eigenvector_residual field present in power output" $?

########################################
# Test 51: eigenvector_residual is small for converged power iteration
########################################
python3 << 'PYEOF_EVR2'
import sys, re
with open('/tmp/test_data/ev_power_out.txt') as f:
    output = f.read()
m = re.search(r'eigenvector_residual:\s*([0-9.eE+-]+)', output)
if not m:
    print('No eigenvector_residual value')
    sys.exit(1)
res = float(m.group(1))
# For converged power iteration with tol=1e-8, residual should be very small
print(f'eigenvector_residual: {res:.6e} (should be < 1e-3)')
sys.exit(0 if res < 1e-3 else 1)
PYEOF_EVR2
check "eigenvector_residual small for converged power (diag4)" $?

########################################
# Test 52: eigvec-output writes correct eigenvector file
########################################
OUT=$(/app/numsim eigenvalue --input /tmp/test_data/eigen_diag4.mtx \
    --method power --tol 1e-8 --maxiter 1000 \
    --solver cg --precond none \
    --eigvec-output /tmp/test_data/eigvec_power.mtx 2>&1)
echo "$OUT"
python3 << 'PYEOF_EVR3'
import sys, math
vals = []
with open('/tmp/test_data/eigvec_power.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))
if len(vals) != 4:
    print(f'Expected 4 entries, got {len(vals)}')
    sys.exit(1)
# Eigenvector should be unit-normalized
norm = math.sqrt(sum(v*v for v in vals))
print(f'Eigenvector: {vals}, norm={norm:.6e}')
sys.exit(0 if abs(norm - 1.0) < 1e-6 else 1)
PYEOF_EVR3
check "eigvec-output: correct size and unit-normalized" $?

########################################
# Test 53: Eigenvector satisfies Av = lambda*v
########################################
python3 << 'PYEOF_EVR4'
import sys, re, math
# Read eigenvalue
with open('/tmp/test_data/eigvec_power.mtx') as f:
    lines = f.readlines()
vals = []
for line in lines:
    if line.startswith('%') or line.strip() == '': continue
    parts = line.strip().split()
    if len(parts) == 2 and parts[1] == '1': continue
    vals.append(float(parts[0]))
v = vals

# Matrix is diag(4,3,2,1)
A_diag = [4.0, 3.0, 2.0, 1.0]

# Get eigenvalue from power output
import re
out = open('/tmp/test_data/ev_power_out.txt').read()
m = re.search(r'eigenvalue:\s*([0-9.eE+-]+)', out)
lam = float(m.group(1))

# Check Av = lambda*v
Av = [A_diag[i]*v[i] for i in range(4)]
lv = [lam*v[i] for i in range(4)]
diff = math.sqrt(sum((Av[i]-lv[i])**2 for i in range(4)))
print(f'||Av - lambda*v|| = {diff:.6e}, lambda={lam:.6e}')
sys.exit(0 if diff < 1e-3 else 1)
PYEOF_EVR4
check "Eigenvector Av = lambda*v cross-validation (diag4)" $?

########################################
# Test 54: Inverse iteration eigvec-output and residual
########################################
OUT=$(/app/numsim eigenvalue --input /tmp/test_data/eigen_tridiag20.mtx \
    --method inverse --tol 1e-10 --maxiter 5000 \
    --solver cg --precond jacobi --solver-tol 1e-12 --solver-maxiter 1000 \
    --eigvec-output /tmp/test_data/eigvec_inverse.mtx 2>&1)
echo "$OUT"
echo "$OUT" > /tmp/test_data/ev_inv_eigvec_out.txt
python3 << 'PYEOF_EVR5'
import sys, re, math
# Check eigenvector_residual is present and small
with open('/tmp/test_data/ev_inv_eigvec_out.txt') as f:
    output = f.read()
m = re.search(r'eigenvector_residual:\s*([0-9.eE+-]+)', output)
if not m:
    print('No eigenvector_residual in inverse output')
    sys.exit(1)
res = float(m.group(1))
print(f'Inverse eigenvector_residual: {res:.6e}')
# Check eigenvector file exists and has 20 entries
vals = []
with open('/tmp/test_data/eigvec_inverse.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))
norm = math.sqrt(sum(v*v for v in vals))
print(f'Eigvec entries: {len(vals)}, norm: {norm:.6e}, residual: {res:.6e}')
ok = len(vals) == 20 and abs(norm - 1.0) < 1e-6 and res < 1e-3
sys.exit(0 if ok else 1)
PYEOF_EVR5
check "Inverse eigvec-output: 20 entries, normalized, small residual" $?

########################################
# Test 55: eigenvector_residual present for shifted-inverse too
########################################
python3 << 'PYEOF_EVR6'
import sys, re
with open('/tmp/test_data/ev_shifted_out.txt') as f:
    output = f.read()
m = re.search(r'eigenvector_residual:\s*([0-9.eE+-]+)', output)
if not m:
    print('No eigenvector_residual in shifted-inverse output')
    sys.exit(1)
res = float(m.group(1))
print(f'Shifted-inverse eigenvector_residual: {res:.6e}')
sys.exit(0 if res < 1e-4 else 1)
PYEOF_EVR6
check "Shifted-inverse eigenvector_residual present and small" $?

########################################
# Test 50: Power iteration on 50x50 tridiag (stress test)
########################################
OUT=$(/app/numsim eigenvalue --input /tmp/test_data/eigen_tridiag50.mtx \
    --method power --tol 1e-10 --maxiter 10000 \
    --solver cg --precond none 2>&1)
echo "$OUT"
echo "$OUT" > /tmp/test_data/ev_power_50.txt
python3 << 'PYEOF_EV50'
import sys, re, math
with open('/tmp/test_data/ev_power_50.txt') as f:
    output = f.read()
m = re.search(r'eigenvalue:\s*([0-9.eE+-]+)', output)
if not m:
    print('No eigenvalue found')
    sys.exit(1)
ev = float(m.group(1))
n = 50
expected = 4 - 2*math.cos(n*math.pi/(n+1))
print(f'Power 50x50: ev={ev:.6e}, expected ~{expected:.6f}')
sys.exit(0 if abs(ev - expected) / expected < 0.01 else 1)
PYEOF_EV50
check "Power iteration on 50x50 tridiag: largest eigenvalue" $?

########################################
# Test 51: Eigenvector dominant component on diagonal matrix
########################################
# For diag(4,3,2,1), eigenvector for lambda_max=4 should have largest component at index 0
python3 << 'PYEOF_EVDOM'
import sys, math
vals = []
with open('/tmp/test_data/eigvec_power.mtx') as f:
    for line in f:
        if line.startswith('%') or line.strip() == '': continue
        parts = line.strip().split()
        if len(parts) == 2 and parts[1] == '1': continue
        vals.append(float(parts[0]))
if len(vals) != 4:
    print(f'Expected 4 entries, got {len(vals)}')
    sys.exit(1)
# The dominant component should be index 0 (eigenvalue 4.0)
abs_vals = [abs(v) for v in vals]
max_idx = abs_vals.index(max(abs_vals))
print(f'Eigenvector abs: {[f"{v:.6e}" for v in abs_vals]}, dominant index: {max_idx}')
# Index 0 should be dominant and its abs value should be > 0.99
ok = max_idx == 0 and abs_vals[0] > 0.99
sys.exit(0 if ok else 1)
PYEOF_EVDOM
check "Eigenvector dominant component at index 0 (diag4 lambda_max=4)" $?





########################################
# ROUND 5 TESTS: MATINFO COMMAND
########################################

########################################
# Test 50: matinfo on SPD matrix - all fields present
########################################
OUT=$(/app/numsim matinfo --input /tmp/test_data/spd_4x4.mtx 2>&1)
echo "$OUT"
echo "$OUT" > /tmp/test_data/matinfo_spd_out.txt
python3 -c "
import sys, re
with open('/tmp/test_data/matinfo_spd_out.txt') as f:
    output = f.read()
fields = ['rows', 'cols', 'nnz', 'symmetric', 'bandwidth', 'frobenius_norm',
          'diagonal_dominance', 'max_abs_value', 'min_abs_nonzero']
missing = [f for f in fields if not re.search(f + r':', output)]
if missing:
    print(f'Missing fields: {missing}')
    sys.exit(1)
print('All 9 matinfo fields present')
"
check "matinfo SPD: all 9 fields present" $?

########################################
# Test 51: matinfo rows/cols/nnz correct
########################################
python3 -c "
import sys, re
with open('/tmp/test_data/matinfo_spd_out.txt') as f:
    output = f.read()
m_r = re.search(r'rows:\s*(\d+)', output)
m_c = re.search(r'cols:\s*(\d+)', output)
m_n = re.search(r'nnz:\s*(\d+)', output)
if not (m_r and m_c and m_n):
    print('Could not parse rows/cols/nnz'); sys.exit(1)
r,c,n = int(m_r.group(1)), int(m_c.group(1)), int(m_n.group(1))
print(f'rows={r}, cols={c}, nnz={n}')
ok = (r == 4 and c == 4 and n == 12)
if not ok: print('Expected rows=4, cols=4, nnz=12')
sys.exit(0 if ok else 1)
"
check "matinfo SPD: rows=4, cols=4, nnz=12" $?

########################################
# Test 52: matinfo symmetric detection
########################################
python3 -c "
import sys, re
with open('/tmp/test_data/matinfo_spd_out.txt') as f:
    output = f.read()
m = re.search(r'symmetric:\s*(\S+)', output)
if not m: print('No symmetric field'); sys.exit(1)
val = m.group(1).lower()
print(f'symmetric: {val}')
sys.exit(0 if val == 'yes' else 1)
"
check "matinfo SPD: symmetric=yes" $?

########################################
# Test 53: matinfo bandwidth
########################################
python3 -c "
import sys, re
with open('/tmp/test_data/matinfo_spd_out.txt') as f:
    output = f.read()
m = re.search(r'bandwidth:\s*(\d+)', output)
if not m: print('No bandwidth field'); sys.exit(1)
bw = int(m.group(1))
print(f'bandwidth: {bw}, expected: 2')
sys.exit(0 if bw == 2 else 1)
"
check "matinfo SPD: bandwidth=2" $?

########################################
# Test 54: matinfo on general format matrix
########################################
OUT_TRI=$(/app/numsim matinfo --input /tmp/test_data/tridiag_4x4.mtx 2>&1)
echo "$OUT_TRI"
echo "$OUT_TRI" > /tmp/test_data/matinfo_tri_out.txt
python3 -c "
import sys, re
with open('/tmp/test_data/matinfo_tri_out.txt') as f:
    output = f.read()
m = re.search(r'symmetric:\s*(\S+)', output)
if not m: print('No symmetric field'); sys.exit(1)
val = m.group(1).lower()
print(f'tridiag symmetric: {val}')
sys.exit(0 if val == 'yes' else 1)
"
check "matinfo tridiag: symmetric detection (general format)" $?

########################################
# Test 55: matinfo diagonal dominance
########################################
python3 -c "
import sys, re
with open('/tmp/test_data/matinfo_spd_out.txt') as f:
    output = f.read()
m = re.search(r'diagonal_dominance:\s*(\S+)', output)
if not m: print('No diagonal_dominance field'); sys.exit(1)
val = m.group(1).lower()
print(f'diagonal_dominance: {val}')
sys.exit(0 if val == 'strict' else 1)
"
check "matinfo SPD: diagonal_dominance=strict" $?

########################################
# Test 56: matinfo on diagonal matrix
########################################
OUT_DIAG=$(/app/numsim matinfo --input /tmp/test_data/eigen_diag4.mtx 2>&1)
echo "$OUT_DIAG"
echo "$OUT_DIAG" > /tmp/test_data/matinfo_diag_out.txt
python3 -c "
import sys, re
with open('/tmp/test_data/matinfo_diag_out.txt') as f:
    output = f.read()
m_bw = re.search(r'bandwidth:\s*(\d+)', output)
m_sym = re.search(r'symmetric:\s*(\S+)', output)
m_dd = re.search(r'diagonal_dominance:\s*(\S+)', output)
if not (m_bw and m_sym and m_dd):
    print('Missing fields'); sys.exit(1)
bw = int(m_bw.group(1))
sym = m_sym.group(1).lower()
dd = m_dd.group(1).lower()
print(f'bandwidth={bw}, symmetric={sym}, diagonal_dominance={dd}')
ok = (bw == 0 and sym == 'yes' and dd == 'strict')
if not ok: print('Expected bandwidth=0, symmetric=yes, diagonal_dominance=strict')
sys.exit(0 if ok else 1)
"
check "matinfo diagonal: bw=0, sym=yes, dd=strict" $?

########################################
# Test 57: matinfo frobenius norm
########################################
python3 -c "
import sys, re, math
with open('/tmp/test_data/matinfo_diag_out.txt') as f:
    output = f.read()
m = re.search(r'frobenius_norm:\s*([0-9.eE+-]+)', output)
if not m: print('No frobenius_norm field'); sys.exit(1)
reported = float(m.group(1))
expected = math.sqrt(30.0)
rel_err = abs(reported - expected) / expected
print(f'frobenius_norm: reported={reported:.6e}, expected={expected:.6e}, rel_err={rel_err:.6e}')
sys.exit(0 if rel_err < 1e-4 else 1)
"
check "matinfo diagonal: frobenius_norm ~ sqrt(30)" $?


########################################
# R5 DIFFICULTY INCREASE: ADVANCED MATINFO TESTS
########################################

########################################
# Test 58: matinfo non-symmetric matrix: symmetric=no
########################################
OUT_NS=$(/app/numsim matinfo --input /tmp/test_data/nonsym_3x3.mtx 2>&1)
echo "$OUT_NS"
echo "$OUT_NS" > /tmp/test_data/matinfo_nonsym_out.txt
python3 -c "
import sys, re
with open('/tmp/test_data/matinfo_nonsym_out.txt') as f:
    output = f.read()
m = re.search(r'symmetric:\s*(\S+)', output)
if not m: print('No symmetric field'); sys.exit(1)
val = m.group(1).lower()
print(f'symmetric: {val}')
sys.exit(0 if val == 'no' else 1)
"
check "matinfo nonsym: symmetric=no" $?

########################################
# Test 59: matinfo sym MTX nnz counts both directions
########################################
OUT_ST=$(/app/numsim matinfo --input /tmp/test_data/sym_tridiag5.mtx 2>&1)
echo "$OUT_ST"
echo "$OUT_ST" > /tmp/test_data/matinfo_symtri_out.txt
python3 -c "
import sys, re
with open('/tmp/test_data/matinfo_symtri_out.txt') as f:
    output = f.read()
m = re.search(r'nnz:\s*(\d+)', output)
if not m: print('No nnz field'); sys.exit(1)
nnz = int(m.group(1))
print(f'nnz: {nnz}, expected 13')
sys.exit(0 if nnz == 13 else 1)
"
check "matinfo sym MTX: nnz=13 (off-diag counted twice)" $?

########################################
# Test 60: matinfo sym MTX Frobenius norm
########################################
python3 -c "
import sys, re, math
with open('/tmp/test_data/matinfo_symtri_out.txt') as f:
    output = f.read()
m = re.search(r'frobenius_norm:\s*([0-9.eE+-]+)', output)
if not m: print('No frobenius_norm'); sys.exit(1)
reported = float(m.group(1))
expected = math.sqrt(188.0)
rel_err = abs(reported - expected) / expected
print(f'frob: reported={reported:.8e}, expected={expected:.8e}, rel_err={rel_err:.2e}')
sys.exit(0 if rel_err < 1e-4 else 1)
"
check "matinfo sym MTX: frobenius=sqrt(188)" $?

########################################
# Test 61: matinfo weak diagonal dominance
########################################
OUT_WDD=$(/app/numsim matinfo --input /tmp/test_data/weak_dd_4x4.mtx 2>&1)
echo "$OUT_WDD"
echo "$OUT_WDD" > /tmp/test_data/matinfo_wdd_out.txt
python3 -c "
import sys, re
with open('/tmp/test_data/matinfo_wdd_out.txt') as f:
    output = f.read()
m = re.search(r'diagonal_dominance:\s*(\S+)', output)
if not m: print('No diagonal_dominance field'); sys.exit(1)
val = m.group(1).lower()
print(f'diagonal_dominance: {val}')
sys.exit(0 if val == 'weak' else 1)
"
check "matinfo weak_dd: diagonal_dominance=weak" $?

########################################
# Test 62: matinfo none diagonal dominance
########################################
OUT_NDD=$(/app/numsim matinfo --input /tmp/test_data/none_dd_3x3.mtx 2>&1)
echo "$OUT_NDD"
echo "$OUT_NDD" > /tmp/test_data/matinfo_ndd_out.txt
python3 -c "
import sys, re
with open('/tmp/test_data/matinfo_ndd_out.txt') as f:
    output = f.read()
m = re.search(r'diagonal_dominance:\s*(\S+)', output)
if not m: print('No diagonal_dominance field'); sys.exit(1)
val = m.group(1).lower()
print(f'diagonal_dominance: {val}')
sys.exit(0 if val == 'none' else 1)
"
check "matinfo none_dd: diagonal_dominance=none" $?

########################################
# Test 63: matinfo sym6 nnz and Frobenius cross-check
########################################
OUT_S6=$(/app/numsim matinfo --input /tmp/test_data/sym6.mtx 2>&1)
echo "$OUT_S6"
echo "$OUT_S6" > /tmp/test_data/matinfo_sym6_out.txt
python3 -c "
import sys, re, math
with open('/tmp/test_data/matinfo_sym6_out.txt') as f:
    output = f.read()
m_nnz = re.search(r'nnz:\s*(\d+)', output)
m_frob = re.search(r'frobenius_norm:\s*([0-9.eE+-]+)', output)
m_sym = re.search(r'symmetric:\s*(\S+)', output)
if not (m_nnz and m_frob and m_sym):
    print('Missing fields'); sys.exit(1)
nnz = int(m_nnz.group(1))
frob = float(m_frob.group(1))
sym = m_sym.group(1).lower()
expected_frob = math.sqrt(65.0)
rel_err = abs(frob - expected_frob) / expected_frob
print(f'nnz={nnz}(exp 20), frob={frob:.8e}(exp {expected_frob:.8e}), sym={sym}')
ok = (nnz == 20) and (rel_err < 1e-4) and (sym == 'yes')
sys.exit(0 if ok else 1)
"
check "matinfo sym6: nnz=20, frob=sqrt(65), symmetric=yes" $?

########################################
# Test 64: matinfo nonsym nnz and bandwidth
########################################
python3 -c "
import sys, re
with open('/tmp/test_data/matinfo_nonsym_out.txt') as f:
    output = f.read()
m_nnz = re.search(r'nnz:\s*(\d+)', output)
m_bw = re.search(r'bandwidth:\s*(\d+)', output)
if not (m_nnz and m_bw):
    print('Missing fields'); sys.exit(1)
nnz = int(m_nnz.group(1))
bw = int(m_bw.group(1))
print(f'nnz={nnz}(exp 7), bandwidth={bw}(exp 1)')
sys.exit(0 if nnz == 7 and bw == 1 else 1)
"
check "matinfo nonsym: nnz=7, bandwidth=1" $?

########################################
# Test 65: matinfo 50x50 tridiag properties
########################################
OUT_50=$(/app/numsim matinfo --input /tmp/test_data/eigen_tridiag50.mtx 2>&1)
echo "$OUT_50" > /tmp/test_data/matinfo_tri50_out.txt
python3 -c "
import sys, re, math
with open('/tmp/test_data/matinfo_tri50_out.txt') as f:
    out = f.read()
m_r = re.search(r'rows:\s*(\d+)', out)
m_nnz = re.search(r'nnz:\s*(\d+)', out)
m_bw = re.search(r'bandwidth:\s*(\d+)', out)
m_dd = re.search(r'diagonal_dominance:\s*(\S+)', out)
m_sym = re.search(r'symmetric:\s*(\S+)', out)
if not all([m_r, m_nnz, m_bw, m_dd, m_sym]):
    print('Missing fields'); sys.exit(1)
rows = int(m_r.group(1))
nnz = int(m_nnz.group(1))
bw = int(m_bw.group(1))
dd = m_dd.group(1).lower()
sym = m_sym.group(1).lower()
expected_nnz = 148
print(f'rows={rows}, nnz={nnz}(exp {expected_nnz}), bw={bw}, dd={dd}, sym={sym}')
ok = (rows == 50 and nnz == expected_nnz and bw == 1 and dd == 'strict' and sym == 'yes')
sys.exit(0 if ok else 1)
"
check "matinfo tridiag50: rows=50, nnz=148, bw=1, dd=strict, sym=yes" $?


########################################
# R5 DIFFICULTY INCREASE 2: HARDER MATINFO TESTS
########################################

########################################
# Test 66: matinfo sym tridiag10: nnz counting at larger scale
########################################
OUT_ST10=$(/app/numsim matinfo --input /tmp/test_data/sym_tridiag10.mtx 2>&1)
echo "$OUT_ST10" > /tmp/test_data/matinfo_symtri10_out.txt
python3 -c "
import sys, re, math
with open('/tmp/test_data/matinfo_symtri10_out.txt') as f:
    output = f.read()
m_nnz = re.search(r'nnz:\s*(\d+)', output)
m_bw = re.search(r'bandwidth:\s*(\d+)', output)
m_frob = re.search(r'frobenius_norm:\s*([0-9.eE+-]+)', output)
m_sym = re.search(r'symmetric:\s*(\S+)', output)
if not all([m_nnz, m_bw, m_frob, m_sym]):
    print('Missing fields'); sys.exit(1)
nnz = int(m_nnz.group(1))
bw = int(m_bw.group(1))
frob = float(m_frob.group(1))
sym = m_sym.group(1).lower()
# 10 diag + 2*9 off = 28 nnz, bw=1
# Frob^2 = 10*16 + 2*9*1 = 160+18 = 178
expected_frob = math.sqrt(178.0)
expected_nnz = 28
rel_err = abs(frob - expected_frob) / expected_frob
print(f'nnz={nnz}(exp {expected_nnz}), bw={bw}, frob={frob:.6e}(exp {expected_frob:.6e}), sym={sym}')
ok = (nnz == expected_nnz and bw == 1 and rel_err < 1e-4 and sym == 'yes')
sys.exit(0 if ok else 1)
"
check "matinfo sym_tridiag10: nnz=28, bw=1, frob=sqrt(178)" $?

########################################
# Test 67: matinfo missing diagonal → dd=none
########################################
OUT_MD=$(/app/numsim matinfo --input /tmp/test_data/missing_diag_3x3.mtx 2>&1)
echo "$OUT_MD" > /tmp/test_data/matinfo_missdiag_out.txt
python3 -c "
import sys, re
with open('/tmp/test_data/matinfo_missdiag_out.txt') as f:
    output = f.read()
m_dd = re.search(r'diagonal_dominance:\s*(\S+)', output)
m_nnz = re.search(r'nnz:\s*(\d+)', output)
m_sym = re.search(r'symmetric:\s*(\S+)', output)
if not (m_dd and m_nnz and m_sym):
    print('Missing fields'); sys.exit(1)
dd = m_dd.group(1).lower()
nnz = int(m_nnz.group(1))
sym = m_sym.group(1).lower()
print(f'dd={dd}, nnz={nnz}, sym={sym}')
ok = (dd == 'none' and nnz == 5 and sym == 'no')
sys.exit(0 if ok else 1)
"
check "matinfo missing_diag: dd=none, nnz=5, sym=no" $?

########################################
# Test 68: matinfo pentadiag sym: bandwidth=2 and nnz
########################################
OUT_PD=$(/app/numsim matinfo --input /tmp/test_data/sym_penta5.mtx 2>&1)
echo "$OUT_PD" > /tmp/test_data/matinfo_penta_out.txt
python3 -c "
import sys, re, math
with open('/tmp/test_data/matinfo_penta_out.txt') as f:
    output = f.read()
m_nnz = re.search(r'nnz:\s*(\d+)', output)
m_bw = re.search(r'bandwidth:\s*(\d+)', output)
m_frob = re.search(r'frobenius_norm:\s*([0-9.eE+-]+)', output)
m_dd = re.search(r'diagonal_dominance:\s*(\S+)', output)
if not all([m_nnz, m_bw, m_frob, m_dd]):
    print('Missing fields'); sys.exit(1)
nnz = int(m_nnz.group(1))
bw = int(m_bw.group(1))
frob = float(m_frob.group(1))
dd = m_dd.group(1).lower()
# stored: 5 diag + 4 sub + 3 sub-sub = 12; off-diag = 4+3=7
# full nnz = 5 + 2*7 = 19
# Frob^2 = 5*100 + 2*4*4 + 2*3*0.25 = 500 + 32 + 1.5 = 533.5
expected_nnz = 19
expected_frob = math.sqrt(533.5)
rel_err = abs(frob - expected_frob) / expected_frob
# dd: row1: 10 > 2+0.5=2.5? no wait. symmetric pentadiag means row 1 has
# off-diag from (1,2)=-2.0 only (no (1,3) since sub-sub starts at row 3)
# row 1: diag=10, off=|-2|=2 => strict (10>2)
# row 2: diag=10, off=|-2|+|-2|=4 => strict
# row 3: diag=10, off=|0.5|+|-2|+|-2|+|0.5|=5 => strict (10>5)
# row 4: diag=10, off=|0.5|+|-2|+|-2|+|0.5|=5 => strict
# row 5: diag=10, off=|0.5|+|-2|=2.5 => strict
# So dd should be strict
print(f'nnz={nnz}(exp {expected_nnz}), bw={bw}(exp 2), frob={frob:.6e}(exp {expected_frob:.6e}), dd={dd}')
ok = (nnz == expected_nnz and bw == 2 and rel_err < 1e-4 and dd == 'strict')
sys.exit(0 if ok else 1)
"
check "matinfo penta5: nnz=19, bw=2, frob=sqrt(533.5), dd=strict" $?

########################################
# Test 69: matinfo cross-validate with eigenvalue (spectral radius)
########################################
# Power iteration on eigen_tridiag50 should give largest eigenvalue.
# matinfo should confirm properties are consistent: max_abs_value=4.0
/app/numsim matinfo --input /tmp/test_data/eigen_tridiag50.mtx > /tmp/test_data/matinfo_tri50_cv.txt 2>&1
EOUT=$(/app/numsim eigenvalue --input /tmp/test_data/eigen_tridiag50.mtx --method power --tol 1e-10 --maxiter 5000 --solver cg --precond none 2>&1)
echo "$EOUT" > /tmp/test_data/eig_power_50_out.txt
python3 -c "
import sys, re
with open('/tmp/test_data/matinfo_tri50_cv.txt') as f:
    mi = f.read()
with open('/tmp/test_data/eig_power_50_out.txt') as f:
    ei = f.read()
m_max = re.search(r'max_abs_value:\s*([0-9.eE+-]+)', mi)
m_eig = re.search(r'eigenvalue:\s*([0-9.eE+-]+)', ei)
if not (m_max and m_eig):
    print('Missing fields'); sys.exit(1)
max_abs = float(m_max.group(1))
max_eig = float(m_eig.group(1))
# spectral radius <= max_abs_value is always true for symmetric matrices
# For tridiag(4,-1,-1), spectral radius ~ 5.99 > max_abs 4.0
# Just verify eigenvalue is positive and matinfo max_abs is 4.0
print(f'max_abs={max_abs}, max_eigenvalue={max_eig}')
ok = abs(max_abs - 4.0) < 0.01 and max_eig > 4.0
sys.exit(0 if ok else 1)
"
check "matinfo/eigenvalue cross-check: max_abs=4, lambda_max>4" $?


########################################
# R5 DIFFICULTY INCREASE 3: NUMERICAL EDGE CASES
########################################

########################################
# Test 70: matinfo near-weak dominance correctly reports none
########################################
OUT_NW=$(/app/numsim matinfo --input /tmp/test_data/nearweak_4x4.mtx 2>&1)
echo "$OUT_NW" > /tmp/test_data/matinfo_nearweak_out.txt
python3 -c "
import sys, re
with open('/tmp/test_data/matinfo_nearweak_out.txt') as f:
    output = f.read()
m_dd = re.search(r'diagonal_dominance:\s*(\S+)', output)
if not m_dd: print('No diagonal_dominance'); sys.exit(1)
dd = m_dd.group(1).lower()
print(f'diagonal_dominance: {dd} (expected none due to row 3: 5.0 < 5.01)')
sys.exit(0 if dd == 'none' else 1)
"
check "matinfo nearweak: dd=none (row 3: 5.0 < 5.01)" $?

########################################
# Test 71: matinfo sym tiny off-diag: min_abs_nonzero precision
########################################
OUT_TO=$(/app/numsim matinfo --input /tmp/test_data/sym_tiny_offdiag.mtx 2>&1)
echo "$OUT_TO" > /tmp/test_data/matinfo_tiny_out.txt
python3 -c "
import sys, re, math
with open('/tmp/test_data/matinfo_tiny_out.txt') as f:
    output = f.read()
m_min = re.search(r'min_abs_nonzero:\s*([0-9.eE+-]+)', output)
m_max = re.search(r'max_abs_value:\s*([0-9.eE+-]+)', output)
m_nnz = re.search(r'nnz:\s*(\d+)', output)
m_frob = re.search(r'frobenius_norm:\s*([0-9.eE+-]+)', output)
if not all([m_min, m_max, m_nnz, m_frob]):
    print('Missing fields'); sys.exit(1)
min_v = float(m_min.group(1))
max_v = float(m_max.group(1))
nnz = int(m_nnz.group(1))
frob = float(m_frob.group(1))
expected_frob = math.sqrt(140000.0)
rel_frob = abs(frob - expected_frob) / expected_frob
print(f'min={min_v:.2e}(exp 1e-15), max={max_v}(exp 300), nnz={nnz}(exp 7), frob={frob:.6e}')
ok = (abs(min_v - 1e-15)/1e-15 < 0.01 and abs(max_v - 300.0) < 0.01 and nnz == 7 and rel_frob < 1e-4)
sys.exit(0 if ok else 1)
"
check "matinfo tiny_offdiag: min=1e-15, max=300, nnz=7" $?

########################################
# Test 72: matinfo rectangular matrix (3x4)
########################################
OUT_RC=$(/app/numsim matinfo --input /tmp/test_data/rect_3x4.mtx 2>&1)
echo "$OUT_RC" > /tmp/test_data/matinfo_rect_out.txt
python3 -c "
import sys, re
with open('/tmp/test_data/matinfo_rect_out.txt') as f:
    output = f.read()
m_r = re.search(r'rows:\s*(\d+)', output)
m_c = re.search(r'cols:\s*(\d+)', output)
m_nnz = re.search(r'nnz:\s*(\d+)', output)
m_bw = re.search(r'bandwidth:\s*(\d+)', output)
m_sym = re.search(r'symmetric:\s*(\S+)', output)
if not all([m_r, m_c, m_nnz, m_bw, m_sym]):
    print('Missing fields'); sys.exit(1)
rows = int(m_r.group(1))
cols = int(m_c.group(1))
nnz = int(m_nnz.group(1))
bw = int(m_bw.group(1))
sym = m_sym.group(1).lower()
print(f'rows={rows}, cols={cols}, nnz={nnz}, bw={bw}, sym={sym}')
ok = (rows == 3 and cols == 4 and nnz == 6 and bw == 2 and sym == 'no')
sys.exit(0 if ok else 1)
"
check "matinfo rect_3x4: rows=3, cols=4, nnz=6, bw=2, sym=no" $?

########################################
# Test 73: matinfo eigenvalue cross-check: Frobenius vs spectral
########################################
/app/numsim matinfo --input /tmp/test_data/eigen_tridiag20.mtx > /tmp/test_data/matinfo_tri20_cv.txt 2>&1
/app/numsim eigenvalue --input /tmp/test_data/eigen_tridiag20.mtx --method power --tol 1e-10 --maxiter 5000 --solver cg --precond none > /tmp/test_data/eig_power_20_cv.txt 2>&1
python3 -c "
import sys, re
with open('/tmp/test_data/matinfo_tri20_cv.txt') as f:
    mi = f.read()
with open('/tmp/test_data/eig_power_20_cv.txt') as f:
    ei = f.read()
m_frob = re.search(r'frobenius_norm:\s*([0-9.eE+-]+)', mi)
m_eig = re.search(r'eigenvalue:\s*([0-9.eE+-]+)', ei)
if not (m_frob and m_eig):
    print('Missing fields'); sys.exit(1)
frob = float(m_frob.group(1))
eig = float(m_eig.group(1))
print(f'Frobenius={frob:.6e}, max_eigenvalue={eig:.6e}')
ok = frob >= eig * 0.99
sys.exit(0 if ok else 1)
"
check "matinfo Frobenius >= spectral radius (tridiag20)" $?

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
