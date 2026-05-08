Add a steady-state convection-diffusion equation solver as a new `convdiff` command. All existing commands (`dense-solve`, `sparse-solve`, `poisson`, `heat`) must continue to work unchanged.

## PDE

Solve `-kappa * laplacian(u) + vx * du/dx + vy * du/dy = f(x,y)` on `[x0,x1] x [y0,y1]` with a uniform nx-by-ny grid. `kappa > 0` is the diffusion coefficient; `vx`, `vy` are constant velocity components; `f` is a source term.

## Discretization

Grid spacing: `hx = (x1-x0)/(nx-1)`, `hy = (y1-y0)/(ny-1)`. Grid point `(i,j)` maps to linear index `i*ny + j` (row-major, i is the x-index, j is the y-index), identical to the Poisson solver.

**Diffusion term**: standard 5-point stencil with `1/hx^2` and `1/hy^2` coefficients, same as the Poisson solver.

**Convection term** (first-order upwind):
- For `vx > 0`: approximate `du/dx` at `(i,j)` as `(u_{i,j} - u_{i-1,j}) / hx` (backward difference).
- For `vx < 0`: approximate `du/dx` at `(i,j)` as `(u_{i+1,j} - u_{i,j}) / hx` (forward difference).
- For `vx == 0`: the x-convection term contributes zero.
- For `vy > 0`: approximate `du/dy` at `(i,j)` as `(u_{i,j} - u_{i,j-1}) / hy` (backward difference).
- For `vy < 0`: approximate `du/dy` at `(i,j)` as `(u_{i,j+1} - u_{i,j}) / hy` (forward difference).
- For `vy == 0`: the y-convection term contributes zero.

The combined stencil coefficients for row `k = i*ny + j` (interior nodes only) are:

| neighbor      | coefficient |
|---------------|-------------|
| `(i,j)` self  | `kappa*(2/hx^2 + 2/hy^2) + max(vx,0)/hx - min(vx,0)/hx + max(vy,0)/hy - min(vy,0)/hy` |
| `(i-1,j)`     | `-kappa/hx^2 - max(vx,0)/hx` |
| `(i+1,j)`     | `-kappa/hx^2 + min(vx,0)/hx` |
| `(i,j-1)`     | `-kappa/hy^2 - max(vy,0)/hy` |
| `(i,j+1)`     | `-kappa/hy^2 + min(vy,0)/hy` |

**Boundary conditions**: Same types and enforcement as the Poisson solver (Dirichlet: set row to identity, RHS to boundary value; Neumann: ghost-node elimination modifying the stencil and RHS). Boundary condition files have one value per boundary node.

**Source term file**: Same format as the Poisson source file (header `nx ny` followed by `nx*ny` values in row-major order).

## Cell Peclet Number

Compute `Pe = max(|vx|*hx, |vy|*hy) / (2*kappa)`. If `Pe > 1.0`, print to stderr:
```
warning: cell Peclet number <Pe in scientific notation> > 1, solution may exhibit oscillations
```
This warning is printed regardless of whether the solve converges.

## Solver

The system matrix is generally non-symmetric due to upwind convection. The `--solver` option accepts `cg` or `gmres`; when `cg` is selected for a non-symmetric system, it may diverge—this is the user's responsibility. Use GMRES for robustness. All existing preconditioners (`none`, `jacobi`, `ilu0`, `ssor`) apply unchanged.

## CLI

```
numsim convdiff --nx <int> --ny <int> \
    --x0 <float> --x1 <float> --y0 <float> --y1 <float> \
    --kappa <float> --vx <float> --vy <float> \
    --source <file> \
    --bc-left <dirichlet|neumann>:<file> \
    --bc-right <dirichlet|neumann>:<file> \
    --bc-bottom <dirichlet|neumann>:<file> \
    --bc-top <dirichlet|neumann>:<file> \
    --solver <cg|gmres> --precond <none|jacobi|ilu0|ssor> \
    --tol <float> --maxiter <int> \
    [--restart <m>] [--ssor-omega <float>] \
    --output <file> [--history <file>]
```

`--ssor-omega` must lie in `(0,2)`; if not, print `error: ssor-omega must be in (0,2)` to stderr and exit with code 1.

## Output

Print to stdout (same convergence reporting as rounds 1-2, plus one new line):
```
converged: <yes|no>
iterations: <count>
residual: <true relative residual ||b - A*x|| / ||b|| in scientific notation>
true_residual: <absolute true residual norm ||b - A*x|| in scientific notation>
peclet: <Pe in scientific notation>
```

Write the solution vector to `--output` in Matrix Market array format. If `--history` is given, write convergence history as tab-separated `<iteration>\t<true_relative_residual>` pairs, one per line. The first line must be iteration `0`, corresponding to the initial guess before any solver iteration, followed by one line for each completed iteration.
