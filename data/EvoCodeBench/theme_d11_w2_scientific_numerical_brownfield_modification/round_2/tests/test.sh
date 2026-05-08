#!/bin/bash
# Round 2 test: convergence reporting correction + heat equation solver
# Cumulative: includes all round 1 tests plus round 2 tests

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
echo "$OUT" | grep -qi "error.*ssor.omega.*\(0.*2\)"
check "SSOR omega > 2 rejected" $?

OUT=$(/app/numsim sparse-solve --input /tmp/test_data/spd_4x4.mtx --rhs /tmp/test_data/rhs_ones.mtx \
    --solver cg --precond ssor --ssor-omega -0.5 --tol 1e-10 --maxiter 100 2>&1)
echo "$OUT" | grep -qi "error.*ssor.omega.*\(0.*2\)"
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
