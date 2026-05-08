Implement a sparse matrix iterative solver toolkit in C called `nlsolve`. The tool reads a linear system Ax = b from files and solves it using iterative methods, outputting the solution vector and convergence statistics. It also supports matrix analysis and bandwidth-reducing reordering.

## Matrix Format

Use the Matrix Market coordinate format (.mtx). The format is:

```
%%MatrixMarket matrix coordinate real symmetric
% optional comment lines
ROWS COLS NNZ
row col value
row col value
...
```

For symmetric matrices, only the lower triangle (including diagonal) is stored. The tool must expand symmetric storage internally. Row and column indices are 1-based in the file. Also support `general` symmetry (all entries explicitly listed).

## Vector Format

Plain text, one value per line:
```
N
value1
value2
...
```

The first line is the dimension, followed by N floating-point values.

## Solvers

Support two iterative solvers:

1. **Conjugate Gradient (CG)** - for symmetric positive definite (SPD) systems, with residual-based convergence: stop when `||r_k||_2 / ||b||_2 < tol`.

2. **BiCGSTAB** - for general non-symmetric systems, with the same relative residual convergence criterion.

## Preconditioners

Implement three preconditioners:

1. **Jacobi** - diagonal scaling: M = diag(A)
2. **SSOR** - Symmetric Successive Over-Relaxation with omega=1.2.
3. **IC(0)** - Incomplete Cholesky preconditioning with zero fill-in, using the lower-triangular sparsity pattern of A. Only valid for SPD matrices used with CG.

## Matrix Reordering

When `--reorder rcm` is specified, apply Reverse Cuthill-McKee (RCM) reordering before solving. The matrix graph should be ordered deterministically by node degree and original node index, then rows and columns of A and entries of b should be permuted consistently. The reported solution must always be converted back to the original variable ordering before output.

## Matrix Analysis

When `--analyze` is specified instead of `--solver`, print analysis to stdout:

```
dimension: <N>
nonzeros: <NNZ>
symmetric: <yes|no>
bandwidth: <B>
profile: <P>
diag_dominant: <strict|weak|no>
```

Where:
- **bandwidth** B = max over all non-zero a_{ij} of |i - j|
- **profile** P = sum over all rows i of (i - min column index in row i). Only count rows that have at least one off-diagonal entry; rows with only a diagonal entry contribute 0.
- **diag_dominant**: "strict" if |a_{ii}| > sum of |a_{ij}| for all j != i, for every row; "weak" if |a_{ii}| >= sum for every row (but not all strict); "no" otherwise.

## Matrix Generator

Include a built-in 2D Laplacian matrix generator. For an n*n grid, produce the standard 5-point stencil matrix of dimension n^2 * n^2. The diagonal is 4.0, and off-diagonals are -1.0 for adjacent grid points (both within-row and between-row connections). Write the generated matrix as Matrix Market `real symmetric` coordinate data using lower-triangle storage.

Also include a 3D Laplacian generator for an n*n*n grid, producing the standard 7-point stencil matrix of dimension n^3 * n^3. The diagonal is 6.0, and off-diagonals are -1.0 for the 6 neighbors (x+1, x-1, y+1, y-1, z+1, z-1). Write the generated matrix as Matrix Market `real symmetric` coordinate data using lower-triangle storage.

## Command-Line Interface

```
nlsolve --input <matrix.mtx> --rhs <rhs.vec> --solver <cg|bicgstab> \
        --precond <none|jacobi|ssor|ic0> --tol <tolerance> --maxiter <max_iterations> \
        [--reorder rcm] [--history]

nlsolve --input <matrix.mtx> --analyze

nlsolve --generate-laplacian <n> --output <matrix.mtx>

nlsolve --generate-laplacian3d <n> --output <matrix.mtx>

nlsolve --generate-rhs <N> --output <rhs.vec>
```

The `--generate-rhs` command produces a vector of dimension N where the i-th value (for i = 1, 2, ..., N) is sin(i * pi / (N+1)).

The `--history` flag causes the solver to print one line per iteration before the solution output: `iter <k>: residual = <value>` using `%.6e` format for the residual. Iteration numbering starts at 1.

## Output Format

For solve mode, print to stdout:
```
solver: <cg|bicgstab>
preconditioner: <none|jacobi|ssor|ic0>
dimension: <N>
reordering: <none|rcm>
iterations: <k>
residual_norm: <final ||r||_2 / ||b||_2>
converged: <yes|no>
solution:
x[0] = <value>
x[1] = <value>
...
x[N-1] = <value>
```

All floating-point values in the output use `%.6e` format (6 decimal places, scientific notation).

For generate modes, write the file and print nothing to stdout.

## Build

The project must compile with `make` producing the `nlsolve` binary. A simple Makefile with `gcc -O2 -lm` is sufficient.

## Defaults

- `--tol` defaults to `1e-6`
- `--maxiter` defaults to `10000`
- `--precond` defaults to `none`
- `--reorder` defaults to `none` (no reordering)
