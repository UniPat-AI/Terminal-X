#!/bin/bash
set -e
cd /app

########################################
# 1. Update include/solver.h
#    - Add true_residual fields to SolverResult
#    - No other API changes needed
########################################
cat > include/solver.h << 'SOLVERH_EOF'
#ifndef SOLVER_H
#define SOLVER_H

#include "sparse.h"

typedef struct {
    double *solution;
    double final_residual;   /* true relative residual: ||b - A*x|| / ||b|| */
    double true_abs_residual; /* true absolute residual: ||b - A*x|| */
    double true_abs_residual_inf; /* ||b - A*x||_inf */
    double final_residual_inf;   /* ||b - A*x||_inf / ||b||_inf */
    int    iterations;
    double *history;         /* true relative residual per iteration */
    double *precond_history; /* preconditioned residual norm per iteration */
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
SOLVERH_EOF


########################################
# 2. Update src/solver.c
#    - CG: compute true relative residual at each iter
#    - GMRES: compute true relative residual at each iter
#    - Both: recompute true residual after solve
#    - SSOR: omega validation (0,2)
########################################
cat > src/solver.c << 'SOLVERC_EOF'
#include "solver.h"
#include "vector.h"
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <stdio.h>

void solver_result_free(SolverResult *r)
{
    if (!r) return;
    free(r->solution);
    free(r->history);
    free(r->precond_history);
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

/* Helper: compute infinity norm of a vector */
static double vec_norm_inf(const double *v, int n)
{
    double maxv = 0.0;
    for (int i = 0; i < n; i++) {
        double av = fabs(v[i]);
        if (av > maxv) maxv = av;
    }
    return maxv;
}

/* Helper: compute true relative residual ||b - A*x|| / ||b|| */
static double compute_true_rel_residual(const CSRMatrix *A, const double *b,
                                         const double *x, double bnorm, double *tmp, int n)
{
    csr_spmv(A, x, tmp);
    for (int i = 0; i < n; i++) tmp[i] = b[i] - tmp[i];
    double rnorm = vec_norm2(tmp, n);
    return rnorm / bnorm;
}

/* --- Conjugate Gradient --- */
SolverResult *cg_solve(const CSRMatrix *A, const double *b, const double *x0,
                       double tol, int maxiter, Preconditioner *P)
{
    int n = A->rows;
    SolverResult *res = calloc(1, sizeof(SolverResult));
    res->solution = malloc(n * sizeof(double));
    res->history = malloc((maxiter + 1) * sizeof(double));
    res->precond_history = malloc((maxiter + 1) * sizeof(double));

    double *r = malloc(n * sizeof(double));
    double *z = malloc(n * sizeof(double));
    double *p = malloc(n * sizeof(double));
    double *q = malloc(n * sizeof(double));
    double *tmp = malloc(n * sizeof(double));  /* for true residual computation */

    if (x0) memcpy(res->solution, x0, n * sizeof(double));
    else    memset(res->solution, 0, n * sizeof(double));

    /* r = b - A*x */
    csr_spmv(A, res->solution, r);
    for (int i = 0; i < n; i++) r[i] = b[i] - r[i];

    double bnorm = vec_norm2(b, n);
    if (bnorm < 1e-30) bnorm = 1.0;

    double rnorm = vec_norm2(r, n);
    double true_rel = rnorm / bnorm;  /* at iter 0, r is already true residual */
    res->history[0] = true_rel;
    /* Preconditioned residual at iter 0 */
    {
        double *ztmp = malloc(n * sizeof(double));
        P->apply(P, r, ztmp, n);
        res->precond_history[0] = vec_norm2(ztmp, n);
        free(ztmp);
    }
    res->history_len = 1;

    if (true_rel < tol) {
        res->converged = 1; res->iterations = 0;
        res->final_residual = true_rel;
        res->true_abs_residual = rnorm;
        res->true_abs_residual_inf = vec_norm_inf(r, n);
        {
            double bnorm_inf = vec_norm_inf(b, n);
            res->final_residual_inf = (bnorm_inf > 1e-30) ? res->true_abs_residual_inf / bnorm_inf : res->true_abs_residual_inf;
        }
        free(r); free(z); free(p); free(q); free(tmp); return res;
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

        /* Compute true relative residual: ||b - A*x_k|| / ||b|| */
        true_rel = compute_true_rel_residual(A, b, res->solution, bnorm, tmp, n);
        res->history[res->history_len] = true_rel;
        /* Preconditioned residual */
        {
            double *pr = malloc(n * sizeof(double));
            double *pz = malloc(n * sizeof(double));
            csr_spmv(A, res->solution, pr);
            for (int ii = 0; ii < n; ii++) pr[ii] = b[ii] - pr[ii];
            P->apply(P, pr, pz, n);
            res->precond_history[res->history_len] = vec_norm2(pz, n);
            free(pr); free(pz);
        }
        res->history_len++;

        if (true_rel < tol) {
            res->converged = 1; res->iterations = iter;
            /* Recompute final true residual explicitly */
            csr_spmv(A, res->solution, tmp);
            for (int i = 0; i < n; i++) tmp[i] = b[i] - tmp[i];
            double abs_res = vec_norm2(tmp, n);
            res->final_residual = abs_res / bnorm;
            res->true_abs_residual = abs_res;
            res->true_abs_residual_inf = vec_norm_inf(tmp, n);
            double bnorm_inf = vec_norm_inf(b, n);
            res->final_residual_inf = (bnorm_inf > 1e-30) ? res->true_abs_residual_inf / bnorm_inf : res->true_abs_residual_inf;
            free(r); free(z); free(p); free(q); free(tmp); return res;
        }

        rnorm = vec_norm2(r, n);

        P->apply(P, r, z, n);
        double rz_new = vec_dot(r, z, n);
        double beta = rz_new / rz;

        for (int i = 0; i < n; i++) p[i] = z[i] + beta * p[i];
        rz = rz_new;
    }

    /* Did not converge - recompute true residual */
    csr_spmv(A, res->solution, tmp);
    for (int i = 0; i < n; i++) tmp[i] = b[i] - tmp[i];
    double abs_res = vec_norm2(tmp, n);
    res->converged = 0; res->iterations = maxiter;
    res->final_residual = abs_res / bnorm;
    res->true_abs_residual = abs_res;
    res->true_abs_residual_inf = vec_norm_inf(tmp, n);
    {
        double bnorm_inf = vec_norm_inf(b, n);
        res->final_residual_inf = (bnorm_inf > 1e-30) ? res->true_abs_residual_inf / bnorm_inf : res->true_abs_residual_inf;
    }
    free(r); free(z); free(p); free(q); free(tmp);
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
    res->precond_history = malloc((maxiter + 1) * sizeof(double));
    res->history_len = 0;

    if (x0) memcpy(res->solution, x0, n * sizeof(double));
    else    memset(res->solution, 0, n * sizeof(double));

    double bnorm = vec_norm2(b, n);
    if (bnorm < 1e-30) bnorm = 1.0;

    double *r = malloc(n * sizeof(double));
    double *w = malloc(n * sizeof(double));
    double *tmp = malloc(n * sizeof(double));
    double *tmp2 = malloc(n * sizeof(double)); /* for true residual */

    /* V: (m+1) vectors of length n */
    double *V = calloc((size_t)(m + 1) * n, sizeof(double));
    /* H: (m+1) x m Hessenberg matrix, row-major */
    double *H = calloc((size_t)(m + 1) * m, sizeof(double));
    double *cs = calloc(m, sizeof(double));
    double *sn = calloc(m, sizeof(double));
    double *g = calloc(m + 1, sizeof(double));
    double *y = calloc(m, sizeof(double));

    /* Save a working copy of solution for back-solve within restart cycles */
    double *x_save = malloc(n * sizeof(double));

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

        /* Save current solution for potential update */
        memcpy(x_save, res->solution, n * sizeof(double));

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

            j_last = j;

            /* Compute current solution for true residual:
               back-solve y, then x_current = x_save + V * y */
            for (int ii = j; ii >= 0; ii--) {
                y[ii] = g[ii];
                for (int kk = ii + 1; kk <= j; kk++)
                    y[ii] -= H[ii * m + kk] * y[kk];
                y[ii] /= H[ii * m + ii];
            }
            /* Temporarily compute x_current in tmp2 */
            memcpy(tmp2, x_save, n * sizeof(double));
            for (int ii = 0; ii <= j; ii++)
                vec_axpy(y[ii], V + (size_t)ii * n, tmp2, n);

            /* Compute true relative residual */
            double true_rel = compute_true_rel_residual(A, b, tmp2, bnorm, tmp, n);
            res->history[res->history_len] = true_rel;
            /* Preconditioned residual */
            {
                double *pr2 = malloc(n * sizeof(double));
                double *pz2 = malloc(n * sizeof(double));
                csr_spmv(A, tmp2, pr2);
                for (int ii = 0; ii < n; ii++) pr2[ii] = b[ii] - pr2[ii];
                P->apply(P, pr2, pz2, n);
                res->precond_history[res->history_len] = vec_norm2(pz2, n);
                free(pr2); free(pz2);
            }
            res->history_len++;

            if (true_rel < tol) {
                /* Accept this solution */
                memcpy(res->solution, tmp2, n * sizeof(double));

                res->converged = 1;
                res->iterations = total_iter;
                /* Recompute final true residual */
                csr_spmv(A, res->solution, tmp);
                for (int i = 0; i < n; i++) tmp[i] = b[i] - tmp[i];
                double abs_res = vec_norm2(tmp, n);
                res->final_residual = abs_res / bnorm;
                res->true_abs_residual = abs_res;
                res->true_abs_residual_inf = vec_norm_inf(tmp, n);
                {
                    double bnorm_inf = vec_norm_inf(b, n);
                    res->final_residual_inf = (bnorm_inf > 1e-30) ? res->true_abs_residual_inf / bnorm_inf : res->true_abs_residual_inf;
                }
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
    {
        double abs_res = vec_norm2(tmp, n);
        res->final_residual = abs_res / bnorm;
        res->true_abs_residual = abs_res;
        res->true_abs_residual_inf = vec_norm_inf(tmp, n);
        double bnorm_inf = vec_norm_inf(b, n);
        res->final_residual_inf = (bnorm_inf > 1e-30) ? res->true_abs_residual_inf / bnorm_inf : res->true_abs_residual_inf;
    }
    res->converged = 0;
    res->iterations = total_iter;

done:
    free(r); free(w); free(tmp); free(tmp2); free(V); free(H);
    free(cs); free(sn); free(g); free(y); free(x_save);
    return res;
}
SOLVERC_EOF


########################################
# 3. Create include/heat.h
########################################
cat > include/heat.h << 'HEATH_EOF'
#ifndef HEAT_H
#define HEAT_H

#include "sparse.h"
#include "poisson.h"

typedef enum { SCHEME_BACKWARD_EULER, SCHEME_CRANK_NICOLSON } TimeScheme;

typedef struct {
    int    nx, ny;
    double x0, x1, y0, y1;
    double alpha;
    double dt;
    int    nsteps;
    TimeScheme scheme;
    double *ic;                /* initial condition: nx*ny values */
    double **sources;          /* source[step] = nx*ny values, or source[0] if constant */
    int    nsources;           /* number of source files loaded */
    BoundaryCondition bc_left, bc_right, bc_bottom, bc_top;
} HeatProblem;

typedef struct {
    int    timesteps;
    double final_time;
    int    solver_calls;
    int    converged_all;
    double max_residual;
} HeatResult;

/* Build the interior stiffness matrix K (discrete negative Laplacian, no BC mods) */
CSRMatrix *heat_build_stiffness(int nx, int ny, double x0, double x1, double y0, double y1);

/* Run the heat equation solver. Returns solution at final time in sol_out (caller frees). */
HeatResult heat_solve(const HeatProblem *prob,
                      const char *solver_name, const char *precond_name,
                      double tol, int maxiter, int restart, double ssor_omega,
                      double **sol_out);

/* Read initial condition file (same format as source) */
double *heat_read_ic(const char *filename, int *nx_out, int *ny_out);

#endif
HEATH_EOF

########################################
# 4. Create src/heat.c
########################################
cat > src/heat.c << 'HEATC_EOF'
#include "heat.h"
#include "solver.h"
#include "vector.h"
#include "mmio.h"
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <stdio.h>

double *heat_read_ic(const char *filename, int *nx_out, int *ny_out)
{
    FILE *fp = fopen(filename, "r");
    if (!fp) return NULL;
    int nx, ny;
    if (fscanf(fp, "%d %d", &nx, &ny) != 2) { fclose(fp); return NULL; }
    double *v = calloc((size_t)nx * ny, sizeof(double));
    for (int i = 0; i < nx * ny; i++)
        if (fscanf(fp, "%lf", &v[i]) != 1) { free(v); fclose(fp); return NULL; }
    *nx_out = nx; *ny_out = ny;
    fclose(fp);
    return v;
}

/* Build the interior stiffness matrix K:
   K is the discrete negative Laplacian with the standard 5-point stencil
   for ALL nodes (no boundary modifications). This is the same matrix
   as the Poisson interior stencil.
   For row k = i*ny+j:
     center coefficient = 2/hx^2 + 2/hy^2
     neighbor (i-1,j): -1/hx^2
     neighbor (i+1,j): -1/hx^2
     neighbor (i,j-1): -1/hy^2
     neighbor (i,j+1): -1/hy^2
   Boundary nodes that don't have all 4 neighbors just have fewer off-diag entries.
*/
CSRMatrix *heat_build_stiffness(int nx, int ny, double x0, double x1, double y0, double y1)
{
    int N = nx * ny;
    double hx = (x1 - x0) / (nx - 1);
    double hy = (y1 - y0) / (ny - 1);
    double ihx2 = 1.0 / (hx * hx);
    double ihy2 = 1.0 / (hy * hy);

    /* Count nonzeros */
    int max_nnz = 5 * N;
    COOMatrix *coo = coo_create(N, N, max_nnz);
    if (!coo) return NULL;

    int nnz = 0;
    for (int i = 0; i < nx; i++) {
        for (int j = 0; j < ny; j++) {
            int k = i * ny + j;
            double center = 0.0;

            if (i > 0) {
                coo->row[nnz] = k; coo->col[nnz] = (i-1)*ny+j; coo->values[nnz] = -ihx2; nnz++;
                center += ihx2;
            }
            if (i < nx-1) {
                coo->row[nnz] = k; coo->col[nnz] = (i+1)*ny+j; coo->values[nnz] = -ihx2; nnz++;
                center += ihx2;
            }
            if (j > 0) {
                coo->row[nnz] = k; coo->col[nnz] = i*ny+(j-1); coo->values[nnz] = -ihy2; nnz++;
                center += ihy2;
            }
            if (j < ny-1) {
                coo->row[nnz] = k; coo->col[nnz] = i*ny+(j+1); coo->values[nnz] = -ihy2; nnz++;
                center += ihy2;
            }
            coo->row[nnz] = k; coo->col[nnz] = k; coo->values[nnz] = center; nnz++;
        }
    }
    coo->nnz = nnz;
    CSRMatrix *K = coo_to_csr(coo);
    coo_destroy(coo);
    return K;
}

/* Check if node (i,j) is Dirichlet boundary */
static int heat_is_dirichlet(const HeatProblem *prob, int i, int j)
{
    if (i == 0           && prob->bc_left.type   == BC_DIRICHLET) return 1;
    if (i == prob->nx - 1 && prob->bc_right.type  == BC_DIRICHLET) return 1;
    if (j == 0           && prob->bc_bottom.type == BC_DIRICHLET) return 1;
    if (j == prob->ny - 1 && prob->bc_top.type    == BC_DIRICHLET) return 1;
    return 0;
}

static double heat_get_dirichlet_val(const HeatProblem *prob, int i, int j)
{
    if (i == 0           && prob->bc_left.type   == BC_DIRICHLET) return prob->bc_left.values[j];
    if (i == prob->nx - 1 && prob->bc_right.type  == BC_DIRICHLET) return prob->bc_right.values[j];
    if (j == 0           && prob->bc_bottom.type == BC_DIRICHLET) return prob->bc_bottom.values[i];
    if (j == prob->ny - 1 && prob->bc_top.type    == BC_DIRICHLET) return prob->bc_top.values[i];
    return 0.0;
}

/* Build system matrix: sys = I + coeff*K, then enforce Dirichlet BCs.
   For Backward Euler: coeff = alpha*dt
   For Crank-Nicolson: coeff = alpha*dt/2
*/
static CSRMatrix *build_system_matrix(const CSRMatrix *K, double coeff,
                                       const HeatProblem *prob)
{
    int N = K->rows;
    /* sys has the same sparsity pattern as K plus potentially the diagonal (I).
       Since K already has diagonal entries, sys has same pattern. */
    CSRMatrix *sys = csr_create(N, N, K->nnz);
    if (!sys) return NULL;
    memcpy(sys->row_ptr, K->row_ptr, (N + 1) * sizeof(int));
    memcpy(sys->col_indices, K->col_indices, K->nnz * sizeof(int));

    /* sys = coeff * K */
    for (int p = 0; p < K->nnz; p++)
        sys->values[p] = coeff * K->values[p];

    /* Add identity: sys += I */
    for (int i = 0; i < N; i++) {
        for (int p = sys->row_ptr[i]; p < sys->row_ptr[i + 1]; p++) {
            if (sys->col_indices[p] == i) {
                sys->values[p] += 1.0;
                break;
            }
        }
    }

    /* Enforce Dirichlet BCs: set row to identity */
    int nx = prob->nx, ny = prob->ny;
    for (int i = 0; i < nx; i++) {
        for (int j = 0; j < ny; j++) {
            if (heat_is_dirichlet(prob, i, j)) {
                int k = i * ny + j;
                for (int p = sys->row_ptr[k]; p < sys->row_ptr[k + 1]; p++) {
                    if (sys->col_indices[p] == k)
                        sys->values[p] = 1.0;
                    else
                        sys->values[p] = 0.0;
                }
            }
        }
    }

    return sys;
}

/* Compute explicit part for Crank-Nicolson: result = (I - coeff*K)*u
   where coeff = alpha*dt/2 */
static void compute_explicit_part(const CSRMatrix *K, double coeff,
                                   const double *u, double *result, int N)
{
    /* result = -coeff * K * u */
    csr_spmv(K, u, result);
    for (int i = 0; i < N; i++)
        result[i] = u[i] - coeff * result[i];
}

static Preconditioner *heat_make_precond(const char *name, const CSRMatrix *A, double ssor_omega)
{
    if (!name || strcmp(name, "none") == 0)   return precond_none_create(A->rows);
    if (strcmp(name, "jacobi") == 0)          return precond_jacobi_create(A);
    if (strcmp(name, "ilu0") == 0)            return precond_ilu0_create(A);
    if (strcmp(name, "ssor") == 0)            return precond_ssor_create(A, ssor_omega);
    return NULL;
}

HeatResult heat_solve(const HeatProblem *prob,
                      const char *solver_name, const char *precond_name,
                      double tol, int maxiter, int restart, double ssor_omega,
                      double **sol_out)
{
    HeatResult hr;
    hr.timesteps = prob->nsteps;
    hr.final_time = prob->dt * prob->nsteps;
    hr.solver_calls = 0;
    hr.converged_all = 1;
    hr.max_residual = 0.0;

    int nx = prob->nx, ny = prob->ny;
    int N = nx * ny;
    double alpha = prob->alpha;
    double dt = prob->dt;

    /* Build stiffness matrix K */
    CSRMatrix *K = heat_build_stiffness(nx, ny, prob->x0, prob->x1, prob->y0, prob->y1);

    /* Determine coefficient for system matrix */
    double coeff;
    if (prob->scheme == SCHEME_BACKWARD_EULER)
        coeff = alpha * dt;
    else /* SCHEME_CRANK_NICOLSON */
        coeff = alpha * dt / 2.0;

    /* Build system matrix: sys = I + coeff * K with Dirichlet BCs */
    CSRMatrix *sys = build_system_matrix(K, coeff, prob);

    /* Build preconditioner (once, reused across time steps) */
    Preconditioner *P = heat_make_precond(precond_name, sys, ssor_omega);

    /* Current solution */
    double *u = malloc(N * sizeof(double));
    memcpy(u, prob->ic, N * sizeof(double));

    double *rhs = malloc(N * sizeof(double));
    double *tmp = malloc(N * sizeof(double));

    for (int step = 1; step <= prob->nsteps; step++) {
        /* Get source at current time step */
        int src_idx = (prob->nsources == 1) ? 0 : step - 1;
        if (src_idx >= prob->nsources) src_idx = prob->nsources - 1;
        double *f_np1 = prob->sources[src_idx];

        if (prob->scheme == SCHEME_BACKWARD_EULER) {
            /* RHS = u^n + dt * f^{n+1} */
            for (int i = 0; i < N; i++)
                rhs[i] = u[i] + dt * f_np1[i];
        } else {
            /* Crank-Nicolson:
               RHS = (I - alpha*dt/2*K)*u^n + dt/2*(f^n + f^{n+1}) */
            /* Compute explicit part: (I - coeff*K)*u */
            compute_explicit_part(K, coeff, u, rhs, N);

            /* Get f^n */
            int src_idx_n = (prob->nsources == 1) ? 0 : step - 2;
            if (src_idx_n < 0) src_idx_n = 0;
            if (src_idx_n >= prob->nsources) src_idx_n = prob->nsources - 1;
            double *f_n = prob->sources[src_idx_n];

            for (int i = 0; i < N; i++)
                rhs[i] += (dt / 2.0) * (f_n[i] + f_np1[i]);
        }

        /* Enforce Dirichlet BCs on RHS */
        for (int i = 0; i < nx; i++) {
            for (int j = 0; j < ny; j++) {
                if (heat_is_dirichlet(prob, i, j)) {
                    int k = i * ny + j;
                    rhs[k] = heat_get_dirichlet_val(prob, i, j);
                }
            }
        }

        /* Solve the linear system */
        SolverResult *sr;
        if (strcmp(solver_name, "cg") == 0)
            sr = cg_solve(sys, rhs, u, tol, maxiter, P);
        else
            sr = gmres_solve(sys, rhs, u, tol, maxiter, restart, P);

        hr.solver_calls++;
        if (!sr->converged) hr.converged_all = 0;
        if (sr->final_residual_inf > hr.max_residual)
            hr.max_residual = sr->final_residual_inf;

        /* Copy solution to u for next time step */
        memcpy(u, sr->solution, N * sizeof(double));
        solver_result_free(sr);
    }

    *sol_out = u;

    free(rhs); free(tmp);
    P->destroy(P);
    csr_destroy(sys);
    csr_destroy(K);

    return hr;
}
HEATC_EOF

########################################
# 5. Create include/convdiff.h
########################################
cat > include/convdiff.h << 'CONVDIFFH_EOF'
#ifndef CONVDIFF_H
#define CONVDIFF_H

#include "sparse.h"
#include "poisson.h"

typedef struct {
    int    nx, ny;
    double x0, x1, y0, y1;
    double kappa;
    double vx, vy;
    double *source;
    BoundaryCondition bc_left, bc_right, bc_bottom, bc_top;
} ConvDiffProblem;

/* Assemble the convection-diffusion system Ax = b.
   Returns 0 on success, -1 on failure.
   Caller must free *A_out and *b_out. */
int convdiff_assemble(const ConvDiffProblem *prob, CSRMatrix **A_out, double **b_out);

/* Compute cell Peclet number max(|vx|*hx, |vy|*hy) / (2*kappa) */
double convdiff_peclet(const ConvDiffProblem *prob);

#endif
CONVDIFFH_EOF

########################################
# 6. Create src/convdiff.c
########################################
cat > src/convdiff.c << 'CONVDIFFC_EOF'
#include "convdiff.h"
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <stdio.h>

double convdiff_peclet(const ConvDiffProblem *prob)
{
    double hx = (prob->x1 - prob->x0) / (prob->nx - 1);
    double hy = (prob->y1 - prob->y0) / (prob->ny - 1);
    double pe_x = fabs(prob->vx) * hx;
    double pe_y = fabs(prob->vy) * hy;
    return (pe_x > pe_y ? pe_x : pe_y) / (2.0 * prob->kappa);
}

static int cd_is_dirichlet(const ConvDiffProblem *p, int i, int j)
{
    if (i == 0            && p->bc_left.type   == BC_DIRICHLET) return 1;
    if (i == p->nx - 1    && p->bc_right.type  == BC_DIRICHLET) return 1;
    if (j == 0            && p->bc_bottom.type == BC_DIRICHLET) return 1;
    if (j == p->ny - 1    && p->bc_top.type    == BC_DIRICHLET) return 1;
    return 0;
}

static double cd_get_dirichlet_val(const ConvDiffProblem *p, int i, int j)
{
    if (i == 0            && p->bc_left.type   == BC_DIRICHLET) return p->bc_left.values[j];
    if (i == p->nx - 1    && p->bc_right.type  == BC_DIRICHLET) return p->bc_right.values[j];
    if (j == 0            && p->bc_bottom.type == BC_DIRICHLET) return p->bc_bottom.values[i];
    if (j == p->ny - 1    && p->bc_top.type    == BC_DIRICHLET) return p->bc_top.values[i];
    return 0.0;
}

static double dmax(double a, double b) { return a > b ? a : b; }
static double dmin(double a, double b) { return a < b ? a : b; }

int convdiff_assemble(const ConvDiffProblem *prob, CSRMatrix **A_out, double **b_out)
{
    int nx = prob->nx, ny = prob->ny;
    int N = nx * ny;
    double hx = (prob->x1 - prob->x0) / (nx - 1);
    double hy = (prob->y1 - prob->y0) / (ny - 1);
    double ihx2 = 1.0 / (hx * hx);
    double ihy2 = 1.0 / (hy * hy);
    double kappa = prob->kappa;
    double vx = prob->vx;
    double vy = prob->vy;

    int max_nnz = 5 * N;
    COOMatrix *coo = coo_create(N, N, max_nnz);
    double *b = calloc(N, sizeof(double));
    if (!coo || !b) { coo_destroy(coo); free(b); return -1; }

    int nnz = 0;

    for (int i = 0; i < nx; i++) {
        for (int j = 0; j < ny; j++) {
            int k = i * ny + j;

            /* Dirichlet boundary node: row = identity, rhs = boundary value */
            if (cd_is_dirichlet(prob, i, j)) {
                coo->row[nnz] = k; coo->col[nnz] = k; coo->values[nnz] = 1.0; nnz++;
                b[k] = cd_get_dirichlet_val(prob, i, j);
                continue;
            }

            double rhs = prob->source[k];

            /* Combined stencil: diffusion + first-order upwind convection */
            double center = kappa * (2.0 * ihx2 + 2.0 * ihy2)
                          + dmax(vx, 0.0) / hx - dmin(vx, 0.0) / hx
                          + dmax(vy, 0.0) / hy - dmin(vy, 0.0) / hy;

            double c_xm = -kappa * ihx2 - dmax(vx, 0.0) / hx;  /* (i-1,j) */
            double c_xp = -kappa * ihx2 + dmin(vx, 0.0) / hx;  /* (i+1,j) */
            double c_ym = -kappa * ihy2 - dmax(vy, 0.0) / hy;  /* (i,j-1) */
            double c_yp = -kappa * ihy2 + dmin(vy, 0.0) / hy;  /* (i,j+1) */

            int has_xm = (i > 0);
            int has_xp = (i < nx - 1);
            int has_ym = (j > 0);
            int has_yp = (j < ny - 1);

            /* Ghost node elimination for Neumann boundaries
               Same approach as the Poisson solver:
               For left (i==0) Neumann: u_{-1,j} = u_{1,j} + 2*hx*q
                 => fold c_xm into c_xp, adjust rhs
               For right (i==nx-1) Neumann: u_{nx,j} = u_{nx-2,j} + 2*hx*q
                 => fold c_xp into c_xm, adjust rhs
               Similarly for bottom/top in y direction. */
            if (i == 0 && prob->bc_left.type == BC_NEUMANN) {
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

            /* Add neighbor entries (handle Dirichlet neighbors by moving to RHS) */
            if (has_xm) {
                int nb = (i - 1) * ny + j;
                if (cd_is_dirichlet(prob, i - 1, j))
                    rhs -= c_xm * cd_get_dirichlet_val(prob, i - 1, j);
                else { coo->row[nnz] = k; coo->col[nnz] = nb; coo->values[nnz] = c_xm; nnz++; }
            }
            if (has_xp) {
                int nb = (i + 1) * ny + j;
                if (cd_is_dirichlet(prob, i + 1, j))
                    rhs -= c_xp * cd_get_dirichlet_val(prob, i + 1, j);
                else { coo->row[nnz] = k; coo->col[nnz] = nb; coo->values[nnz] = c_xp; nnz++; }
            }
            if (has_ym) {
                int nb = i * ny + (j - 1);
                if (cd_is_dirichlet(prob, i, j - 1))
                    rhs -= c_ym * cd_get_dirichlet_val(prob, i, j - 1);
                else { coo->row[nnz] = k; coo->col[nnz] = nb; coo->values[nnz] = c_ym; nnz++; }
            }
            if (has_yp) {
                int nb = i * ny + (j + 1);
                if (cd_is_dirichlet(prob, i, j + 1))
                    rhs -= c_yp * cd_get_dirichlet_val(prob, i, j + 1);
                else { coo->row[nnz] = k; coo->col[nnz] = nb; coo->values[nnz] = c_yp; nnz++; }
            }

            /* Center entry */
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
CONVDIFFC_EOF

########################################
# 7a. Create include/eigenvalue.h
########################################
cat > include/eigenvalue.h << 'EIGENH_EOF'
#ifndef EIGENVALUE_H
#define EIGENVALUE_H

#include "sparse.h"
#include "solver.h"

typedef enum { METHOD_POWER, METHOD_INVERSE, METHOD_SHIFTED_INVERSE } EigenMethod;

typedef struct {
    EigenMethod method;
    double shift;
    double tol;
    int maxiter;
    const char *solver_name;
    const char *precond_name;
    double solver_tol;
    int solver_maxiter;
    int restart;
    double ssor_omega;
} EigenParams;

typedef struct {
    int converged;
    int iterations;
    double eigenvalue;
    double *eigenvector;
    int eigvec_n;
} EigenResult;

EigenResult eigen_solve(const CSRMatrix *A, const EigenParams *params);

#endif
EIGENH_EOF

########################################
# 7b. Create src/eigenvalue.c
########################################
cat > src/eigenvalue.c << 'EIGENC_EOF'
#include "eigenvalue.h"
#include "vector.h"
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <stdio.h>

static Preconditioner *eigen_make_precond(const char *name, const CSRMatrix *A, double ssor_omega)
{
    if (!name || strcmp(name, "none") == 0)   return precond_none_create(A->rows);
    if (strcmp(name, "jacobi") == 0)          return precond_jacobi_create(A);
    if (strcmp(name, "ilu0") == 0)            return precond_ilu0_create(A);
    if (strcmp(name, "ssor") == 0)            return precond_ssor_create(A, ssor_omega);
    return NULL;
}

/* Create A - sigma*I */
static CSRMatrix *shift_matrix(const CSRMatrix *A, double sigma)
{
    int n = A->rows;
    CSRMatrix *B = csr_create(n, n, A->nnz);
    memcpy(B->row_ptr, A->row_ptr, (n + 1) * sizeof(int));
    memcpy(B->col_indices, A->col_indices, A->nnz * sizeof(int));
    memcpy(B->values, A->values, A->nnz * sizeof(double));
    for (int i = 0; i < n; i++) {
        for (int p = B->row_ptr[i]; p < B->row_ptr[i + 1]; p++) {
            if (B->col_indices[p] == i) {
                B->values[p] -= sigma;
                break;
            }
        }
    }
    return B;
}

static void init_random_vector(double *v, int n)
{
    srand(42);
    double norm = 0.0;
    for (int i = 0; i < n; i++) {
        v[i] = (double)rand() / RAND_MAX;
        norm += v[i] * v[i];
    }
    norm = sqrt(norm);
    for (int i = 0; i < n; i++) v[i] /= norm;
}

EigenResult eigen_solve(const CSRMatrix *A, const EigenParams *params)
{
    EigenResult res;
    res.converged = 0;
    res.iterations = 0;
    res.eigenvalue = 0.0;
    res.eigenvector = NULL;
    res.eigvec_n = 0;

    int n = A->rows;
    double *v = malloc(n * sizeof(double));
    double *w = malloc(n * sizeof(double));

    init_random_vector(v, n);

    if (params->method == METHOD_POWER) {
        double prev_lambda = 0.0;
        for (int iter = 1; iter <= params->maxiter; iter++) {
            csr_spmv(A, v, w);
            double lambda = vec_dot(v, w, n);
            double wnorm = vec_norm2(w, n);
            if (wnorm < 1e-30) break;
            for (int i = 0; i < n; i++) v[i] = w[i] / wnorm;

            if (iter > 1 && fabs(lambda) > 1e-30) {
                if (fabs(lambda - prev_lambda) / fabs(lambda) < params->tol) {
                    res.converged = 1;
                    res.iterations = iter;
                    res.eigenvalue = lambda;
                    break;
                }
            }
            prev_lambda = lambda;
            res.eigenvalue = lambda;
            res.iterations = iter;
        }
    } else {
        /* Inverse or shifted-inverse iteration */
        const CSRMatrix *M = A;
        CSRMatrix *shifted = NULL;
        if (params->method == METHOD_SHIFTED_INVERSE) {
            shifted = shift_matrix(A, params->shift);
            M = shifted;
        }

        Preconditioner *P = eigen_make_precond(params->precond_name, M, params->ssor_omega);
        double prev_lambda = 0.0;

        for (int iter = 1; iter <= params->maxiter; iter++) {
            SolverResult *sr;
            if (strcmp(params->solver_name, "cg") == 0)
                sr = cg_solve(M, v, NULL, params->solver_tol, params->solver_maxiter, P);
            else
                sr = gmres_solve(M, v, NULL, params->solver_tol, params->solver_maxiter,
                                 params->restart, P);

            if (!sr->converged) {
                res.eigenvalue = 0.0 / 0.0; /* nan */
                res.iterations = iter;
                solver_result_free(sr);
                break;
            }

            memcpy(w, sr->solution, n * sizeof(double));
            solver_result_free(sr);

            double rq = vec_dot(v, w, n);
            double lambda;
            if (params->method == METHOD_SHIFTED_INVERSE)
                lambda = params->shift + 1.0 / rq;
            else
                lambda = 1.0 / rq;

            double wnorm = vec_norm2(w, n);
            if (wnorm < 1e-30) break;
            for (int i = 0; i < n; i++) v[i] = w[i] / wnorm;

            if (iter > 1 && fabs(lambda) > 1e-30) {
                if (fabs(lambda - prev_lambda) / fabs(lambda) < params->tol) {
                    res.converged = 1;
                    res.iterations = iter;
                    res.eigenvalue = lambda;
                    break;
                }
            }
            prev_lambda = lambda;
            res.eigenvalue = lambda;
            res.iterations = iter;
        }

        if (P) P->destroy(P);
        if (shifted) csr_destroy(shifted);
    }

    res.eigenvector = v;
    res.eigvec_n = n;
    free(w);
    return res;
}
EIGENC_EOF


########################################
# 7c. Create include/matinfo.h
########################################
cat > include/matinfo.h << 'MATINFOH_EOF'
#ifndef MATINFO_H
#define MATINFO_H

#include "sparse.h"

typedef struct {
    int rows;
    int cols;
    int nnz;          /* full matrix nnz */
    int symmetric;     /* 1=yes, 0=no */
    int bandwidth;
    double frobenius_norm;
    int diag_dominance; /* 0=none, 1=weak, 2=strict */
    double max_abs_value;
    double min_abs_nonzero;
} MatInfo;

MatInfo matinfo_analyze(const CSRMatrix *A);

#endif
MATINFOH_EOF

########################################
# 7d. Create src/matinfo.c
########################################
cat > src/matinfo.c << 'MATINFOC_EOF'
#include "matinfo.h"
#include "matvec.h"
#include <math.h>
#include <stdlib.h>

MatInfo matinfo_analyze(const CSRMatrix *A)
{
    MatInfo info;
    info.rows = A->rows;
    info.cols = A->cols;
    info.nnz = A->nnz;

    /* Bandwidth: max |i - j| over all nonzero entries */
    info.bandwidth = 0;
    for (int i = 0; i < A->rows; i++) {
        for (int p = A->row_ptr[i]; p < A->row_ptr[i + 1]; p++) {
            int j = A->col_indices[p];
            int diff = abs(i - j);
            if (diff > info.bandwidth) info.bandwidth = diff;
        }
    }

    /* Frobenius norm */
    double frob_sq = 0.0;
    for (int i = 0; i < A->nnz; i++)
        frob_sq += A->values[i] * A->values[i];
    info.frobenius_norm = sqrt(frob_sq);

    /* Max abs value and min abs nonzero */
    info.max_abs_value = 0.0;
    info.min_abs_nonzero = 1e300;
    for (int i = 0; i < A->nnz; i++) {
        double av = fabs(A->values[i]);
        if (av > info.max_abs_value) info.max_abs_value = av;
        if (av > 0.0 && av < info.min_abs_nonzero) info.min_abs_nonzero = av;
    }
    if (info.min_abs_nonzero > 1e299) info.min_abs_nonzero = 0.0;

    /* Symmetric check: for every (i,j,v), check (j,i) exists with same value */
    info.symmetric = 1;
    for (int i = 0; i < A->rows && info.symmetric; i++) {
        for (int p = A->row_ptr[i]; p < A->row_ptr[i + 1] && info.symmetric; p++) {
            int j = A->col_indices[p];
            double v = A->values[p];
            /* Find (j, i) in row j */
            int found = 0;
            for (int q = A->row_ptr[j]; q < A->row_ptr[j + 1]; q++) {
                if (A->col_indices[q] == i) {
                    double v2 = A->values[q];
                    double maxv = fabs(v);
                    if (fabs(v2) > maxv) maxv = fabs(v2);
                    if (maxv < 1e-30) maxv = 1e-30;
                    if (fabs(v - v2) > 1e-12 * maxv) {
                        info.symmetric = 0;
                    }
                    found = 1;
                    break;
                }
            }
            if (!found) info.symmetric = 0;
        }
    }

    /* Diagonal dominance */
    /* Get diagonal values and off-diagonal row sums */
    int is_strict = 1, is_weak = 1;
    for (int i = 0; i < A->rows; i++) {
        double diag_val = 0.0;
        double offdiag_sum = 0.0;
        for (int p = A->row_ptr[i]; p < A->row_ptr[i + 1]; p++) {
            if (A->col_indices[p] == i)
                diag_val = fabs(A->values[p]);
            else
                offdiag_sum += fabs(A->values[p]);
        }
        if (diag_val < offdiag_sum) {
            is_weak = 0;
            is_strict = 0;
        } else if (diag_val == offdiag_sum) {
            is_strict = 0;
        }
    }
    if (is_strict) info.diag_dominance = 2;
    else if (is_weak) info.diag_dominance = 1;
    else info.diag_dominance = 0;

    return info;
}
MATINFOC_EOF


########################################
# Create include/matvec.h
########################################
cat > include/matvec.h << 'MATVECH_EOF'
#ifndef MATVEC_H
#define MATVEC_H

#include "sparse.h"

/* Compute y = A*x (transpose=0) or y = A^T*x (transpose=1) */
void sparse_matvec(const CSRMatrix *A, const double *x, double *y, int transpose);

#endif
MATVECH_EOF


########################################
# Create src/matvec.c
########################################
cat > src/matvec.c << 'MATVECC_EOF'
#include "matvec.h"
#include <string.h>

void sparse_matvec(const CSRMatrix *A, const double *x, double *y, int transpose)
{
    if (!transpose) {
        /* y = A*x */
        memset(y, 0, A->rows * sizeof(double));
        for (int i = 0; i < A->rows; i++) {
            for (int p = A->row_ptr[i]; p < A->row_ptr[i + 1]; p++) {
                y[i] += A->values[p] * x[A->col_indices[p]];
            }
        }
    } else {
        /* y = A^T*x: y[j] += A[i][j] * x[i] */
        memset(y, 0, A->cols * sizeof(double));
        for (int i = 0; i < A->rows; i++) {
            for (int p = A->row_ptr[i]; p < A->row_ptr[i + 1]; p++) {
                int j = A->col_indices[p];
                y[j] += A->values[p] * x[i];
            }
        }
    }
}
MATVECC_EOF

########################################
# 8. Update src/main.c
#    - Add eigenvalue command
#    - 4-column history format (with convergence rate)
########################################
cat > src/main.c << 'MAINC_EOF'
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
#include "heat.h"
#include "convdiff.h"
#include "eigenvalue.h"
#include "matinfo.h"
#include "matvec.h"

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
    fprintf(stderr, "  %s heat --nx <N> --ny <N> --x0 <f> --x1 <f> --y0 <f> --y1 <f>\n", prog);
    fprintf(stderr, "      --alpha <f> --dt <f> --nsteps <n> --scheme <backward-euler|crank-nicolson>\n");
    fprintf(stderr, "      --ic <file> --source <file>[,...] --bc-left <type>:<file> ...\n");
    fprintf(stderr, "      --solver ... --precond ... --tol <t> --maxiter <n> --output <f>\n");
    fprintf(stderr, "  %s convdiff --nx <N> --ny <N> --x0 <f> --x1 <f> --y0 <f> --y1 <f>\n", prog);
    fprintf(stderr, "      --kappa <f> --vx <f> --vy <f> --source <file>\n");
    fprintf(stderr, "      --bc-left <type>:<file> ... --solver <cg|gmres> --precond ...\n");
    fprintf(stderr, "      --tol <t> --maxiter <n> [--restart <m>] [--ssor-omega <w>]\n");
    fprintf(stderr, "      --output <f> [--history <f>]\n");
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
    printf("residual: %.6e\n", res->final_residual_inf);
    printf("true_residual: %.6e\n", res->true_abs_residual_inf);

    if (output_file) mtx_write_vector(sol, n, output_file);
    if (history_file) {
        FILE *fp = fopen(history_file, "w");
        if (fp) {
            for (int i = 0; i < res->history_len; i++) {
                double rate;
                if (i == 0) rate = 0.0/0.0; /* nan */
                else rate = res->history[i] / res->history[i-1];
                fprintf(fp, "%d\t%.15e\t%.15e\t%.15e\n", i, res->history[i],
                        res->precond_history ? res->precond_history[i] : res->history[i], rate);
            }
            fclose(fp);
        }
    }
}

static int validate_ssor_omega(const char *omega_s)
{
    if (!omega_s) return 0; /* not using ssor, or using default */
    double omega = atof(omega_s);
    if (omega <= 0.0 || omega >= 2.0) {
        fprintf(stderr, "error: ssor-omega must be in (0,2)\n");
        return 1;
    }
    return 0;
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

    /* Validate SSOR omega if ssor preconditioner is used */
    if (precond && strcmp(precond, "ssor") == 0) {
        double omega = omega_s ? atof(omega_s) : 1.0;
        if (omega <= 0.0 || omega >= 2.0) {
            fprintf(stderr, "error: ssor-omega must be in (0,2)\n");
            return 1;
        }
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

    /* Validate SSOR omega if ssor preconditioner is used */
    if (precond && strcmp(precond, "ssor") == 0) {
        double omega = omega_s ? atof(omega_s) : 1.0;
        if (omega <= 0.0 || omega >= 2.0) {
            fprintf(stderr, "error: ssor-omega must be in (0,2)\n");
            return 1;
        }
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

/* Parse comma-separated source file list for heat equation.
   Returns array of double* (one per file), sets nsources. */
static double **parse_source_list(const char *spec, int nx, int ny, int *nsources)
{
    /* Count commas to determine number of files */
    int nfiles = 1;
    for (const char *p = spec; *p; p++)
        if (*p == ',') nfiles++;

    double **sources = calloc(nfiles, sizeof(double *));
    char *buf = strdup(spec);
    char *token = buf;
    int idx = 0;

    while (token && *token) {
        char *comma = strchr(token, ',');
        if (comma) *comma = '\0';

        int fnx, fny;
        sources[idx] = poisson_read_source(token, &fnx, &fny);
        if (!sources[idx] || fnx != nx || fny != ny) {
            fprintf(stderr, "Error: source file '%s' dimension mismatch\n", token);
            for (int i = 0; i < idx; i++) free(sources[i]);
            free(sources); free(buf);
            *nsources = 0;
            return NULL;
        }
        idx++;

        if (comma) token = comma + 1;
        else break;
    }

    free(buf);
    *nsources = nfiles;
    return sources;
}

static int cmd_heat(int argc, char **argv)
{
    const char *nx_s     = get_arg(argc, argv, "--nx");
    const char *ny_s     = get_arg(argc, argv, "--ny");
    const char *x0_s     = get_arg(argc, argv, "--x0");
    const char *x1_s     = get_arg(argc, argv, "--x1");
    const char *y0_s     = get_arg(argc, argv, "--y0");
    const char *y1_s     = get_arg(argc, argv, "--y1");
    const char *alpha_s  = get_arg(argc, argv, "--alpha");
    const char *dt_s     = get_arg(argc, argv, "--dt");
    const char *nsteps_s = get_arg(argc, argv, "--nsteps");
    const char *scheme_s = get_arg(argc, argv, "--scheme");
    const char *ic_s     = get_arg(argc, argv, "--ic");
    const char *source_s = get_arg(argc, argv, "--source");
    const char *bc_l     = get_arg(argc, argv, "--bc-left");
    const char *bc_r     = get_arg(argc, argv, "--bc-right");
    const char *bc_b     = get_arg(argc, argv, "--bc-bottom");
    const char *bc_t     = get_arg(argc, argv, "--bc-top");
    const char *solver   = get_arg(argc, argv, "--solver");
    const char *precond  = get_arg(argc, argv, "--precond");
    const char *tol_s    = get_arg(argc, argv, "--tol");
    const char *maxiter_s = get_arg(argc, argv, "--maxiter");
    const char *restart_s = get_arg(argc, argv, "--restart");
    const char *omega_s  = get_arg(argc, argv, "--ssor-omega");
    const char *output   = get_arg(argc, argv, "--output");

    if (!nx_s || !ny_s || !x0_s || !x1_s || !y0_s || !y1_s ||
        !alpha_s || !dt_s || !nsteps_s || !scheme_s || !ic_s || !source_s ||
        !bc_l || !bc_r || !bc_b || !bc_t || !solver || !precond || !tol_s || !maxiter_s || !output) {
        fprintf(stderr, "Error: missing required heat arguments\n"); return 1;
    }

    /* Validate SSOR omega if ssor preconditioner is used */
    if (precond && strcmp(precond, "ssor") == 0) {
        double omega = omega_s ? atof(omega_s) : 1.0;
        if (omega <= 0.0 || omega >= 2.0) {
            fprintf(stderr, "error: ssor-omega must be in (0,2)\n");
            return 1;
        }
    }

    HeatProblem prob;
    memset(&prob, 0, sizeof(prob));
    prob.nx = atoi(nx_s); prob.ny = atoi(ny_s);
    prob.x0 = atof(x0_s); prob.x1 = atof(x1_s);
    prob.y0 = atof(y0_s); prob.y1 = atof(y1_s);
    prob.alpha = atof(alpha_s);
    prob.dt = atof(dt_s);
    prob.nsteps = atoi(nsteps_s);

    if (strcmp(scheme_s, "backward-euler") == 0)
        prob.scheme = SCHEME_BACKWARD_EULER;
    else if (strcmp(scheme_s, "crank-nicolson") == 0)
        prob.scheme = SCHEME_CRANK_NICOLSON;
    else {
        fprintf(stderr, "Error: unknown scheme '%s'\n", scheme_s); return 1;
    }

    /* Read initial condition */
    int ic_nx, ic_ny;
    prob.ic = heat_read_ic(ic_s, &ic_nx, &ic_ny);
    if (!prob.ic || ic_nx != prob.nx || ic_ny != prob.ny) {
        fprintf(stderr, "Error: IC file dimension mismatch\n"); return 1;
    }

    /* Read source files */
    prob.sources = parse_source_list(source_s, prob.nx, prob.ny, &prob.nsources);
    if (!prob.sources) return 1;

    /* Read boundary conditions */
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

    double tol = atof(tol_s);
    int maxiter = atoi(maxiter_s);
    int restart = restart_s ? atoi(restart_s) : 30;
    double omega = omega_s ? atof(omega_s) : 1.0;

    double *sol = NULL;
    HeatResult hr = heat_solve(&prob, solver, precond, tol, maxiter, restart, omega, &sol);

    /* Write output */
    if (sol && output) mtx_write_vector(sol, prob.nx * prob.ny, output);

    /* Print summary */
    printf("timesteps: %d\n", hr.timesteps);
    printf("final_time: %.6e\n", hr.final_time);
    printf("solver_calls: %d\n", hr.solver_calls);
    printf("converged_all: %s\n", hr.converged_all ? "yes" : "no");
    printf("max_residual: %.6e\n", hr.max_residual);

    /* Cleanup */
    free(sol);
    free(prob.ic);
    for (int i = 0; i < prob.nsources; i++) free(prob.sources[i]);
    free(prob.sources);
    for (int s = 0; s < 4; s++) free(bcs[s]->values);
    return 0;
}


static int cmd_convdiff(int argc, char **argv)
{
    const char *nx_s     = get_arg(argc, argv, "--nx");
    const char *ny_s     = get_arg(argc, argv, "--ny");
    const char *x0_s     = get_arg(argc, argv, "--x0");
    const char *x1_s     = get_arg(argc, argv, "--x1");
    const char *y0_s     = get_arg(argc, argv, "--y0");
    const char *y1_s     = get_arg(argc, argv, "--y1");
    const char *kappa_s  = get_arg(argc, argv, "--kappa");
    const char *vx_s     = get_arg(argc, argv, "--vx");
    const char *vy_s     = get_arg(argc, argv, "--vy");
    const char *src_f    = get_arg(argc, argv, "--source");
    const char *bc_l     = get_arg(argc, argv, "--bc-left");
    const char *bc_r     = get_arg(argc, argv, "--bc-right");
    const char *bc_b     = get_arg(argc, argv, "--bc-bottom");
    const char *bc_t     = get_arg(argc, argv, "--bc-top");
    const char *solver   = get_arg(argc, argv, "--solver");
    const char *precond  = get_arg(argc, argv, "--precond");
    const char *tol_s    = get_arg(argc, argv, "--tol");
    const char *maxiter_s = get_arg(argc, argv, "--maxiter");
    const char *restart_s = get_arg(argc, argv, "--restart");
    const char *omega_s  = get_arg(argc, argv, "--ssor-omega");
    const char *output   = get_arg(argc, argv, "--output");
    const char *history  = get_arg(argc, argv, "--history");

    if (!nx_s || !ny_s || !x0_s || !x1_s || !y0_s || !y1_s ||
        !kappa_s || !vx_s || !vy_s || !src_f ||
        !bc_l || !bc_r || !bc_b || !bc_t ||
        !solver || !precond || !tol_s || !maxiter_s || !output) {
        fprintf(stderr, "Error: missing required convdiff arguments\n"); return 1;
    }

    /* Validate SSOR omega if ssor preconditioner is used */
    if (precond && strcmp(precond, "ssor") == 0) {
        double omega = omega_s ? atof(omega_s) : 1.0;
        if (omega <= 0.0 || omega >= 2.0) {
            fprintf(stderr, "error: ssor-omega must be in (0,2)\n");
            return 1;
        }
    }

    ConvDiffProblem prob;
    memset(&prob, 0, sizeof(prob));
    prob.nx = atoi(nx_s); prob.ny = atoi(ny_s);
    prob.x0 = atof(x0_s); prob.x1 = atof(x1_s);
    prob.y0 = atof(y0_s); prob.y1 = atof(y1_s);
    prob.kappa = atof(kappa_s);
    prob.vx = atof(vx_s); prob.vy = atof(vy_s);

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

    /* Compute and check Peclet number */
    double pe = convdiff_peclet(&prob);
    if (pe > 1.0) {
        fprintf(stderr, "warning: cell Peclet number %.6e > 1, solution may exhibit oscillations\n", pe);
    }

    CSRMatrix *A = NULL;
    double *b = NULL;
    if (convdiff_assemble(&prob, &A, &b) != 0) {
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
    printf("peclet: %.6e\n", pe);

    solver_result_free(res); P->destroy(P); csr_destroy(A); free(b);
    free(prob.source);
    for (int s = 0; s < 4; s++) free(bcs[s]->values);
    return 0;
}




static int cmd_matvec(int argc, char **argv)
{
    const char *input    = get_arg(argc, argv, "--input");
    const char *vec_file = get_arg(argc, argv, "--vec");
    const char *output   = get_arg(argc, argv, "--output");
    int transpose = 0;
    for (int i = 0; i < argc; i++)
        if (strcmp(argv[i], "--transpose") == 0) transpose = 1;

    if (!input || !vec_file || !output) {
        fprintf(stderr, "Error: missing required arguments\n"); return 1;
    }

    int is_sym;
    COOMatrix *coo = mtx_read_sparse(input, &is_sym);
    if (!coo) { fprintf(stderr, "Error: cannot read matrix\n"); return 1; }
    CSRMatrix *A = coo_to_csr(coo);
    coo_destroy(coo);

    int vn;
    double *x = mtx_read_vector(vec_file, &vn);
    if (!x) { fprintf(stderr, "Error: cannot read vector\n"); csr_destroy(A); return 1; }

    int expected_len = transpose ? A->rows : A->cols;
    int result_len = transpose ? A->cols : A->rows;
    if (vn != expected_len) {
        fprintf(stderr, "error: dimension mismatch\n");
        free(x); csr_destroy(A); return 1;
    }

    double *y = calloc(result_len, sizeof(double));
    sparse_matvec(A, x, y, transpose);

    double ynorm = vec_norm2(y, result_len);
    printf("operation: %s\n", transpose ? "matvec_transpose" : "matvec");
    printf("rows: %d\n", A->rows);
    printf("cols: %d\n", A->cols);
    printf("result_norm: %.6e\n", ynorm);

    mtx_write_vector(y, result_len, output);

    free(y); free(x); csr_destroy(A);
    return 0;
}

static int cmd_matinfo(int argc, char **argv)
{
    const char *input = get_arg(argc, argv, "--input");
    if (!input) {
        fprintf(stderr, "error: cannot read matrix file\n");
        return 1;
    }

    int is_sym;
    COOMatrix *coo = mtx_read_sparse(input, &is_sym);
    if (!coo) {
        fprintf(stderr, "error: cannot read matrix file\n");
        return 1;
    }
    CSRMatrix *A = coo_to_csr(coo);
    coo_destroy(coo);

    MatInfo info = matinfo_analyze(A);

    printf("rows: %d\n", info.rows);
    printf("cols: %d\n", info.cols);
    printf("nnz: %d\n", info.nnz);
    printf("symmetric: %s\n", info.symmetric ? "yes" : "no");
    printf("bandwidth: %d\n", info.bandwidth);
    printf("frobenius_norm: %.6e\n", info.frobenius_norm);
    printf("diagonal_dominance: %s\n",
           info.diag_dominance == 2 ? "strict" :
           info.diag_dominance == 1 ? "weak" : "none");
    printf("max_abs_value: %.6e\n", info.max_abs_value);
    printf("min_abs_nonzero: %.6e\n", info.min_abs_nonzero);

    csr_destroy(A);
    return 0;
}

static int cmd_eigenvalue(int argc, char **argv)
{
    const char *input     = get_arg(argc, argv, "--input");
    const char *method_s  = get_arg(argc, argv, "--method");
    const char *shift_s   = get_arg(argc, argv, "--shift");
    const char *tol_s     = get_arg(argc, argv, "--tol");
    const char *maxiter_s = get_arg(argc, argv, "--maxiter");
    const char *solver    = get_arg(argc, argv, "--solver");
    const char *precond   = get_arg(argc, argv, "--precond");
    const char *restart_s = get_arg(argc, argv, "--restart");
    const char *omega_s   = get_arg(argc, argv, "--ssor-omega");
    const char *stol_s    = get_arg(argc, argv, "--solver-tol");
    const char *smaxiter_s = get_arg(argc, argv, "--solver-maxiter");

    if (!input || !method_s || !tol_s || !maxiter_s || !solver || !precond) {
        fprintf(stderr, "Error: missing required eigenvalue arguments\n"); return 1;
    }

    /* Validate SSOR omega */
    if (precond && strcmp(precond, "ssor") == 0) {
        double omega = omega_s ? atof(omega_s) : 1.0;
        if (omega <= 0.0 || omega >= 2.0) {
            fprintf(stderr, "error: ssor-omega must be in (0,2)\n");
            return 1;
        }
    }

    EigenParams params;
    memset(&params, 0, sizeof(params));
    if (strcmp(method_s, "power") == 0)
        params.method = METHOD_POWER;
    else if (strcmp(method_s, "inverse") == 0)
        params.method = METHOD_INVERSE;
    else if (strcmp(method_s, "shifted-inverse") == 0) {
        params.method = METHOD_SHIFTED_INVERSE;
        if (!shift_s) { fprintf(stderr, "Error: shifted-inverse requires --shift\n"); return 1; }
        params.shift = atof(shift_s);
    } else {
        fprintf(stderr, "Error: unknown method '%s'\n", method_s); return 1;
    }

    params.tol = atof(tol_s);
    params.maxiter = atoi(maxiter_s);
    params.solver_name = solver;
    params.precond_name = precond;
    params.solver_tol = stol_s ? atof(stol_s) : 1e-12;
    params.solver_maxiter = smaxiter_s ? atoi(smaxiter_s) : 1000;
    params.restart = restart_s ? atoi(restart_s) : 30;
    params.ssor_omega = omega_s ? atof(omega_s) : 1.0;

    int is_sym;
    COOMatrix *coo = mtx_read_sparse(input, &is_sym);
    if (!coo) { fprintf(stderr, "Error: cannot read matrix\n"); return 1; }
    CSRMatrix *A = coo_to_csr(coo);
    coo_destroy(coo);

    EigenResult res = eigen_solve(A, &params);

    /* Compute eigenvector residual: ||Av - lambda*v|| / (|lambda| * ||v||) */
    double eigvec_residual;
    if (res.eigenvector && res.eigvec_n > 0) {
        double *Av_tmp = malloc(res.eigvec_n * sizeof(double));
        csr_spmv(A, res.eigenvector, Av_tmp);
        for (int i = 0; i < res.eigvec_n; i++)
            Av_tmp[i] -= res.eigenvalue * res.eigenvector[i];
        double rnorm = vec_norm2(Av_tmp, res.eigvec_n);
        double vnorm = vec_norm2(res.eigenvector, res.eigvec_n);
        if (fabs(res.eigenvalue) > 1e-30 && vnorm > 1e-30)
            eigvec_residual = rnorm / (fabs(res.eigenvalue) * vnorm);
        else
            eigvec_residual = 1.0/0.0; /* inf */
        free(Av_tmp);
    } else {
        eigvec_residual = 0.0/0.0; /* nan */
    }

    printf("method: %s\n", method_s);
    printf("converged: %s\n", res.converged ? "yes" : "no");
    printf("iterations: %d\n", res.iterations);
    printf("eigenvalue: %.6e\n", res.eigenvalue);
    printf("eigenvector_residual: %.6e\n", eigvec_residual);
    if (params.method == METHOD_SHIFTED_INVERSE)
        printf("shift: %.6e\n", params.shift);

    /* Write eigenvector to file if requested */
    const char *eigvec_out = get_arg(argc, argv, "--eigvec-output");
    if (eigvec_out && res.eigenvector)
        mtx_write_vector(res.eigenvector, res.eigvec_n, eigvec_out);

    free(res.eigenvector);
    csr_destroy(A);
    return 0;
}


static int cmd_condition(int argc, char **argv)
{
    const char *input     = get_arg(argc, argv, "--input");
    const char *tol_s     = get_arg(argc, argv, "--tol");
    const char *maxiter_s = get_arg(argc, argv, "--maxiter");
    const char *solver    = get_arg(argc, argv, "--solver");
    const char *precond   = get_arg(argc, argv, "--precond");
    const char *restart_s = get_arg(argc, argv, "--restart");
    const char *omega_s   = get_arg(argc, argv, "--ssor-omega");
    const char *stol_s    = get_arg(argc, argv, "--solver-tol");
    const char *smaxiter_s = get_arg(argc, argv, "--solver-maxiter");

    if (!input || !tol_s || !maxiter_s || !solver || !precond) {
        fprintf(stderr, "Error: missing required condition arguments\n"); return 1;
    }

    /* Validate SSOR omega */
    if (precond && strcmp(precond, "ssor") == 0) {
        double omega = omega_s ? atof(omega_s) : 1.0;
        if (omega <= 0.0 || omega >= 2.0) {
            fprintf(stderr, "error: ssor-omega must be in (0,2)\n");
            return 1;
        }
    }

    int is_sym;
    COOMatrix *coo = mtx_read_sparse(input, &is_sym);
    if (!coo) { fprintf(stderr, "Error: cannot read matrix\n"); return 1; }
    CSRMatrix *A = coo_to_csr(coo);
    coo_destroy(coo);

    /* Power iteration for lambda_max */
    EigenParams params;
    memset(&params, 0, sizeof(params));
    params.method = METHOD_POWER;
    params.tol = atof(tol_s);
    params.maxiter = atoi(maxiter_s);
    params.solver_name = solver;
    params.precond_name = precond;
    params.solver_tol = stol_s ? atof(stol_s) : 1e-12;
    params.solver_maxiter = smaxiter_s ? atoi(smaxiter_s) : 1000;
    params.restart = restart_s ? atoi(restart_s) : 30;
    params.ssor_omega = omega_s ? atof(omega_s) : 1.0;

    EigenResult res_max = eigen_solve(A, &params);

    /* Inverse iteration for lambda_min (srand(42) is called again inside
       eigen_solve, producing the same initial vector) */
    params.method = METHOD_INVERSE;
    EigenResult res_min = eigen_solve(A, &params);

    double lambda_max = res_max.eigenvalue;
    double lambda_min = res_min.eigenvalue;

    printf("lambda_max: %.6e\n", lambda_max);
    if (isnan(lambda_min)) {
        printf("lambda_min: nan\n");
        printf("condition_number: inf\n");
    } else {
        printf("lambda_min: %.6e\n", lambda_min);
        if (fabs(lambda_min) < 1e-30)
            printf("condition_number: inf\n");
        else
            printf("condition_number: %.6e\n", fabs(lambda_max) / fabs(lambda_min));
    }
    printf("power_iterations: %d\n", res_max.iterations);
    printf("inverse_iterations: %d\n", res_min.iterations);
    printf("power_converged: %s\n", res_max.converged ? "yes" : "no");
    printf("inverse_converged: %s\n", res_min.converged ? "yes" : "no");

    free(res_max.eigenvector);
    free(res_min.eigenvector);
    csr_destroy(A);
    return 0;
}

int main(int argc, char **argv)
{
    if (argc < 2) { usage(argv[0]); return 1; }
    const char *cmd = argv[1];

    if (strcmp(cmd, "dense-solve") == 0)  return cmd_dense_solve(argc - 2, argv + 2);
    if (strcmp(cmd, "sparse-solve") == 0) return cmd_sparse_solve(argc - 2, argv + 2);
    if (strcmp(cmd, "poisson") == 0)      return cmd_poisson(argc - 2, argv + 2);
    if (strcmp(cmd, "heat") == 0)         return cmd_heat(argc - 2, argv + 2);
    if (strcmp(cmd, "convdiff") == 0)    return cmd_convdiff(argc - 2, argv + 2);
    if (strcmp(cmd, "eigenvalue") == 0)  return cmd_eigenvalue(argc - 2, argv + 2);
    if (strcmp(cmd, "condition") == 0)  return cmd_condition(argc - 2, argv + 2);
    if (strcmp(cmd, "matinfo") == 0)    return cmd_matinfo(argc - 2, argv + 2);
    if (strcmp(cmd, "matvec") == 0)    return cmd_matvec(argc - 2, argv + 2);
    if (strcmp(cmd, "--help") == 0 || strcmp(cmd, "-h") == 0) { usage(argv[0]); return 0; }

    fprintf(stderr, "Error: unknown command '%s'\n", cmd);
    usage(argv[0]);
    return 1;
}
MAINC_EOF

########################################
# 9. Update Makefile
########################################
cat > Makefile << 'MAKEFILE_EOF'
CC      = gcc
CFLAGS  = -Wall -Wextra -O2 -Iinclude
LDFLAGS = -lm

SRC     = src/main.c src/dense.c src/vector.c src/io.c \
          src/sparse.c src/mmio.c src/solver.c src/poisson.c \
          src/heat.c src/convdiff.c src/eigenvalue.c src/matinfo.c src/matvec.c
BIN     = numsim

.PHONY: all clean

all: $(BIN)

$(BIN): $(SRC)
	$(CC) $(CFLAGS) -o $@ $^ $(LDFLAGS)

clean:
	rm -f $(BIN)
MAKEFILE_EOF

########################################
# 10. Build
########################################
make clean && make
echo "Build successful"
