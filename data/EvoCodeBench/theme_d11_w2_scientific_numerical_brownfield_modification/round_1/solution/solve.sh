#!/bin/bash
set -e
cd /app

########################################
# 1. Create include/sparse.h
########################################
cat > include/sparse.h << 'EOF'
#ifndef SPARSE_H
#define SPARSE_H

#include <stdio.h>

typedef struct {
    int rows, cols, nnz;
    double *values;
    int *col_indices;
    int *row_ptr;
} CSRMatrix;

typedef struct {
    int rows, cols, nnz;
    double *values;
    int *row;
    int *col;
} COOMatrix;

CSRMatrix *csr_create(int rows, int cols, int nnz);
void       csr_destroy(CSRMatrix *m);
COOMatrix *coo_create(int rows, int cols, int nnz);
void       coo_destroy(COOMatrix *m);

CSRMatrix *coo_to_csr(const COOMatrix *coo);
COOMatrix *csr_to_coo(const CSRMatrix *csr);

void       csr_spmv(const CSRMatrix *A, const double *x, double *y);
CSRMatrix *csr_transpose(const CSRMatrix *A);
int        csr_is_symmetric(const CSRMatrix *A, double tol);
int        csr_get_diagonal(const CSRMatrix *A, double *diag);
int        csr_find_entry(const CSRMatrix *A, int row, int col);

#endif
EOF

########################################
# 2. Create src/sparse.c
########################################
cat > src/sparse.c << 'EOF'
#include "sparse.h"
#include <stdlib.h>
#include <string.h>
#include <math.h>

CSRMatrix *csr_create(int rows, int cols, int nnz)
{
    CSRMatrix *m = malloc(sizeof(CSRMatrix));
    if (!m) return NULL;
    m->rows = rows; m->cols = cols; m->nnz = nnz;
    m->values = calloc(nnz > 0 ? nnz : 1, sizeof(double));
    m->col_indices = calloc(nnz > 0 ? nnz : 1, sizeof(int));
    m->row_ptr = calloc(rows + 1, sizeof(int));
    if (!m->values || !m->col_indices || !m->row_ptr) {
        csr_destroy(m); return NULL;
    }
    return m;
}

void csr_destroy(CSRMatrix *m)
{
    if (!m) return;
    free(m->values); free(m->col_indices); free(m->row_ptr); free(m);
}

COOMatrix *coo_create(int rows, int cols, int nnz)
{
    COOMatrix *m = malloc(sizeof(COOMatrix));
    if (!m) return NULL;
    m->rows = rows; m->cols = cols; m->nnz = nnz;
    m->values = calloc(nnz > 0 ? nnz : 1, sizeof(double));
    m->row = calloc(nnz > 0 ? nnz : 1, sizeof(int));
    m->col = calloc(nnz > 0 ? nnz : 1, sizeof(int));
    if (!m->values || !m->row || !m->col) {
        coo_destroy(m); return NULL;
    }
    return m;
}

void coo_destroy(COOMatrix *m)
{
    if (!m) return;
    free(m->values); free(m->row); free(m->col); free(m);
}

CSRMatrix *coo_to_csr(const COOMatrix *coo)
{
    CSRMatrix *csr = csr_create(coo->rows, coo->cols, coo->nnz);
    if (!csr) return NULL;

    memset(csr->row_ptr, 0, (coo->rows + 1) * sizeof(int));
    for (int k = 0; k < coo->nnz; k++)
        csr->row_ptr[coo->row[k] + 1]++;
    for (int i = 0; i < coo->rows; i++)
        csr->row_ptr[i + 1] += csr->row_ptr[i];

    int *pos = calloc(coo->rows, sizeof(int));
    for (int k = 0; k < coo->nnz; k++) {
        int r = coo->row[k];
        int idx = csr->row_ptr[r] + pos[r];
        csr->values[idx] = coo->values[k];
        csr->col_indices[idx] = coo->col[k];
        pos[r]++;
    }
    free(pos);

    for (int i = 0; i < csr->rows; i++) {
        int s = csr->row_ptr[i], e = csr->row_ptr[i + 1];
        for (int j = s + 1; j < e; j++) {
            double val = csr->values[j];
            int col = csr->col_indices[j];
            int t = j - 1;
            while (t >= s && csr->col_indices[t] > col) {
                csr->values[t + 1] = csr->values[t];
                csr->col_indices[t + 1] = csr->col_indices[t];
                t--;
            }
            csr->values[t + 1] = val;
            csr->col_indices[t + 1] = col;
        }
    }
    return csr;
}

COOMatrix *csr_to_coo(const CSRMatrix *csr)
{
    COOMatrix *coo = coo_create(csr->rows, csr->cols, csr->nnz);
    if (!coo) return NULL;
    int k = 0;
    for (int i = 0; i < csr->rows; i++)
        for (int j = csr->row_ptr[i]; j < csr->row_ptr[i + 1]; j++) {
            coo->row[k] = i;
            coo->col[k] = csr->col_indices[j];
            coo->values[k] = csr->values[j];
            k++;
        }
    return coo;
}

void csr_spmv(const CSRMatrix *A, const double *x, double *y)
{
    for (int i = 0; i < A->rows; i++) {
        double s = 0.0;
        for (int j = A->row_ptr[i]; j < A->row_ptr[i + 1]; j++)
            s += A->values[j] * x[A->col_indices[j]];
        y[i] = s;
    }
}

CSRMatrix *csr_transpose(const CSRMatrix *A)
{
    CSRMatrix *AT = csr_create(A->cols, A->rows, A->nnz);
    if (!AT) return NULL;

    memset(AT->row_ptr, 0, (A->cols + 1) * sizeof(int));
    for (int k = 0; k < A->nnz; k++)
        AT->row_ptr[A->col_indices[k] + 1]++;
    for (int i = 0; i < A->cols; i++)
        AT->row_ptr[i + 1] += AT->row_ptr[i];

    int *pos = calloc(A->cols, sizeof(int));
    for (int i = 0; i < A->rows; i++)
        for (int j = A->row_ptr[i]; j < A->row_ptr[i + 1]; j++) {
            int c = A->col_indices[j];
            int idx = AT->row_ptr[c] + pos[c];
            AT->values[idx] = A->values[j];
            AT->col_indices[idx] = i;
            pos[c]++;
        }
    free(pos);

    for (int i = 0; i < AT->rows; i++) {
        int s = AT->row_ptr[i], e = AT->row_ptr[i + 1];
        for (int j = s + 1; j < e; j++) {
            double val = AT->values[j];
            int col = AT->col_indices[j];
            int t = j - 1;
            while (t >= s && AT->col_indices[t] > col) {
                AT->values[t + 1] = AT->values[t];
                AT->col_indices[t + 1] = AT->col_indices[t];
                t--;
            }
            AT->values[t + 1] = val;
            AT->col_indices[t + 1] = col;
        }
    }
    return AT;
}

int csr_is_symmetric(const CSRMatrix *A, double tol)
{
    if (A->rows != A->cols) return 0;
    for (int i = 0; i < A->rows; i++)
        for (int p = A->row_ptr[i]; p < A->row_ptr[i + 1]; p++) {
            int c = A->col_indices[p];
            double val = A->values[p];
            int found = 0;
            for (int q = A->row_ptr[c]; q < A->row_ptr[c + 1]; q++)
                if (A->col_indices[q] == i) { found = 1; if (fabs(val - A->values[q]) > tol) return 0; break; }
            if (!found && fabs(val) > tol) return 0;
        }
    return 1;
}

int csr_get_diagonal(const CSRMatrix *A, double *diag)
{
    int n = A->rows < A->cols ? A->rows : A->cols;
    for (int i = 0; i < n; i++) {
        diag[i] = 0.0;
        for (int j = A->row_ptr[i]; j < A->row_ptr[i + 1]; j++)
            if (A->col_indices[j] == i) { diag[i] = A->values[j]; break; }
    }
    return 0;
}

int csr_find_entry(const CSRMatrix *A, int row, int col)
{
    int lo = A->row_ptr[row], hi = A->row_ptr[row + 1] - 1;
    while (lo <= hi) {
        int mid = (lo + hi) / 2;
        if (A->col_indices[mid] == col) return mid;
        if (A->col_indices[mid] < col) lo = mid + 1;
        else hi = mid - 1;
    }
    return -1;
}
EOF

########################################
# 3. Create include/mmio.h
########################################
cat > include/mmio.h << 'EOF'
#ifndef MMIO_H
#define MMIO_H

#include "sparse.h"

COOMatrix *mtx_read_sparse(const char *filename, int *is_symmetric);
int        mtx_write_sparse(const CSRMatrix *m, const char *filename);
double    *mtx_read_vector(const char *filename, int *n);
int        mtx_write_vector(const double *x, int n, const char *filename);

#endif
EOF

########################################
# 4. Create src/mmio.c
########################################
cat > src/mmio.c << 'EOF'
#include "mmio.h"
#include <stdlib.h>
#include <string.h>

COOMatrix *mtx_read_sparse(const char *filename, int *is_symmetric)
{
    FILE *fp = fopen(filename, "r");
    if (!fp) return NULL;

    char line[1024];
    if (!fgets(line, sizeof(line), fp)) { fclose(fp); return NULL; }

    int sym = (strstr(line, "symmetric") != NULL) ? 1 : 0;
    if (is_symmetric) *is_symmetric = sym;

    while (fgets(line, sizeof(line), fp))
        if (line[0] != '%') break;

    int rows, cols, nnz_file;
    if (sscanf(line, "%d %d %d", &rows, &cols, &nnz_file) != 3) {
        fclose(fp); return NULL;
    }

    int max_nnz = sym ? 2 * nnz_file : nnz_file;
    COOMatrix *coo = coo_create(rows, cols, max_nnz);
    if (!coo) { fclose(fp); return NULL; }

    int actual = 0;
    for (int k = 0; k < nnz_file; k++) {
        int i, j; double val;
        if (fscanf(fp, "%d %d %lf", &i, &j, &val) != 3) {
            coo_destroy(coo); fclose(fp); return NULL;
        }
        i--; j--;
        coo->row[actual] = i; coo->col[actual] = j; coo->values[actual] = val; actual++;
        if (sym && i != j) {
            coo->row[actual] = j; coo->col[actual] = i; coo->values[actual] = val; actual++;
        }
    }
    coo->nnz = actual;
    fclose(fp);
    return coo;
}

int mtx_write_sparse(const CSRMatrix *m, const char *filename)
{
    FILE *fp = fopen(filename, "w");
    if (!fp) return -1;
    fprintf(fp, "%%%%MatrixMarket matrix coordinate real general\n");
    fprintf(fp, "%d %d %d\n", m->rows, m->cols, m->nnz);
    for (int i = 0; i < m->rows; i++)
        for (int j = m->row_ptr[i]; j < m->row_ptr[i + 1]; j++)
            fprintf(fp, "%d %d %.15g\n", i + 1, m->col_indices[j] + 1, m->values[j]);
    fclose(fp);
    return 0;
}

double *mtx_read_vector(const char *filename, int *n)
{
    FILE *fp = fopen(filename, "r");
    if (!fp) return NULL;

    char line[1024];
    if (!fgets(line, sizeof(line), fp)) { fclose(fp); return NULL; }

    while (fgets(line, sizeof(line), fp))
        if (line[0] != '%') break;

    int rows, cols;
    if (sscanf(line, "%d %d", &rows, &cols) != 2) { fclose(fp); return NULL; }
    if (cols != 1) { fclose(fp); return NULL; }

    double *x = calloc(rows, sizeof(double));
    if (!x) { fclose(fp); return NULL; }
    for (int i = 0; i < rows; i++)
        if (fscanf(fp, "%lf", &x[i]) != 1) { free(x); fclose(fp); return NULL; }

    *n = rows;
    fclose(fp);
    return x;
}

int mtx_write_vector(const double *x, int n, const char *filename)
{
    FILE *fp = fopen(filename, "w");
    if (!fp) return -1;
    fprintf(fp, "%%%%MatrixMarket matrix array real general\n");
    fprintf(fp, "%d 1\n", n);
    for (int i = 0; i < n; i++)
        fprintf(fp, "%.15g\n", x[i]);
    fclose(fp);
    return 0;
}
EOF

########################################
# 5. Create include/solver.h
########################################
cat > include/solver.h << 'EOF'
#ifndef SOLVER_H
#define SOLVER_H

#include "sparse.h"

typedef struct {
    double *solution;
    double final_residual;
    int    iterations;
    double *history;
    int    history_len;
    int    converged;
} SolverResult;

void solver_result_free(SolverResult *r);

typedef struct Preconditioner {
    void *data;
    void (*apply)(const struct Preconditioner *p, const double *r, double *z, int n);
    void (*destroy)(struct Preconditioner *p);
} Preconditioner;

Preconditioner *precond_none_create(int n);
Preconditioner *precond_jacobi_create(const CSRMatrix *A);
Preconditioner *precond_ilu0_create(const CSRMatrix *A);
Preconditioner *precond_ssor_create(const CSRMatrix *A, double omega);

SolverResult *cg_solve(const CSRMatrix *A, const double *b, const double *x0,
                       double tol, int maxiter, Preconditioner *P);
SolverResult *gmres_solve(const CSRMatrix *A, const double *b, const double *x0,
                          double tol, int maxiter, int restart, Preconditioner *P);

#endif
EOF

########################################
# 6. Create src/solver.c
########################################
cat > src/solver.c << 'EOF'
#include "solver.h"
#include "vector.h"
#include <stdlib.h>
#include <string.h>
#include <math.h>

void solver_result_free(SolverResult *r)
{
    if (!r) return;
    free(r->solution);
    free(r->history);
    free(r);
}

/* --- No preconditioner --- */
static void none_apply(const Preconditioner *p, const double *r, double *z, int n)
{
    (void)p;
    memcpy(z, r, n * sizeof(double));
}
static void none_destroy(Preconditioner *p) { free(p); }

Preconditioner *precond_none_create(int n)
{
    (void)n;
    Preconditioner *p = calloc(1, sizeof(Preconditioner));
    p->apply = none_apply;
    p->destroy = none_destroy;
    return p;
}

/* --- Jacobi --- */
typedef struct { double *dinv; } JacobiData;

static void jacobi_apply(const Preconditioner *p, const double *r, double *z, int n)
{
    JacobiData *d = (JacobiData *)p->data;
    for (int i = 0; i < n; i++) z[i] = r[i] * d->dinv[i];
}
static void jacobi_destroy(Preconditioner *p)
{
    JacobiData *d = (JacobiData *)p->data;
    free(d->dinv); free(d); free(p);
}

Preconditioner *precond_jacobi_create(const CSRMatrix *A)
{
    int n = A->rows;
    JacobiData *d = malloc(sizeof(JacobiData));
    d->dinv = malloc(n * sizeof(double));
    double *diag = malloc(n * sizeof(double));
    csr_get_diagonal(A, diag);
    for (int i = 0; i < n; i++)
        d->dinv[i] = (fabs(diag[i]) > 1e-30) ? 1.0 / diag[i] : 1.0;
    free(diag);

    Preconditioner *p = calloc(1, sizeof(Preconditioner));
    p->data = d; p->apply = jacobi_apply; p->destroy = jacobi_destroy;
    return p;
}

/* --- ILU(0) --- */
typedef struct {
    int n;
    double *lu_val;
    int *col_idx;
    int *row_ptr;
    int *diag_pos;
} ILU0Data;

static void ilu0_apply(const Preconditioner *p, const double *r, double *z, int n)
{
    ILU0Data *d = (ILU0Data *)p->data;
    memcpy(z, r, n * sizeof(double));

    /* Forward solve: L*y = r (L has unit diagonal) */
    for (int i = 0; i < n; i++)
        for (int p2 = d->row_ptr[i]; p2 < d->diag_pos[i]; p2++)
            z[i] -= d->lu_val[p2] * z[d->col_idx[p2]];

    /* Backward solve: U*x = y */
    for (int i = n - 1; i >= 0; i--) {
        for (int p2 = d->diag_pos[i] + 1; p2 < d->row_ptr[i + 1]; p2++)
            z[i] -= d->lu_val[p2] * z[d->col_idx[p2]];
        z[i] /= d->lu_val[d->diag_pos[i]];
    }
}
static void ilu0_destroy(Preconditioner *p)
{
    ILU0Data *d = (ILU0Data *)p->data;
    free(d->lu_val); free(d->col_idx); free(d->row_ptr); free(d->diag_pos); free(d); free(p);
}

Preconditioner *precond_ilu0_create(const CSRMatrix *A)
{
    int n = A->rows, nnz = A->nnz;
    ILU0Data *d = malloc(sizeof(ILU0Data));
    d->n = n;
    d->lu_val = malloc(nnz * sizeof(double));
    d->col_idx = malloc(nnz * sizeof(int));
    d->row_ptr = malloc((n + 1) * sizeof(int));
    d->diag_pos = malloc(n * sizeof(int));
    memcpy(d->lu_val, A->values, nnz * sizeof(double));
    memcpy(d->col_idx, A->col_indices, nnz * sizeof(int));
    memcpy(d->row_ptr, A->row_ptr, (n + 1) * sizeof(int));

    /* Find diagonal positions */
    for (int i = 0; i < n; i++) {
        d->diag_pos[i] = -1;
        for (int p2 = d->row_ptr[i]; p2 < d->row_ptr[i + 1]; p2++)
            if (d->col_idx[p2] == i) { d->diag_pos[i] = p2; break; }
    }

    /* IKJ factorization */
    for (int i = 1; i < n; i++) {
        for (int pk = d->row_ptr[i]; pk < d->diag_pos[i]; pk++) {
            int k = d->col_idx[pk];
            if (fabs(d->lu_val[d->diag_pos[k]]) < 1e-30) continue;
            d->lu_val[pk] /= d->lu_val[d->diag_pos[k]];
            double lik = d->lu_val[pk];
            for (int pj = d->diag_pos[k] + 1; pj < d->row_ptr[k + 1]; pj++) {
                int j2 = d->col_idx[pj];
                /* find (i, j2) in row i */
                for (int pi = d->row_ptr[i]; pi < d->row_ptr[i + 1]; pi++)
                    if (d->col_idx[pi] == j2) { d->lu_val[pi] -= lik * d->lu_val[pj]; break; }
            }
        }
    }

    Preconditioner *p = calloc(1, sizeof(Preconditioner));
    p->data = d; p->apply = ilu0_apply; p->destroy = ilu0_destroy;
    return p;
}

/* --- SSOR --- */
typedef struct {
    const CSRMatrix *A;
    double omega;
    double *diag;
} SSORData;

static void ssor_apply(const Preconditioner *p, const double *r, double *z, int n)
{
    SSORData *d = (SSORData *)p->data;
    const CSRMatrix *A = d->A;
    double omega = d->omega;

    memset(z, 0, n * sizeof(double));

    /* Forward sweep */
    for (int i = 0; i < n; i++) {
        double s = r[i];
        for (int p2 = A->row_ptr[i]; p2 < A->row_ptr[i + 1]; p2++) {
            int c = A->col_indices[p2];
            if (c < i) s -= A->values[p2] * z[c];
        }
        z[i] = omega * s / d->diag[i];
    }

    /* Backward sweep */
    for (int i = n - 1; i >= 0; i--) {
        double s = r[i];
        for (int p2 = A->row_ptr[i]; p2 < A->row_ptr[i + 1]; p2++) {
            int c = A->col_indices[p2];
            if (c != i) s -= A->values[p2] * z[c];
        }
        z[i] = (1.0 - omega) * z[i] + omega * s / d->diag[i];
    }
}
static void ssor_destroy(Preconditioner *p)
{
    SSORData *d = (SSORData *)p->data;
    free(d->diag); free(d); free(p);
}

Preconditioner *precond_ssor_create(const CSRMatrix *A, double omega)
{
    int n = A->rows;
    SSORData *d = malloc(sizeof(SSORData));
    d->A = A; d->omega = omega;
    d->diag = malloc(n * sizeof(double));
    csr_get_diagonal(A, d->diag);

    Preconditioner *p = calloc(1, sizeof(Preconditioner));
    p->data = d; p->apply = ssor_apply; p->destroy = ssor_destroy;
    return p;
}

/* --- Conjugate Gradient --- */
SolverResult *cg_solve(const CSRMatrix *A, const double *b, const double *x0,
                       double tol, int maxiter, Preconditioner *P)
{
    int n = A->rows;
    SolverResult *res = calloc(1, sizeof(SolverResult));
    res->solution = malloc(n * sizeof(double));
    res->history = malloc((maxiter + 1) * sizeof(double));

    double *r = malloc(n * sizeof(double));
    double *z = malloc(n * sizeof(double));
    double *p = malloc(n * sizeof(double));
    double *q = malloc(n * sizeof(double));

    if (x0) memcpy(res->solution, x0, n * sizeof(double));
    else    memset(res->solution, 0, n * sizeof(double));

    /* r = b - A*x */
    csr_spmv(A, res->solution, r);
    for (int i = 0; i < n; i++) r[i] = b[i] - r[i];

    double bnorm = vec_norm2(b, n);
    if (bnorm < 1e-30) bnorm = 1.0;

    double rnorm = vec_norm2(r, n);
    res->history[0] = rnorm / bnorm;
    res->history_len = 1;

    if (rnorm / bnorm < tol) {
        res->converged = 1; res->iterations = 0; res->final_residual = rnorm / bnorm;
        free(r); free(z); free(p); free(q); return res;
    }

    P->apply(P, r, z, n);
    memcpy(p, z, n * sizeof(double));
    double rz = vec_dot(r, z, n);

    for (int iter = 1; iter <= maxiter; iter++) {
        csr_spmv(A, p, q);
        double pq = vec_dot(p, q, n);
        if (fabs(pq) < 1e-30) break;
        double alpha = rz / pq;

        vec_axpy(alpha, p, res->solution, n);
        vec_axpy(-alpha, q, r, n);

        rnorm = vec_norm2(r, n);
        res->history[res->history_len++] = rnorm / bnorm;

        if (rnorm / bnorm < tol) {
            res->converged = 1; res->iterations = iter; res->final_residual = rnorm / bnorm;
            free(r); free(z); free(p); free(q); return res;
        }

        P->apply(P, r, z, n);
        double rz_new = vec_dot(r, z, n);
        double beta = rz_new / rz;

        for (int i = 0; i < n; i++) p[i] = z[i] + beta * p[i];
        rz = rz_new;
    }

    res->converged = 0; res->iterations = maxiter; res->final_residual = rnorm / bnorm;
    free(r); free(z); free(p); free(q);
    return res;
}

/* --- GMRES(m) --- */
SolverResult *gmres_solve(const CSRMatrix *A, const double *b, const double *x0,
                          double tol, int maxiter, int restart, Preconditioner *P)
{
    int n = A->rows;
    int m = restart;
    if (m > n) m = n;
    if (m < 1) m = 1;

    SolverResult *res = calloc(1, sizeof(SolverResult));
    res->solution = malloc(n * sizeof(double));
    res->history = malloc((maxiter + 1) * sizeof(double));
    res->history_len = 0;

    if (x0) memcpy(res->solution, x0, n * sizeof(double));
    else    memset(res->solution, 0, n * sizeof(double));

    double bnorm = vec_norm2(b, n);
    if (bnorm < 1e-30) bnorm = 1.0;

    double *r = malloc(n * sizeof(double));
    double *w = malloc(n * sizeof(double));
    double *tmp = malloc(n * sizeof(double));

    /* V: (m+1) vectors of length n */
    double *V = calloc((size_t)(m + 1) * n, sizeof(double));
    /* H: (m+1) x m Hessenberg matrix, row-major */
    double *H = calloc((size_t)(m + 1) * m, sizeof(double));
    double *cs = calloc(m, sizeof(double));
    double *sn = calloc(m, sizeof(double));
    double *g = calloc(m + 1, sizeof(double));
    double *y = calloc(m, sizeof(double));

    int total_iter = 0;

    while (total_iter < maxiter) {
        /* r = M^{-1}(b - A*x) */
        csr_spmv(A, res->solution, tmp);
        for (int i = 0; i < n; i++) tmp[i] = b[i] - tmp[i];
        P->apply(P, tmp, r, n);

        double beta = vec_norm2(r, n);
        for (int i = 0; i < n; i++) V[i] = r[i] / beta;

        memset(g, 0, (m + 1) * sizeof(double));
        g[0] = beta;
        memset(H, 0, (size_t)(m + 1) * m * sizeof(double));

        int j_last = -1;
        for (int j = 0; j < m && total_iter < maxiter; j++) {
            total_iter++;

            /* w = M^{-1} A V[j] */
            csr_spmv(A, V + (size_t)j * n, tmp);
            P->apply(P, tmp, w, n);

            /* Modified Gram-Schmidt */
            for (int i = 0; i <= j; i++) {
                double h = vec_dot(w, V + (size_t)i * n, n);
                H[i * m + j] = h;
                vec_axpy(-h, V + (size_t)i * n, w, n);
            }
            double wnorm = vec_norm2(w, n);
            H[(j + 1) * m + j] = wnorm;

            if (wnorm > 1e-14)
                for (int i = 0; i < n; i++) V[(size_t)(j + 1) * n + i] = w[i] / wnorm;

            /* Apply previous Givens rotations */
            for (int i = 0; i < j; i++) {
                double t1 = cs[i] * H[i * m + j] + sn[i] * H[(i + 1) * m + j];
                double t2 = -sn[i] * H[i * m + j] + cs[i] * H[(i + 1) * m + j];
                H[i * m + j] = t1;
                H[(i + 1) * m + j] = t2;
            }

            /* Compute new Givens rotation */
            double h1 = H[j * m + j], h2 = H[(j + 1) * m + j];
            double denom = sqrt(h1 * h1 + h2 * h2);
            if (denom < 1e-30) { cs[j] = 1.0; sn[j] = 0.0; }
            else { cs[j] = h1 / denom; sn[j] = h2 / denom; }

            H[j * m + j] = cs[j] * h1 + sn[j] * h2;
            H[(j + 1) * m + j] = 0.0;

            double g_new = -sn[j] * g[j];
            g[j] = cs[j] * g[j];
            g[j + 1] = g_new;

            double rel_res = fabs(g[j + 1]) / bnorm;
            res->history[res->history_len++] = rel_res;
            j_last = j;

            if (rel_res < tol) {
                /* Back-solve and update x */
                for (int i = j; i >= 0; i--) {
                    y[i] = g[i];
                    for (int k = i + 1; k <= j; k++)
                        y[i] -= H[i * m + k] * y[k];
                    y[i] /= H[i * m + i];
                }
                for (int i = 0; i <= j; i++)
                    vec_axpy(y[i], V + (size_t)i * n, res->solution, n);

                res->converged = 1;
                res->iterations = total_iter;
                res->final_residual = rel_res;
                goto done;
            }
        }

        /* End of restart cycle: back-solve and update x */
        if (j_last >= 0) {
            for (int i = j_last; i >= 0; i--) {
                y[i] = g[i];
                for (int k = i + 1; k <= j_last; k++)
                    y[i] -= H[i * m + k] * y[k];
                y[i] /= H[i * m + i];
            }
            for (int i = 0; i <= j_last; i++)
                vec_axpy(y[i], V + (size_t)i * n, res->solution, n);
        }
    }

    /* Did not converge */
    csr_spmv(A, res->solution, tmp);
    for (int i = 0; i < n; i++) tmp[i] = b[i] - tmp[i];
    res->final_residual = vec_norm2(tmp, n) / bnorm;
    res->converged = 0;
    res->iterations = total_iter;

done:
    free(r); free(w); free(tmp); free(V); free(H);
    free(cs); free(sn); free(g); free(y);
    return res;
}
EOF

########################################
# 7. Create include/poisson.h
########################################
cat > include/poisson.h << 'EOF'
#ifndef POISSON_H
#define POISSON_H

#include "sparse.h"

typedef enum { BC_DIRICHLET, BC_NEUMANN } BCType;

typedef struct {
    BCType  type;
    double *values;
    int     count;
} BoundaryCondition;

typedef struct {
    int    nx, ny;
    double x0, x1, y0, y1;
    double *source;
    BoundaryCondition bc_left, bc_right, bc_bottom, bc_top;
} PoissonProblem;

int     poisson_assemble(const PoissonProblem *prob, CSRMatrix **A_out, double **b_out);
double *poisson_read_source(const char *filename, int *nx_out, int *ny_out);
double *poisson_read_boundary(const char *filename, int expected_count);

#endif
EOF

########################################
# 8. Create src/poisson.c
########################################
cat > src/poisson.c << 'EOF'
#include "poisson.h"
#include <stdlib.h>
#include <string.h>
#include <math.h>

double *poisson_read_source(const char *filename, int *nx_out, int *ny_out)
{
    FILE *fp = fopen(filename, "r");
    if (!fp) return NULL;
    int nx, ny;
    if (fscanf(fp, "%d %d", &nx, &ny) != 2) { fclose(fp); return NULL; }
    double *s = calloc((size_t)nx * ny, sizeof(double));
    for (int i = 0; i < nx * ny; i++)
        if (fscanf(fp, "%lf", &s[i]) != 1) { free(s); fclose(fp); return NULL; }
    *nx_out = nx; *ny_out = ny;
    fclose(fp);
    return s;
}

double *poisson_read_boundary(const char *filename, int expected_count)
{
    FILE *fp = fopen(filename, "r");
    if (!fp) return NULL;
    double *v = calloc(expected_count, sizeof(double));
    for (int i = 0; i < expected_count; i++)
        if (fscanf(fp, "%lf", &v[i]) != 1) { free(v); fclose(fp); return NULL; }
    fclose(fp);
    return v;
}

static int is_dirichlet(const PoissonProblem *p, int i, int j)
{
    if (i == 0        && p->bc_left.type   == BC_DIRICHLET) return 1;
    if (i == p->nx - 1 && p->bc_right.type  == BC_DIRICHLET) return 1;
    if (j == 0        && p->bc_bottom.type == BC_DIRICHLET) return 1;
    if (j == p->ny - 1 && p->bc_top.type    == BC_DIRICHLET) return 1;
    return 0;
}

static double get_dirichlet_val(const PoissonProblem *p, int i, int j)
{
    if (i == 0        && p->bc_left.type   == BC_DIRICHLET) return p->bc_left.values[j];
    if (i == p->nx - 1 && p->bc_right.type  == BC_DIRICHLET) return p->bc_right.values[j];
    if (j == 0        && p->bc_bottom.type == BC_DIRICHLET) return p->bc_bottom.values[i];
    if (j == p->ny - 1 && p->bc_top.type    == BC_DIRICHLET) return p->bc_top.values[i];
    return 0.0;
}

int poisson_assemble(const PoissonProblem *prob, CSRMatrix **A_out, double **b_out)
{
    int nx = prob->nx, ny = prob->ny;
    int N = nx * ny;
    double hx = (prob->x1 - prob->x0) / (nx - 1);
    double hy = (prob->y1 - prob->y0) / (ny - 1);
    double ihx2 = 1.0 / (hx * hx), ihy2 = 1.0 / (hy * hy);

    int max_nnz = 5 * N;
    COOMatrix *coo = coo_create(N, N, max_nnz);
    double *b = calloc(N, sizeof(double));
    if (!coo || !b) { coo_destroy(coo); free(b); return -1; }

    int nnz = 0;

    for (int i = 0; i < nx; i++) {
        for (int j = 0; j < ny; j++) {
            int k = i * ny + j;

            if (is_dirichlet(prob, i, j)) {
                coo->row[nnz] = k; coo->col[nnz] = k; coo->values[nnz] = 1.0; nnz++;
                b[k] = get_dirichlet_val(prob, i, j);
                continue;
            }

            double rhs = prob->source[k];
            double center = 2.0 * ihx2 + 2.0 * ihy2;

            /* Effective coefficients for the four neighbors */
            double c_xm = -ihx2;  /* (i-1, j) */
            double c_xp = -ihx2;  /* (i+1, j) */
            double c_ym = -ihy2;  /* (i, j-1) */
            double c_yp = -ihy2;  /* (i, j+1) */
            int has_xm = (i > 0);
            int has_xp = (i < nx - 1);
            int has_ym = (j > 0);
            int has_yp = (j < ny - 1);

            /* Ghost node elimination for Neumann boundaries */
            if (i == 0 && prob->bc_left.type == BC_NEUMANN) {
                /* u_{-1,j} = u_{1,j} + 2*hx*q => absorb into right */
                c_xp += c_xm;
                rhs -= c_xm * 2.0 * hx * prob->bc_left.values[j];
                has_xm = 0; c_xm = 0;
            }
            if (i == nx - 1 && prob->bc_right.type == BC_NEUMANN) {
                c_xm += c_xp;
                rhs -= c_xp * 2.0 * hx * prob->bc_right.values[j];
                has_xp = 0; c_xp = 0;
            }
            if (j == 0 && prob->bc_bottom.type == BC_NEUMANN) {
                c_yp += c_ym;
                rhs -= c_ym * 2.0 * hy * prob->bc_bottom.values[i];
                has_ym = 0; c_ym = 0;
            }
            if (j == ny - 1 && prob->bc_top.type == BC_NEUMANN) {
                c_ym += c_yp;
                rhs -= c_yp * 2.0 * hy * prob->bc_top.values[i];
                has_yp = 0; c_yp = 0;
            }

            /* Add neighbor entries */
            if (has_xm) {
                int nb = (i - 1) * ny + j;
                if (is_dirichlet(prob, i - 1, j))
                    rhs -= c_xm * get_dirichlet_val(prob, i - 1, j);
                else { coo->row[nnz] = k; coo->col[nnz] = nb; coo->values[nnz] = c_xm; nnz++; }
            }
            if (has_xp) {
                int nb = (i + 1) * ny + j;
                if (is_dirichlet(prob, i + 1, j))
                    rhs -= c_xp * get_dirichlet_val(prob, i + 1, j);
                else { coo->row[nnz] = k; coo->col[nnz] = nb; coo->values[nnz] = c_xp; nnz++; }
            }
            if (has_ym) {
                int nb = i * ny + (j - 1);
                if (is_dirichlet(prob, i, j - 1))
                    rhs -= c_ym * get_dirichlet_val(prob, i, j - 1);
                else { coo->row[nnz] = k; coo->col[nnz] = nb; coo->values[nnz] = c_ym; nnz++; }
            }
            if (has_yp) {
                int nb = i * ny + (j + 1);
                if (is_dirichlet(prob, i, j + 1))
                    rhs -= c_yp * get_dirichlet_val(prob, i, j + 1);
                else { coo->row[nnz] = k; coo->col[nnz] = nb; coo->values[nnz] = c_yp; nnz++; }
            }

            /* Center */
            coo->row[nnz] = k; coo->col[nnz] = k; coo->values[nnz] = center; nnz++;
            b[k] = rhs;
        }
    }

    coo->nnz = nnz;
    *A_out = coo_to_csr(coo);
    *b_out = b;
    coo_destroy(coo);
    return 0;
}
EOF

########################################
# 9. Rewrite Makefile
########################################
cat > Makefile << 'EOF'
CC      = gcc
CFLAGS  = -Wall -Wextra -O2 -Iinclude
LDFLAGS = -lm

SRC     = src/main.c src/dense.c src/vector.c src/io.c \
          src/sparse.c src/mmio.c src/solver.c src/poisson.c
BIN     = numsim

.PHONY: all clean

all: $(BIN)

$(BIN): $(SRC)
	$(CC) $(CFLAGS) -o $@ $^ $(LDFLAGS)

clean:
	rm -f $(BIN)
EOF

########################################
# 10. Rewrite src/main.c
########################################
cat > src/main.c << 'EOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "dense.h"
#include "vector.h"
#include "io.h"
#include "sparse.h"
#include "mmio.h"
#include "solver.h"
#include "poisson.h"

static void usage(const char *prog)
{
    fprintf(stderr, "Usage:\n");
    fprintf(stderr, "  %s dense-solve <matrix_file> <rhs_file> [output_file]\n", prog);
    fprintf(stderr, "  %s sparse-solve --input <mtx> --rhs <rhs> --solver <cg|gmres>\n", prog);
    fprintf(stderr, "      --precond <none|jacobi|ilu0|ssor> --tol <t> --maxiter <n>\n");
    fprintf(stderr, "      [--restart <m>] [--ssor-omega <w>] [--output <f>] [--history <f>]\n");
    fprintf(stderr, "  %s poisson --nx <N> --ny <N> --x0 <f> --x1 <f> --y0 <f> --y1 <f>\n", prog);
    fprintf(stderr, "      --source <file> --bc-left <type>:<file> ... --solver ... --precond ...\n");
    fprintf(stderr, "      --tol <t> --maxiter <n> [--restart <m>] [--output <f>] [--history <f>]\n");
}

static int cmd_dense_solve(int argc, char **argv)
{
    if (argc < 2) { fprintf(stderr, "Error: dense-solve requires <matrix_file> <rhs_file>\n"); return 1; }
    const char *mat_file = argv[0], *rhs_file = argv[1];
    const char *out_file = (argc >= 3) ? argv[2] : NULL;

    DenseMatrix *A = dm_read_text(mat_file);
    if (!A) { fprintf(stderr, "Error: cannot read matrix from '%s'\n", mat_file); return 1; }

    int n;
    double *b = vec_read_text(rhs_file, &n);
    if (!b) { fprintf(stderr, "Error: cannot read RHS\n"); dm_destroy(A); return 1; }
    if (A->rows != n || A->cols != n) { fprintf(stderr, "Error: dimension mismatch\n"); free(b); dm_destroy(A); return 1; }

    double *x = vec_create(n);
    int rc = dm_solve(A, b, x);
    if (rc != 0) { fprintf(stderr, "Error: solver failed\n"); free(x); free(b); dm_destroy(A); return 1; }

    if (out_file) { vec_write_text(x, n, out_file); printf("Solution written to %s\n", out_file); }
    else { printf("Solution:\n"); vec_print(x, n, stdout); }

    double *r = vec_create(n);
    dm_matvec(A, x, r);
    vec_axpy(-1.0, b, r, n);
    printf("Residual norm: %.6e\n", vec_norm2(r, n));

    free(r); free(x); free(b); dm_destroy(A);
    return 0;
}

static const char *get_arg(int argc, char **argv, const char *name)
{
    for (int i = 0; i < argc - 1; i++)
        if (strcmp(argv[i], name) == 0) return argv[i + 1];
    return NULL;
}

static Preconditioner *make_precond(const char *name, const CSRMatrix *A, double ssor_omega)
{
    if (!name || strcmp(name, "none") == 0)   return precond_none_create(A->rows);
    if (strcmp(name, "jacobi") == 0)          return precond_jacobi_create(A);
    if (strcmp(name, "ilu0") == 0)            return precond_ilu0_create(A);
    if (strcmp(name, "ssor") == 0)            return precond_ssor_create(A, ssor_omega);
    fprintf(stderr, "Error: unknown preconditioner '%s'\n", name);
    return NULL;
}

static void print_result(const SolverResult *res, const char *output_file,
                         const char *history_file, const double *sol, int n)
{
    printf("converged: %s\n", res->converged ? "yes" : "no");
    printf("iterations: %d\n", res->iterations);
    printf("residual: %.6e\n", res->final_residual);

    if (output_file) mtx_write_vector(sol, n, output_file);
    if (history_file) {
        FILE *fp = fopen(history_file, "w");
        if (fp) {
            for (int i = 0; i < res->history_len; i++)
                fprintf(fp, "%.15e\n", res->history[i]);
            fclose(fp);
        }
    }
}

static int cmd_sparse_solve(int argc, char **argv)
{
    const char *input    = get_arg(argc, argv, "--input");
    const char *rhs_file = get_arg(argc, argv, "--rhs");
    const char *solver   = get_arg(argc, argv, "--solver");
    const char *precond  = get_arg(argc, argv, "--precond");
    const char *tol_s    = get_arg(argc, argv, "--tol");
    const char *maxiter_s = get_arg(argc, argv, "--maxiter");
    const char *restart_s = get_arg(argc, argv, "--restart");
    const char *omega_s  = get_arg(argc, argv, "--ssor-omega");
    const char *output   = get_arg(argc, argv, "--output");
    const char *history  = get_arg(argc, argv, "--history");

    if (!input || !rhs_file || !solver || !precond || !tol_s || !maxiter_s) {
        fprintf(stderr, "Error: missing required arguments\n"); return 1;
    }

    double tol = atof(tol_s);
    int maxiter = atoi(maxiter_s);
    int restart = restart_s ? atoi(restart_s) : 30;
    double omega = omega_s ? atof(omega_s) : 1.0;

    int is_sym;
    COOMatrix *coo = mtx_read_sparse(input, &is_sym);
    if (!coo) { fprintf(stderr, "Error: cannot read matrix\n"); return 1; }
    CSRMatrix *A = coo_to_csr(coo);
    coo_destroy(coo);

    int n;
    double *b = mtx_read_vector(rhs_file, &n);
    if (!b || n != A->rows) { fprintf(stderr, "Error: RHS dimension mismatch\n"); csr_destroy(A); free(b); return 1; }

    Preconditioner *P = make_precond(precond, A, omega);
    if (!P) { csr_destroy(A); free(b); return 1; }

    SolverResult *res;
    if (strcmp(solver, "cg") == 0)
        res = cg_solve(A, b, NULL, tol, maxiter, P);
    else if (strcmp(solver, "gmres") == 0)
        res = gmres_solve(A, b, NULL, tol, maxiter, restart, P);
    else { fprintf(stderr, "Error: unknown solver '%s'\n", solver); P->destroy(P); csr_destroy(A); free(b); return 1; }

    print_result(res, output, history, res->solution, n);

    solver_result_free(res);
    P->destroy(P);
    csr_destroy(A);
    free(b);
    return 0;
}

static int parse_bc(const char *spec, char *type_out, char *file_out)
{
    const char *colon = strchr(spec, ':');
    if (!colon) return -1;
    int tlen = (int)(colon - spec);
    strncpy(type_out, spec, tlen);
    type_out[tlen] = '\0';
    strcpy(file_out, colon + 1);
    return 0;
}

static int cmd_poisson(int argc, char **argv)
{
    const char *nx_s   = get_arg(argc, argv, "--nx");
    const char *ny_s   = get_arg(argc, argv, "--ny");
    const char *x0_s   = get_arg(argc, argv, "--x0");
    const char *x1_s   = get_arg(argc, argv, "--x1");
    const char *y0_s   = get_arg(argc, argv, "--y0");
    const char *y1_s   = get_arg(argc, argv, "--y1");
    const char *src_f   = get_arg(argc, argv, "--source");
    const char *bc_l    = get_arg(argc, argv, "--bc-left");
    const char *bc_r    = get_arg(argc, argv, "--bc-right");
    const char *bc_b    = get_arg(argc, argv, "--bc-bottom");
    const char *bc_t    = get_arg(argc, argv, "--bc-top");
    const char *solver  = get_arg(argc, argv, "--solver");
    const char *precond = get_arg(argc, argv, "--precond");
    const char *tol_s   = get_arg(argc, argv, "--tol");
    const char *maxiter_s = get_arg(argc, argv, "--maxiter");
    const char *restart_s = get_arg(argc, argv, "--restart");
    const char *omega_s = get_arg(argc, argv, "--ssor-omega");
    const char *output  = get_arg(argc, argv, "--output");
    const char *history = get_arg(argc, argv, "--history");

    if (!nx_s || !ny_s || !x0_s || !x1_s || !y0_s || !y1_s || !src_f ||
        !bc_l || !bc_r || !bc_b || !bc_t || !solver || !precond || !tol_s || !maxiter_s) {
        fprintf(stderr, "Error: missing required poisson arguments\n"); return 1;
    }

    PoissonProblem prob;
    prob.nx = atoi(nx_s); prob.ny = atoi(ny_s);
    prob.x0 = atof(x0_s); prob.x1 = atof(x1_s);
    prob.y0 = atof(y0_s); prob.y1 = atof(y1_s);

    int snx, sny;
    prob.source = poisson_read_source(src_f, &snx, &sny);
    if (!prob.source || snx != prob.nx || sny != prob.ny) {
        fprintf(stderr, "Error: source file dimension mismatch\n"); return 1;
    }

    char type_buf[32], file_buf[512];
    const char *bc_specs[4] = { bc_l, bc_r, bc_b, bc_t };
    BoundaryCondition *bcs[4] = { &prob.bc_left, &prob.bc_right, &prob.bc_bottom, &prob.bc_top };
    int bc_counts[4] = { prob.ny, prob.ny, prob.nx, prob.nx };

    for (int s = 0; s < 4; s++) {
        if (parse_bc(bc_specs[s], type_buf, file_buf) != 0) {
            fprintf(stderr, "Error: invalid BC spec '%s'\n", bc_specs[s]); return 1;
        }
        if (strcmp(type_buf, "dirichlet") == 0) bcs[s]->type = BC_DIRICHLET;
        else if (strcmp(type_buf, "neumann") == 0) bcs[s]->type = BC_NEUMANN;
        else { fprintf(stderr, "Error: unknown BC type '%s'\n", type_buf); return 1; }

        bcs[s]->count = bc_counts[s];
        bcs[s]->values = poisson_read_boundary(file_buf, bc_counts[s]);
        if (!bcs[s]->values) { fprintf(stderr, "Error: cannot read BC file '%s'\n", file_buf); return 1; }
    }

    CSRMatrix *A = NULL;
    double *b = NULL;
    if (poisson_assemble(&prob, &A, &b) != 0) {
        fprintf(stderr, "Error: assembly failed\n"); return 1;
    }

    double tol = atof(tol_s);
    int maxiter = atoi(maxiter_s);
    int restart = restart_s ? atoi(restart_s) : 30;
    double omega = omega_s ? atof(omega_s) : 1.0;

    Preconditioner *P = make_precond(precond, A, omega);
    if (!P) { csr_destroy(A); free(b); return 1; }

    SolverResult *res;
    if (strcmp(solver, "cg") == 0)
        res = cg_solve(A, b, NULL, tol, maxiter, P);
    else if (strcmp(solver, "gmres") == 0)
        res = gmres_solve(A, b, NULL, tol, maxiter, restart, P);
    else { fprintf(stderr, "Error: unknown solver '%s'\n", solver); P->destroy(P); csr_destroy(A); free(b); return 1; }

    print_result(res, output, history, res->solution, prob.nx * prob.ny);

    solver_result_free(res); P->destroy(P); csr_destroy(A); free(b);
    free(prob.source);
    for (int s = 0; s < 4; s++) free(bcs[s]->values);
    return 0;
}

int main(int argc, char **argv)
{
    if (argc < 2) { usage(argv[0]); return 1; }
    const char *cmd = argv[1];

    if (strcmp(cmd, "dense-solve") == 0)  return cmd_dense_solve(argc - 2, argv + 2);
    if (strcmp(cmd, "sparse-solve") == 0) return cmd_sparse_solve(argc - 2, argv + 2);
    if (strcmp(cmd, "poisson") == 0)      return cmd_poisson(argc - 2, argv + 2);
    if (strcmp(cmd, "--help") == 0 || strcmp(cmd, "-h") == 0) { usage(argv[0]); return 0; }

    fprintf(stderr, "Error: unknown command '%s'\n", cmd);
    usage(argv[0]);
    return 1;
}
EOF

########################################
# 11. Build
########################################
make clean && make
echo "Build successful"
