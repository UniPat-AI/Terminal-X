We need to extend numsim with full sparse matrix support, iterative Krylov solvers with preconditioning, and a 2D Poisson equation solver that exercises all of these together. The current codebase only handles dense systems with direct LU --- that does not scale.

## Sparse Matrix Infrastructure

Implement two sparse matrix storage formats:

**CSR (Compressed Sparse Row):** Store `values[]`, `col_indices[]`, and `row_ptr[]` arrays. Row `i` has entries at positions `row_ptr[i]` through `row_ptr[i+1]-1` in the values/col_indices arrays.

**COO (Coordinate):** Store `values[]`, `row[]`, `col[]` arrays. No ordering requirement on entries, but duplicate (row, col) pairs are not allowed.

Provide conversions in both directions: CSR to COO and COO to CSR.

Implement the following operations on CSR matrices:
- **SpMV** (sparse matrix-vector multiply): `y = A * x`
- **Transpose**: produce a new CSR matrix that is the transpose of the input
- **Symmetric check**: determine whether a CSR matrix is symmetric within a given tolerance
- **Diagonal extraction**: return a vector containing the diagonal entries

Support reading and writing sparse matrices in the **Matrix Market exchange format** (`.mtx`):
- Handle the `%%MatrixMarket matrix coordinate real` header line
- Respect the `symmetric` qualifier: when present, only lower-triangular entries are stored in the file; the reader must expand them into the full matrix
- Comment lines start with `%`
- The size line gives `rows cols nnz`
- Entry lines are `row col value` with 1-based indexing

Also support reading and writing vectors in Matrix Market `array` format:
- Header: `%%MatrixMarket matrix array real general`
- Size line: `rows 1`
- One value per line

## Iterative Solvers

Implement the following iterative solvers operating on CSR matrices:

**Conjugate Gradient (CG):**
- For symmetric positive definite systems only
- Accept: CSR matrix A, RHS vector b, initial guess x0 (may be zero), relative tolerance, maximum iterations
- Convergence criterion: `||r_k||_2 / ||b||_2 < tol` where `r_k = b - A*x_k`
- Must support left-preconditioning: replace the residual equation with `M^{-1} r` at each step
- Return: solution vector, final relative residual, number of iterations taken, and a convergence history. The history must start with the relative residual for the initial guess (`iteration 0`), followed by one relative residual after each completed iteration.

**GMRES(m) with restarts:**
- For general (possibly non-symmetric) systems
- Accept: CSR matrix A, RHS b, initial guess x0, relative tolerance, max iterations, restart parameter m
- Uses modified Gram-Schmidt for orthogonalization within the Arnoldi process
- Convergence criterion: same as CG (`||r_k||_2 / ||b||_2 < tol`)
- Must support left-preconditioning
- Return: same as CG

**Preconditioners:**

Implement three preconditioners:

1. **Jacobi (diagonal):** `M = diag(A)`. Apply step: `z_i = r_i / A_{ii}`.

2. **ILU(0) (Incomplete LU with zero fill-in):** Compute factors L and U such that `L*U` approximates A, but L and U have non-zeros only where A has non-zeros. The factorization follows the IKJ variant:
   - For each row i from 1 to n-1: for each non-zero `a_{ik}` with `k < i`, compute the multiplier `a_{ik} /= a_{kk}`, then for each non-zero `a_{kj}` with `j > k`, if position `(i,j)` exists in the sparsity pattern, update `a_{ij} -= a_{ik} * a_{kj}`.
   - Apply step: forward solve with L, then back solve with U.

3. **SSOR (Symmetric Successive Over-Relaxation):** Given relaxation parameter omega (default 1.0):
   - Forward sweep: `x_i = (1-omega)*x_i + (omega/a_{ii}) * (b_i - sum_{j<i} a_{ij}*x_j - sum_{j>i} a_{ij}*x_j)`
   - Backward sweep: same formula traversing rows in reverse
   - One application = one forward sweep + one backward sweep

## 2D Poisson Equation Solver

Implement a solver for the 2D Poisson equation `-laplacian(u) = f` on a rectangular domain `[x0, x1] x [y0, y1]` with a uniform grid.

**Discretization:**
- Use the standard 5-point finite difference stencil: `(-u_{i-1,j} - u_{i,j-1} + 4*u_{i,j} - u_{i+1,j} - u_{i,j+1}) / h^2 = f_{i,j}`
- Grid spacing: `hx = (x1-x0)/(nx-1)`, `hy = (y1-y0)/(ny-1)`. When `hx != hy`, use the properly scaled stencil with `1/hx^2` and `1/hy^2` coefficients.
- Grid point `(i,j)` maps to linear index `i*ny + j` (row-major, i is the x-index, j is the y-index).

**Boundary conditions on each of the four sides (independently configurable):**
- **Dirichlet**: `u = g(x,y)` on the boundary. These rows get `a_{kk}=1, b_k=g` with all other entries zero.
- **Neumann**: `du/dn = q(x,y)` on the boundary. Use ghost-node elimination: the outward-normal derivative is approximated by a one-sided difference, and the ghost node is eliminated to modify the stencil and RHS for the boundary row.

Construct the sparse system (CSR format) and RHS automatically from the grid parameters and boundary conditions.

**Source term and boundary value specification:**
- The source term `f` is given as a text file with one value per grid point in row-major order (x varies slowest, then y). The file has a header line `nx ny` followed by `nx*ny` values.
- Boundary values are given as text files. Dirichlet boundary files have one value per boundary node. Neumann boundary files have one flux value per boundary node.

## CLI Interface

Extend the existing CLI with these new commands:

```
numsim sparse-solve --input <mtx_file> --rhs <rhs_file> \
    --solver <cg|gmres> --precond <none|jacobi|ilu0|ssor> \
    --tol <value> --maxiter <value> \
    [--restart <m>] [--ssor-omega <value>] \
    [--output <file>] [--history <file>]
```

```
numsim poisson --nx <int> --ny <int> \
    --x0 <float> --x1 <float> --y0 <float> --y1 <float> \
    --source <file> \
    --bc-left <dirichlet|neumann>:<file> \
    --bc-right <dirichlet|neumann>:<file> \
    --bc-bottom <dirichlet|neumann>:<file> \
    --bc-top <dirichlet|neumann>:<file> \
    --solver <cg|gmres> --precond <none|jacobi|ilu0|ssor> \
    --tol <value> --maxiter <value> \
    [--restart <m>] [--ssor-omega <value>] \
    [--output <file>] [--history <file>]
```

Both commands print to stdout:
```
converged: <yes|no>
iterations: <count>
residual: <final relative residual in scientific notation>
```
If `--output` is given, write the solution vector in Matrix Market array format.
If `--history` is given, write the convergence history with one relative residual per line. The first line must be the initial relative residual before any iteration is performed, and each subsequent line must be the relative residual after one completed solver iteration. For example, a solve that converges after one iteration writes two lines: the iteration-0 residual and the residual after iteration 1.

The `dense-solve` command must continue to work exactly as before.

## Build

The project must continue to build with a single `make` invocation producing the `numsim` binary. All new source files should integrate into the existing Makefile structure.
