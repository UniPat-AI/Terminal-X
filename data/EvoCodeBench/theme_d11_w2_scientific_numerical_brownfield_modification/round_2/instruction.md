Two changes this round: fixing a convergence reporting issue and adding a transient heat equation solver.

## Convergence Reporting Correction

The iterative solvers currently report only `residual: <value>` which is the relative residual `||r||/||b||`. This needs to be tightened:

1. **Both CG and GMRES must now report the true relative residual**, computed as `||b - A*x_final|| / ||b||`, not just the internal estimate. The internal estimate can drift from the true residual due to floating-point accumulation. The output line `residual:` must show the true relative residual (recomputed after the solve finishes).

2. **Convergence history (`--history`)**: Each line must now contain two tab-separated values: `<iteration_number>\t<true_relative_residual>`. The true relative residual at each iteration is `||b - A*x_k|| / ||b||` where `x_k` is the iterate at step k. The first line must be iteration `0`, corresponding to the initial guess before any solver iteration, followed by one line for each completed iteration. Previously the history file had one residual per line with no iteration number.

3. **SSOR omega validation**: The `--ssor-omega` parameter must be validated to lie in the open interval `(0, 2)`. If omega is outside this range, print `error: ssor-omega must be in (0,2)` to stderr and exit with code 1.

4. **New output field**: After the existing three output lines (`converged`, `iterations`, `residual`), add a fourth line:
   ```
   true_residual: <value in scientific notation>
   ```
   This is the absolute (not relative) true residual norm `||b - A*x_final||`. The `residual:` line continues to show the relative value.

These changes apply to both `sparse-solve` and `poisson` commands.

## Transient Heat Equation Solver

Add a solver for the 2D heat equation on the same rectangular domain as the Poisson solver:

```
du/dt = alpha * laplacian(u) + f(x,y,t)
```

where `alpha` is the thermal diffusivity (a positive scalar constant).

**Time discretization**: Support two schemes:

- **Backward Euler** (`--scheme backward-euler`): `(I + alpha*dt*K) * u^{n+1} = u^n + dt * f^{n+1}` where `K` is the stiffness matrix (the same discrete negative Laplacian as the Poisson solver). For Dirichlet boundary nodes, the system row is replaced with identity and the RHS with the boundary value.

- **Crank-Nicolson** (`--scheme crank-nicolson`): `(I + alpha*dt/2*K) * u^{n+1} = (I - alpha*dt/2*K) * u^n + dt/2 * (f^n + f^{n+1})`. Again, Dirichlet rows are enforced.

At each time step, a sparse linear system must be solved. Use the same iterative solvers and preconditioners from the existing infrastructure.

**Boundary conditions**: Same types as the Poisson solver (Dirichlet and Neumann on each side, independently configurable). Boundary conditions are constant in time (do not change between time steps). Dirichlet nodes are enforced at every time step: the corresponding rows of the system matrix are set to identity and the RHS is set to the boundary value.

**Source term**: The source term `f(x,y,t)` is given as a sequence of snapshot files. Each file has the same format as the Poisson source file (header `nx ny` followed by `nx*ny` values). If multiple source files are provided, they correspond to time levels `t_0, t_1, ..., t_nsteps`, so implementations must accept `nsteps + 1` source snapshots and use `f^n`/`f^{n+1}` as required by the time discretization. If only one source file is provided, it is used as a constant source for all time steps.

**Initial condition**: Given as a text file with header `nx ny` followed by `nx*ny` values in row-major order (same as source file format).

**CLI**:

```
numsim heat --nx <int> --ny <int> \
    --x0 <float> --x1 <float> --y0 <float> --y1 <float> \
    --alpha <float> \
    --dt <float> --nsteps <int> \
    --scheme <backward-euler|crank-nicolson> \
    --ic <file> \
    --source <file>[,<file>,...] \
    --bc-left <dirichlet|neumann>:<file> \
    --bc-right <dirichlet|neumann>:<file> \
    --bc-bottom <dirichlet|neumann>:<file> \
    --bc-top <dirichlet|neumann>:<file> \
    --solver <cg|gmres> --precond <none|jacobi|ilu0|ssor> \
    --tol <value> --maxiter <value> \
    [--restart <m>] [--ssor-omega <value>] \
    --output <file>
```

**Output**: The `--output` file receives the solution at the **final** time step in Matrix Market array format. Additionally, print to stdout:
```
timesteps: <nsteps>
final_time: <dt * nsteps in scientific notation>
solver_calls: <total number of linear solves performed>
converged_all: <yes|no>
max_residual: <maximum true relative residual across all time step solves>
```

If any time step's linear solve does not converge within the given tolerance and maxiter, set `converged_all: no` but continue the simulation (do not abort).

**Grid indexing and stiffness matrix**: Use the same `i*ny + j` row-major indexing and the same 5-point stencil as the Poisson solver (with proper `hx`/`hy` scaling for non-square domains). The stiffness matrix `K` is identical to the Poisson system matrix (without the boundary condition modifications). Boundary conditions are applied to the time-stepping system matrix separately at each time step.

The existing `dense-solve`, `sparse-solve`, and `poisson` commands must continue to work. The convergence reporting changes apply to all commands that use iterative solvers.
