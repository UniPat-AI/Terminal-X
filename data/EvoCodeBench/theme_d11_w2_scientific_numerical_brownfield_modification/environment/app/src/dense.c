#include "dense.h"
#include <stdlib.h>
#include <string.h>
#include <math.h>

DenseMatrix *dm_create(int rows, int cols)
{
    if (rows <= 0 || cols <= 0) return NULL;
    DenseMatrix *m = malloc(sizeof(DenseMatrix));
    if (!m) return NULL;
    m->rows = rows;
    m->cols = cols;
    m->data = calloc((size_t)rows * cols, sizeof(double));
    if (!m->data) { free(m); return NULL; }
    return m;
}

void dm_destroy(DenseMatrix *m)
{
    if (!m) return;
    free(m->data);
    free(m);
}

double dm_get(const DenseMatrix *m, int i, int j)
{
    return m->data[i * m->cols + j];
}

void dm_set(DenseMatrix *m, int i, int j, double val)
{
    m->data[i * m->cols + j] = val;
}

void dm_matvec(const DenseMatrix *A, const double *x, double *y)
{
    int i, j;
    for (i = 0; i < A->rows; i++) {
        double s = 0.0;
        for (j = 0; j < A->cols; j++)
            s += A->data[i * A->cols + j] * x[j];
        y[i] = s;
    }
}

int dm_solve(const DenseMatrix *A, const double *b, double *x)
{
    int n = A->rows;
    if (n != A->cols) return -1;

    /* Make a working copy of [A | b] */
    double *aug = malloc(sizeof(double) * n * (n + 1));
    if (!aug) return -1;

    int i, j, k;
    for (i = 0; i < n; i++) {
        for (j = 0; j < n; j++)
            aug[i * (n + 1) + j] = A->data[i * n + j];
        aug[i * (n + 1) + n] = b[i];
    }

    /* Forward elimination with partial pivoting */
    for (k = 0; k < n; k++) {
        /* Find pivot */
        int pivot = k;
        double pval = fabs(aug[k * (n + 1) + k]);
        for (i = k + 1; i < n; i++) {
            double v = fabs(aug[i * (n + 1) + k]);
            if (v > pval) { pval = v; pivot = i; }
        }
        if (pval < 1e-15) { free(aug); return -1; }

        /* Swap rows */
        if (pivot != k) {
            for (j = k; j <= n; j++) {
                double tmp = aug[k * (n + 1) + j];
                aug[k * (n + 1) + j] = aug[pivot * (n + 1) + j];
                aug[pivot * (n + 1) + j] = tmp;
            }
        }

        /* Eliminate below */
        for (i = k + 1; i < n; i++) {
            double factor = aug[i * (n + 1) + k] / aug[k * (n + 1) + k];
            for (j = k; j <= n; j++)
                aug[i * (n + 1) + j] -= factor * aug[k * (n + 1) + j];
        }
    }

    /* Back substitution */
    for (i = n - 1; i >= 0; i--) {
        x[i] = aug[i * (n + 1) + n];
        for (j = i + 1; j < n; j++)
            x[i] -= aug[i * (n + 1) + j] * x[j];
        x[i] /= aug[i * (n + 1) + i];
    }

    free(aug);
    return 0;
}

void dm_print(const DenseMatrix *m, FILE *out)
{
    int i, j;
    fprintf(out, "%d %d\n", m->rows, m->cols);
    for (i = 0; i < m->rows; i++) {
        for (j = 0; j < m->cols; j++) {
            if (j > 0) fprintf(out, " ");
            fprintf(out, "%.15g", m->data[i * m->cols + j]);
        }
        fprintf(out, "\n");
    }
}
