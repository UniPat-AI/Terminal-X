Add a `numsim matinfo` command that reads a sparse matrix in Matrix Market format and prints analysis of its properties. All existing commands must continue to work unchanged.

## CLI

```
numsim matinfo --input <mtx_file>
```

## Output

Print to stdout, one property per line:

```
rows: <n>
cols: <m>
nnz: <count>
symmetric: <yes|no>
bandwidth: <b>
frobenius_norm: <value in scientific notation>
diagonal_dominance: <strict|weak|none>
max_abs_value: <value in scientific notation>
min_abs_nonzero: <value in scientific notation>
```

### Property definitions

**nnz**: The number of stored nonzero entries in the full matrix. For a Matrix Market file declared as `symmetric`, each off-diagonal entry `(i,j,v)` represents two entries `(i,j,v)` and `(j,i,v)` in the full matrix; diagonal entries count once. Report the full-matrix nnz.

**symmetric**: `yes` if the matrix is square and for every entry `(i, j, v)` there exists an entry `(j, i, v')` with `|v - v'| < 1e-12 * max(|v|, |v'|, 1e-30)`. A Matrix Market file declared as `symmetric` is automatically symmetric. For `general` format, check explicitly. Rectangular matrices are not symmetric.

**bandwidth**: The maximum `|i - j|` over all nonzero entries `a_{i,j}`. For a diagonal matrix the bandwidth is 0.

**frobenius_norm**: `sqrt(sum of a_{i,j}^2)` over all entries of the full matrix. For symmetric matrices, off-diagonal entries appear twice in the sum.

**diagonal_dominance**:
- `strict` if `|a_{i,i}| > sum_{j != i} |a_{i,j}|` for every row `i`
- `weak` if `|a_{i,i}| >= sum_{j != i} |a_{i,j}|` for every row `i` (but not strict)
- `none` otherwise

For rows with no diagonal entry, treat `a_{i,i} = 0`.

**max_abs_value**: Maximum `|a_{i,j}|` over all entries.

**min_abs_nonzero**: Minimum `|a_{i,j}|` over all nonzero entries.

### Error handling

If the input file cannot be read, print `error: cannot read matrix file` to stderr and exit with code 1.
