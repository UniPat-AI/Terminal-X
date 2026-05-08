#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "dense.h"
#include "vector.h"
#include "io.h"

static void usage(const char *prog)
{
    fprintf(stderr, "Usage:\n");
    fprintf(stderr, "  %s dense-solve <matrix_file> <rhs_file> [output_file]\n", prog);
    fprintf(stderr, "\nSolves Ax = b using dense LU decomposition.\n");
}

static int cmd_dense_solve(int argc, char **argv)
{
    if (argc < 2) {
        fprintf(stderr, "Error: dense-solve requires <matrix_file> <rhs_file>\n");
        return 1;
    }

    const char *mat_file = argv[0];
    const char *rhs_file = argv[1];
    const char *out_file = (argc >= 3) ? argv[2] : NULL;

    DenseMatrix *A = dm_read_text(mat_file);
    if (!A) {
        fprintf(stderr, "Error: cannot read matrix from '%s'\n", mat_file);
        return 1;
    }

    int n;
    double *b = vec_read_text(rhs_file, &n);
    if (!b) {
        fprintf(stderr, "Error: cannot read RHS from '%s'\n", rhs_file);
        dm_destroy(A);
        return 1;
    }

    if (A->rows != n || A->cols != n) {
        fprintf(stderr, "Error: dimension mismatch A(%d,%d) vs b(%d)\n",
                A->rows, A->cols, n);
        free(b);
        dm_destroy(A);
        return 1;
    }

    double *x = vec_create(n);
    if (!x) {
        fprintf(stderr, "Error: allocation failed\n");
        free(b);
        dm_destroy(A);
        return 1;
    }

    int rc = dm_solve(A, b, x);
    if (rc != 0) {
        fprintf(stderr, "Error: solver failed (singular or ill-conditioned)\n");
        free(x);
        free(b);
        dm_destroy(A);
        return 1;
    }

    if (out_file) {
        vec_write_text(x, n, out_file);
        printf("Solution written to %s\n", out_file);
    } else {
        printf("Solution:\n");
        vec_print(x, n, stdout);
    }

    /* Compute residual norm */
    double *r = vec_create(n);
    dm_matvec(A, x, r);
    vec_axpy(-1.0, b, r, n);
    printf("Residual norm: %.6e\n", vec_norm2(r, n));

    free(r);
    free(x);
    free(b);
    dm_destroy(A);
    return 0;
}

int main(int argc, char **argv)
{
    if (argc < 2) {
        usage(argv[0]);
        return 1;
    }

    const char *cmd = argv[1];

    if (strcmp(cmd, "dense-solve") == 0) {
        return cmd_dense_solve(argc - 2, argv + 2);
    } else if (strcmp(cmd, "--help") == 0 || strcmp(cmd, "-h") == 0) {
        usage(argv[0]);
        return 0;
    } else {
        fprintf(stderr, "Error: unknown command '%s'\n", cmd);
        usage(argv[0]);
        return 1;
    }
}
