#include "vector.h"
#include <stdlib.h>
#include <string.h>
#include <math.h>

double *vec_create(int n)
{
    if (n <= 0) return NULL;
    return calloc(n, sizeof(double));
}

void vec_copy(const double *src, double *dst, int n)
{
    memcpy(dst, src, (size_t)n * sizeof(double));
}

void vec_zero(double *x, int n)
{
    memset(x, 0, (size_t)n * sizeof(double));
}

void vec_scale(double a, double *x, int n)
{
    int i;
    for (i = 0; i < n; i++) x[i] *= a;
}

void vec_axpy(double a, const double *x, double *y, int n)
{
    int i;
    for (i = 0; i < n; i++) y[i] += a * x[i];
}

double vec_dot(const double *x, const double *y, int n)
{
    double s = 0.0;
    int i;
    for (i = 0; i < n; i++) s += x[i] * y[i];
    return s;
}

double vec_norm2(const double *x, int n)
{
    return sqrt(vec_dot(x, x, n));
}

void vec_print(const double *x, int n, FILE *out)
{
    int i;
    for (i = 0; i < n; i++)
        fprintf(out, "%.15g\n", x[i]);
}
