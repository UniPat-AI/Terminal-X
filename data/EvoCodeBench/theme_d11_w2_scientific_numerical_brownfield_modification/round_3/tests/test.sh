#!/bin/bash
# Round 3 test: convection-diffusion solver
# Cumulative: includes all round 1+2 tests (0-19) plus round 3 tests (20-26)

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
    if len(parts) != 2:
        print(f'Bad format line: {repr(line)}')
        ok = False
        break
    try:
        iter_num = int(parts[0])
        residual = float(parts[1])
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
check "History format: iter<TAB>residual" $?

########################################
# Test 11: SSOR omega validation
########################################
OUT=$(/app/numsim sparse-solve --input /tmp/test_data/spd_4x4.mtx --rhs /tmp/test_data/rhs_ones.mtx \
    --solver cg --precond ssor --ssor-omega 2.5 --tol 1e-10 --maxiter 100 2>&1)
EXITCODE=$?
echo "$OUT" | grep -qi "error.*ssor.omega.*\(0.*2\)" && [ "$EXITCODE" -eq 1 ]
check "SSOR omega > 2 rejected" $?

OUT=$(/app/numsim sparse-solve --input /tmp/test_data/spd_4x4.mtx --rhs /tmp/test_data/rhs_ones.mtx \
    --solver cg --precond ssor --ssor-omega -0.5 --tol 1e-10 --maxiter 100 2>&1)
EXITCODE=$?
echo "$OUT" | grep -qi "error.*ssor.omega.*\(0.*2\)" && [ "$EXITCODE" -eq 1 ]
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
    if len(parts) != 2:
        print(f'Bad format line: {repr(line)}')
        ok = False
        break
    try:
        iter_num = int(parts[0])
        residual = float(parts[1])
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
check "Convdiff history file format: iter<TAB>residual" $?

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
echo "$OUT" | grep -qi "error.*ssor.omega.*\(0.*2\)" && [ "$EXITCODE" -eq 1 ]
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
