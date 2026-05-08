#ifndef IO_H
#define IO_H

#include "dense.h"

/*
 * Read dense matrix from text file.
 * Format:
 *   rows cols
 *   a00 a01 a02 ...
 *   a10 a11 a12 ...
 *   ...
 * Returns NULL on error.
 */
DenseMatrix *dm_read_text(const char *filename);

/*
 * Write dense matrix to text file.
 * Returns 0 on success, -1 on error.
 */
int dm_write_text(const DenseMatrix *m, const char *filename);

/*
 * Read vector from text file.
 * Format:
 *   n
 *   v0
 *   v1
 *   ...
 * Sets *n_out to the dimension. Returns NULL on error.
 */
double *vec_read_text(const char *filename, int *n_out);

/*
 * Write vector to text file.
 * Returns 0 on success, -1 on error.
 */
int vec_write_text(const double *x, int n, const char *filename);

#endif /* IO_H */
