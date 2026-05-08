Two changes this round: a specification conflict on convergence history format and a new condition number estimation command.

## Convergence History Format Change (CONFLICT)

The 3-column convergence history format specified in round 4 is replaced with a **4-column** format:

```
<iteration>\t<true_relative_residual>\t<preconditioned_residual_norm>\t<convergence_rate>
```

The convergence rate at iteration `k` is defined as:
- For `k = 0`: the value `nan` (not applicable)
- For `k >= 1`: `true_relative_residual_k / true_relative_residual_{k-1}`

This change applies to **all** commands that produce a history file (`sparse-solve`, `poisson`, `convdiff`). The `heat` command does not have a `--history` option.

## Condition Number Estimation Command (EXTENSION)

Add a `numsim condition` command that estimates the condition number of a sparse matrix using iterative eigenvalue estimation.

The `matvec` command added in round 6 must continue to interpret Matrix Market files declared as `symmetric` as full symmetric matrices: each stored off-diagonal entry contributes to both `(i,j)` and `(j,i)` in the product.

### Method

The condition number is estimated as `kappa = |lambda_max| / |lambda_min|` where:
- `lambda_max` is estimated using power iteration (same algorithm as `eigenvalue --method power`)
- `lambda_min` is estimated using inverse iteration (same algorithm as `eigenvalue --method inverse`)

Both use the same random initialization: `srand(42)` followed by `v[i] = (double)rand() / RAND_MAX` for `i = 0..n-1`, then normalize. The **same** initial vector is used for both power and inverse iteration (i.e., call `srand(42)` and generate the random vector once, then copy it for both iterations).

If inverse iteration does not converge (inner linear solve fails), report condition number as `inf`.

### CLI

```
numsim condition --input <mtx_file> \
    --tol <float> --maxiter <int> \
    --solver <cg|gmres> --precond <none|jacobi|ilu0|ssor> \
    [--restart <m>] [--ssor-omega <w>] \
    [--solver-tol <float>] [--solver-maxiter <int>]
```

- `--tol` and `--maxiter` control the eigenvalue iteration convergence (both power and inverse)
- `--solver-tol` and `--solver-maxiter` control the inner linear solve for inverse iteration. Defaults: `1e-12` and `1000`.
- `--ssor-omega` must be in `(0,2)` (same validation as other commands).

### Output

Print to stdout:
```
lambda_max: <value in scientific notation>
lambda_min: <value in scientific notation>
condition_number: <value in scientific notation>
power_iterations: <count>
inverse_iterations: <count>
power_converged: <yes|no>
inverse_converged: <yes|no>
```

If either eigenvalue iteration did not converge, still report the best estimate available. If inverse iteration failed entirely, report `lambda_min: nan` and `condition_number: inf`.

All existing commands must continue to work unchanged (except for the history format change).
