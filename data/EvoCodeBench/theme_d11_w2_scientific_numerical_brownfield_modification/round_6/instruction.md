Two changes this round: a correction to residual norm computation and a new matrix-vector product command.

## Residual Norm Change (CORRECTION)

The residual norms reported by all iterative solvers (`sparse-solve`, `poisson`, `convdiff`, `heat`) change from the 2-norm to the infinity norm (maximum absolute value).

Specifically:
- `residual:` output line changes from `||b - A*x||_2 / ||b||_2` to `||b - A*x||_inf / ||b||_inf`
- `true_residual:` output line changes from `||b - A*x||_2` to `||b - A*x||_inf`
- Convergence is still checked using the **2-norm** internally (no change to convergence behavior), but the **reported** residual values use the infinity norm
- History file columns are unchanged (they still record 2-norm-based values)

The infinity norm of a vector `v` is `max_i |v_i|`.

This affects the stdout output of: `sparse-solve`, `poisson`, `convdiff`, and `heat` (the `max_residual` field in heat output also changes to infinity norm).

## Matrix-Vector Product Command (EXTENSION)

Add a `numsim matvec` command that computes a sparse matrix-vector product and writes the result.

### CLI

```
numsim matvec --input <mtx_file> --vec <vec_file> [--transpose] --output <file>
```

- `--input`: Sparse matrix in Matrix Market coordinate format. If the Matrix Market header declares `symmetric`, off-diagonal stored entries are interpreted as entries in both directions when computing the product.
- `--vec`: Input vector in Matrix Market array format
- `--transpose`: If present, compute `y = A^T * x` instead of `y = A * x`
- `--output`: Output vector in Matrix Market array format

### Dimension checks

- Without `--transpose`: vector length must equal number of columns; output has length equal to number of rows
- With `--transpose`: vector length must equal number of rows; output has length equal to number of columns

If dimensions don't match, print `error: dimension mismatch` to stderr and exit with code 1.

### Output

Print to stdout:
```
operation: <matvec|matvec_transpose>
rows: <n>
cols: <m>
result_norm: <||y||_2 in scientific notation>
```

Write the result vector to `--output` in Matrix Market array format.

All existing commands must continue to work unchanged (except for the residual norm reporting change).
