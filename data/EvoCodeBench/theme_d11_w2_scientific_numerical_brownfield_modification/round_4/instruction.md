Two changes this round: a specification conflict on convergence history and a new eigenvalue estimation command.

## Convergence History Format Change (CONFLICT)

The convergence history file format specified in round 2 (tab-separated `<iteration>\t<true_relative_residual>`) is now replaced. The new format has **three** tab-separated columns per line:

```
<iteration>\t<true_relative_residual>\t<preconditioned_residual_norm>
```

The preconditioned residual norm at iteration `k` is `||M^{-1} r_k||` where `r_k = b - A*x_k` and `M^{-1}` is the preconditioner application. For the `none` preconditioner, this equals the unpreconditioned residual norm `||r_k||`.

The first line of the history file is still iteration `0`, containing the initial residuals before any solver iteration. Each subsequent line corresponds to one completed iteration.

This change applies to **all** commands that produce a history file (`sparse-solve`, `poisson`, `convdiff`). The `heat` command does not have a `--history` option.

## Eigenvalue Estimation Command (EXTENSION)

Add a `numsim eigenvalue` command that estimates extreme eigenvalues of a sparse matrix using iterative methods.

### Methods

**Power iteration** (`--method power`): Starting from a random vector `v_0` (seeded with `srand(42)`), iterate `v_{k+1} = A*v_k / ||A*v_k||` until `|lambda_k - lambda_{k-1}| / |lambda_k| < tol` or `maxiter` is reached. The eigenvalue estimate is `lambda_k = v_k^T A v_k`.

**Inverse iteration** (`--method inverse`): Estimate the smallest-magnitude eigenvalue by applying power iteration to `A^{-1}`. At each step, solve `A * w = v_k` using the configured sparse solver and preconditioner, then set `v_{k+1} = w / ||w||`. The eigenvalue estimate is `1 / (v_k^T w)` (i.e., the reciprocal of the Rayleigh quotient of `A^{-1}`). If the linear solve does not converge, report the eigenvalue as `nan`.

**Shifted inverse iteration** (`--method shifted-inverse --shift <sigma>`): Apply inverse iteration to `(A - sigma*I)` to find the eigenvalue nearest to `sigma`. The eigenvalue estimate is `sigma + 1/(v_k^T w)` where `(A - sigma*I) * w = v_k`.

### CLI

```
numsim eigenvalue --input <mtx_file> \
    --method <power|inverse|shifted-inverse> \
    [--shift <sigma>] \
    --tol <float> --maxiter <int> \
    --solver <cg|gmres> --precond <none|jacobi|ilu0|ssor> \
    [--restart <m>] [--ssor-omega <w>] \
    [--solver-tol <float>] [--solver-maxiter <int>]
```

- `--tol` and `--maxiter` control the eigenvalue iteration convergence.
- `--solver-tol` and `--solver-maxiter` control the inner linear solve (used by `inverse` and `shifted-inverse`). Default to `1e-12` and `1000`.
- `--ssor-omega` must be in `(0,2)` (same validation as other commands).

### Random initialization

Initialize `v_0` with `srand(42)` followed by `v_0[i] = (double)rand() / RAND_MAX` for `i = 0..n-1`, then normalize `v_0 = v_0 / ||v_0||`.

### Output

Print to stdout:
```
method: <power|inverse|shifted-inverse>
converged: <yes|no>
iterations: <count>
eigenvalue: <value in scientific notation>
```

If `--method shifted-inverse`, also print:
```
shift: <sigma in scientific notation>
```

### Eigenvector Output

The eigenvalue command supports an optional `--eigvec-output <file>` parameter. When specified, the converged (or best-estimate) eigenvector is written to the file in Matrix Market array format (same format as solver `--output`). The eigenvector is always normalized to unit 2-norm.

Additionally, stdout must always include an extra line after `eigenvalue:`, regardless of whether `--eigvec-output` is specified:
```
eigenvector_residual: <value in scientific notation>
```

The eigenvector residual is the relative backward error: `||A*v - lambda*v||_2 / (|lambda| * ||v||_2)` where `v` is the converged eigenvector and `lambda` is the estimated eigenvalue. If `|lambda|` is zero, report `inf`. For shifted inverse iteration, use the original matrix A (not A - sigma*I).

All existing commands must continue to work unchanged (except for the history format change).
