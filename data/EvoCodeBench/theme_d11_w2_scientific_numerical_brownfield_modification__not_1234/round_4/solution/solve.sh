#!/bin/bash
set -e

cd /app

cat > nlsolve.c << 'SOURCE_EOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static void error_exit(const char *msg) {
    fprintf(stderr, "error: %s\n", msg);
    exit(1);
}

typedef struct {
    int nrows, ncols, nnz;
    int *row_ptr;
    int *col_idx;
    double *values;
} CSRMatrix;

typedef struct {
    int n;
    double *data;
} Vector;

typedef struct {
    int n, nnz;
    int *row_ptr;
    int *col_idx;
    double *values;
} ICFactor;

CSRMatrix* csr_alloc(int nrows, int ncols, int nnz);
void csr_free(CSRMatrix *m);
Vector* vec_alloc(int n);
void vec_free(Vector *v);

CSRMatrix* csr_alloc(int nrows, int ncols, int nnz) {
    CSRMatrix *m = (CSRMatrix*)malloc(sizeof(CSRMatrix));
    if (!m) error_exit("memory allocation failed");
    m->nrows = nrows; m->ncols = ncols; m->nnz = nnz;
    m->row_ptr = (int*)calloc(nrows + 1, sizeof(int));
    m->col_idx = (int*)malloc(nnz * sizeof(int));
    m->values = (double*)malloc(nnz * sizeof(double));
    if (!m->row_ptr || !m->col_idx || !m->values) error_exit("memory allocation failed");
    return m;
}

void csr_free(CSRMatrix *m) {
    if (m) { free(m->row_ptr); free(m->col_idx); free(m->values); free(m); }
}

Vector* vec_alloc(int n) {
    Vector *v = (Vector*)malloc(sizeof(Vector));
    if (!v) error_exit("memory allocation failed");
    v->n = n; v->data = (double*)calloc(n, sizeof(double));
    if (!v->data) error_exit("memory allocation failed");
    return v;
}

void vec_free(Vector *v) {
    if (v) { free(v->data); free(v); }
}

typedef struct { int row, col; double val; } COOEntry;

int coo_compare(const void *a, const void *b) {
    COOEntry *ea = (COOEntry*)a, *eb = (COOEntry*)b;
    if (ea->row != eb->row) return ea->row - eb->row;
    return ea->col - eb->col;
}

CSRMatrix* read_mtx(const char *filename) {
    FILE *f = fopen(filename, "r");
    if (!f) {
        char buf[512];
        snprintf(buf, sizeof(buf), "cannot open file '%s'", filename);
        error_exit(buf);
    }
    char line[1024];
    int symmetric = 0;
    if (!fgets(line, sizeof(line), f)) { fclose(f); error_exit("empty or unreadable matrix file"); }
    if (strncmp(line, "%%MatrixMarket", 14) != 0) { fclose(f); error_exit("invalid Matrix Market header"); }
    if (strstr(line, "symmetric")) symmetric = 1;
    while (fgets(line, sizeof(line), f)) { if (line[0] != '%') break; }
    int nrows, ncols, nnz;
    if (sscanf(line, "%d %d %d", &nrows, &ncols, &nnz) != 3) { fclose(f); error_exit("invalid dimension line in matrix file"); }
    if (nrows <= 0 || ncols <= 0 || nnz < 0) { fclose(f); error_exit("invalid dimensions in matrix file"); }
    int max_entries = symmetric ? nnz * 2 : nnz;
    COOEntry *entries = (COOEntry*)malloc(max_entries * sizeof(COOEntry));
    if (!entries) { fclose(f); error_exit("memory allocation failed"); }
    int count = 0;
    int read_count = 0;
    for (int i = 0; i < nnz; i++) {
        int r, c; double v;
        if (fscanf(f, "%d %d %lf", &r, &c, &v) != 3) { free(entries); fclose(f); error_exit("non-numeric or missing data in matrix entry"); }
        read_count++;
        r--; c--;
        if (r < 0 || r >= nrows || c < 0 || c >= ncols) { free(entries); fclose(f); error_exit("matrix entry out of bounds"); }
        entries[count].row = r; entries[count].col = c; entries[count].val = v; count++;
        if (symmetric && r != c) {
            entries[count].row = c; entries[count].col = r; entries[count].val = v; count++;
        }
    }
    if (read_count != nnz) {
        char buf[256];
        snprintf(buf, sizeof(buf), "expected %d entries, got %d", nnz, read_count);
        free(entries);
        error_exit(buf);
    }
    {
        int extra_r, extra_c; double extra_v;
        if (fscanf(f, "%d %d %lf", &extra_r, &extra_c, &extra_v) == 3) {
            free(entries); fclose(f);
            error_exit("extra trailing data beyond declared NNZ count in matrix file");
        }
    }
    fclose(f);
    qsort(entries, count, sizeof(COOEntry), coo_compare);

    /* Merge duplicate entries: sum values with same (row, col) */
    if (count > 1) {
        int unique = 0;
        for (int i = 1; i < count; i++) {
            if (entries[i].row == entries[unique].row && entries[i].col == entries[unique].col) {
                entries[unique].val += entries[i].val;
            } else {
                unique++;
                if (unique != i) entries[unique] = entries[i];
            }
        }
        count = unique + 1;
    }

    CSRMatrix *m = csr_alloc(nrows, ncols, count);
    for (int i = 0; i < count; i++) m->row_ptr[entries[i].row + 1]++;
    for (int i = 0; i < nrows; i++) m->row_ptr[i + 1] += m->row_ptr[i];
    for (int i = 0; i < count; i++) {
        m->col_idx[i] = entries[i].col; m->values[i] = entries[i].val;
    }
    free(entries);
    return m;
}

Vector* read_vec(const char *filename) {
    FILE *f = fopen(filename, "r");
    if (!f) {
        char buf[512];
        snprintf(buf, sizeof(buf), "cannot open file '%s'", filename);
        error_exit(buf);
    }
    int n;
    if (fscanf(f, "%d", &n) != 1 || n <= 0) { fclose(f); error_exit("invalid dimension in vector file"); }
    Vector *v = vec_alloc(n);
    for (int i = 0; i < n; i++) {
        if (fscanf(f, "%lf", &v->data[i]) != 1) { fclose(f); vec_free(v); error_exit("insufficient data in vector file"); }
    }
    {
        double extra_val;
        if (fscanf(f, "%lf", &extra_val) == 1) {
            fclose(f); vec_free(v);
            error_exit("extra trailing data beyond declared dimension in vector file");
        }
    }
    fclose(f);
    return v;
}

void write_mtx(const char *filename, CSRMatrix *m) {
    FILE *f = fopen(filename, "w");
    if (!f) {
        char buf[512];
        snprintf(buf, sizeof(buf), "cannot open file '%s' for writing", filename);
        error_exit(buf);
    }
    int is_sym = 1;
    if (m->nrows != m->ncols) { is_sym = 0; }
    else {
        for (int i = 0; i < m->nrows && is_sym; i++)
            for (int j = m->row_ptr[i]; j < m->row_ptr[i+1] && is_sym; j++) {
                int col = m->col_idx[j]; double val = m->values[j];
                int found = 0;
                for (int k = m->row_ptr[col]; k < m->row_ptr[col+1]; k++)
                    if (m->col_idx[k] == i) { if (fabs(m->values[k] - val) > 1e-15) is_sym = 0; found = 1; break; }
                if (!found) is_sym = 0;
            }
    }
    if (is_sym) {
        fprintf(f, "%%%%MatrixMarket matrix coordinate real symmetric\n");
        int lt_nnz = 0;
        for (int i = 0; i < m->nrows; i++)
            for (int j = m->row_ptr[i]; j < m->row_ptr[i+1]; j++)
                if (m->col_idx[j] <= i) lt_nnz++;
        fprintf(f, "%d %d %d\n", m->nrows, m->ncols, lt_nnz);
        for (int i = 0; i < m->nrows; i++)
            for (int j = m->row_ptr[i]; j < m->row_ptr[i+1]; j++)
                if (m->col_idx[j] <= i)
                    fprintf(f, "%d %d %.15e\n", i+1, m->col_idx[j]+1, m->values[j]);
    } else {
        fprintf(f, "%%%%MatrixMarket matrix coordinate real general\n");
        fprintf(f, "%d %d %d\n", m->nrows, m->ncols, m->nnz);
        for (int i = 0; i < m->nrows; i++)
            for (int j = m->row_ptr[i]; j < m->row_ptr[i+1]; j++)
                fprintf(f, "%d %d %.15e\n", i+1, m->col_idx[j]+1, m->values[j]);
    }
    fclose(f);
}

void write_vec(const char *filename, Vector *v) {
    FILE *f = fopen(filename, "w");
    if (!f) {
        char buf[512];
        snprintf(buf, sizeof(buf), "cannot open file '%s' for writing", filename);
        error_exit(buf);
    }
    fprintf(f, "%d\n", v->n);
    for (int i = 0; i < v->n; i++) fprintf(f, "%.15e\n", v->data[i]);
    fclose(f);
}

CSRMatrix* generate_laplacian(int n) {
    int N = n * n;
    int nnz = 0;
    for (int i = 0; i < n; i++)
        for (int j = 0; j < n; j++) {
            nnz++;
            if (i > 0) nnz++; if (i < n-1) nnz++;
            if (j > 0) nnz++; if (j < n-1) nnz++;
        }
    CSRMatrix *m = csr_alloc(N, N, nnz);
    int idx = 0;
    for (int i = 0; i < n; i++)
        for (int j = 0; j < n; j++) {
            int row = i * n + j;
            m->row_ptr[row] = idx;
            if (j > 0) { m->col_idx[idx] = row - 1; m->values[idx] = -1.0; idx++; }
            if (i > 0) { m->col_idx[idx] = row - n; m->values[idx] = -1.0; idx++; }
            m->col_idx[idx] = row; m->values[idx] = 4.0; idx++;
            if (i < n-1) { m->col_idx[idx] = row + n; m->values[idx] = -1.0; idx++; }
            if (j < n-1) { m->col_idx[idx] = row + 1; m->values[idx] = -1.0; idx++; }
        }
    m->row_ptr[N] = idx;
    return m;
}

CSRMatrix* generate_laplacian3d(int n) {
    int N = n * n * n;
    int nnz = 0;
    for (int i = 0; i < n; i++)
        for (int j = 0; j < n; j++)
            for (int k = 0; k < n; k++) {
                nnz++;
                if (k > 0) nnz++; if (k < n-1) nnz++;
                if (j > 0) nnz++; if (j < n-1) nnz++;
                if (i > 0) nnz++; if (i < n-1) nnz++;
            }
    CSRMatrix *m = csr_alloc(N, N, nnz);
    int idx = 0;
    for (int i = 0; i < n; i++)
        for (int j = 0; j < n; j++)
            for (int k = 0; k < n; k++) {
                int row = i * n * n + j * n + k;
                m->row_ptr[row] = idx;
                if (k > 0) { m->col_idx[idx] = row - 1; m->values[idx] = -1.0; idx++; }
                if (j > 0) { m->col_idx[idx] = row - n; m->values[idx] = -1.0; idx++; }
                if (i > 0) { m->col_idx[idx] = row - n*n; m->values[idx] = -1.0; idx++; }
                m->col_idx[idx] = row; m->values[idx] = 6.0; idx++;
                if (i < n-1) { m->col_idx[idx] = row + n*n; m->values[idx] = -1.0; idx++; }
                if (j < n-1) { m->col_idx[idx] = row + n; m->values[idx] = -1.0; idx++; }
                if (k < n-1) { m->col_idx[idx] = row + 1; m->values[idx] = -1.0; idx++; }
            }
    m->row_ptr[N] = idx;
    return m;
}

Vector* generate_rhs(int N) {
    Vector *v = vec_alloc(N);
    for (int i = 0; i < N; i++)
        v->data[i] = sin((double)(i + 1) * M_PI / (double)(N + 1));
    return v;
}

void spmv(CSRMatrix *A, double *x, double *y) {
    for (int i = 0; i < A->nrows; i++) {
        double sum = 0.0;
        for (int j = A->row_ptr[i]; j < A->row_ptr[i+1]; j++)
            sum += A->values[j] * x[A->col_idx[j]];
        y[i] = sum;
    }
}

double dot(double *a, double *b, int n) {
    double s = 0.0;
    for (int i = 0; i < n; i++) s += a[i] * b[i];
    return s;
}

double norm2(double *a, int n) { return sqrt(dot(a, a, n)); }

void precond_apply(CSRMatrix *A, double *r, double *z, const char *precond, ICFactor *ic);

ICFactor* ic0_factor(CSRMatrix *A) {
    int n = A->nrows;
    int lt_nnz = 0;
    for (int i = 0; i < n; i++)
        for (int j = A->row_ptr[i]; j < A->row_ptr[i+1]; j++)
            if (A->col_idx[j] <= i) lt_nnz++;

    ICFactor *ic = (ICFactor*)malloc(sizeof(ICFactor));
    if (!ic) error_exit("memory allocation failed");
    ic->n = n; ic->nnz = lt_nnz;
    ic->row_ptr = (int*)calloc(n + 1, sizeof(int));
    ic->col_idx = (int*)malloc(lt_nnz * sizeof(int));
    ic->values = (double*)malloc(lt_nnz * sizeof(double));
    if (!ic->row_ptr || !ic->col_idx || !ic->values) error_exit("memory allocation failed");

    int idx = 0;
    for (int i = 0; i < n; i++) {
        ic->row_ptr[i] = idx;
        for (int j = A->row_ptr[i]; j < A->row_ptr[i+1]; j++) {
            if (A->col_idx[j] <= i) {
                ic->col_idx[idx] = A->col_idx[j];
                ic->values[idx] = A->values[j];
                idx++;
            }
        }
    }
    ic->row_ptr[n] = idx;

    for (int i = 0; i < n; i++) {
        int diag_pos = -1;
        for (int p = ic->row_ptr[i]; p < ic->row_ptr[i+1]; p++) {
            if (ic->col_idx[p] == i) { diag_pos = p; break; }
        }
        for (int p = ic->row_ptr[i]; p < ic->row_ptr[i+1]; p++) {
            int k = ic->col_idx[p];
            if (k >= i) break;
            double lkk = 0.0;
            for (int q = ic->row_ptr[k]; q < ic->row_ptr[k+1]; q++)
                if (ic->col_idx[q] == k) { lkk = ic->values[q]; break; }
            if (lkk == 0.0) error_exit("zero pivot encountered during IC(0) factorization");
            ic->values[p] /= lkk;
            double lik = ic->values[p];
            for (int q = ic->row_ptr[i]; q < ic->row_ptr[i+1]; q++) {
                int j = ic->col_idx[q];
                if (j <= k) continue;
                double ljk = 0.0;
                int found = 0;
                for (int r = ic->row_ptr[j]; r < ic->row_ptr[j+1]; r++) {
                    if (ic->col_idx[r] == k) { ljk = ic->values[r]; found = 1; break; }
                    if (ic->col_idx[r] > k) break;
                }
                if (found) {
                    ic->values[q] -= lik * ljk;
                }
            }
        }
        if (diag_pos >= 0) {
            if (ic->values[diag_pos] <= 0.0)
                error_exit("zero or negative pivot encountered during IC(0) factorization");
            ic->values[diag_pos] = sqrt(ic->values[diag_pos]);
        } else {
            error_exit("missing diagonal entry during IC(0) factorization");
        }
    }
    return ic;
}

void ic0_solve(ICFactor *ic, double *r, double *z) {
    int n = ic->n;
    double *tmp = (double*)malloc(n * sizeof(double));
    if (!tmp) error_exit("memory allocation failed");
    for (int i = 0; i < n; i++) {
        double sum = r[i];
        double diag = 1.0;
        for (int p = ic->row_ptr[i]; p < ic->row_ptr[i+1]; p++) {
            int col = ic->col_idx[p];
            if (col < i) sum -= ic->values[p] * tmp[col];
            else if (col == i) diag = ic->values[p];
        }
        tmp[i] = sum / diag;
    }
    for (int i = n - 1; i >= 0; i--) {
        double diag = 1.0;
        for (int p = ic->row_ptr[i]; p < ic->row_ptr[i+1]; p++)
            if (ic->col_idx[p] == i) { diag = ic->values[p]; break; }
        z[i] = tmp[i] / diag;
        for (int p = ic->row_ptr[i]; p < ic->row_ptr[i+1]; p++) {
            int col = ic->col_idx[p];
            if (col < i) tmp[col] -= ic->values[p] * z[i];
        }
    }
    free(tmp);
}

void ic_free(ICFactor *ic) {
    if (ic) { free(ic->row_ptr); free(ic->col_idx); free(ic->values); free(ic); }
}

void bfs_distances(CSRMatrix *A, int start, int *dist, int n) {
    for (int i = 0; i < n; i++) dist[i] = -1;
    int *queue = (int*)malloc(n * sizeof(int));
    if (!queue) error_exit("memory allocation failed");
    int head = 0, tail = 0;
    dist[start] = 0; queue[tail++] = start;
    while (head < tail) {
        int u = queue[head++];
        for (int j = A->row_ptr[u]; j < A->row_ptr[u+1]; j++) {
            int v = A->col_idx[j];
            if (dist[v] == -1) { dist[v] = dist[u] + 1; queue[tail++] = v; }
        }
    }
    free(queue);
}

int find_pseudo_peripheral(CSRMatrix *A, int seed) {
    int n = A->nrows;
    int *dist = (int*)malloc(n * sizeof(int));
    if (!dist) error_exit("memory allocation failed");
    bfs_distances(A, seed, dist, n);
    int farthest = seed, max_d = 0;
    for (int i = 0; i < n; i++)
        if (dist[i] != -1 && dist[i] > max_d) { max_d = dist[i]; farthest = i; }
    bfs_distances(A, farthest, dist, n);
    int start = farthest;
    max_d = 0;
    for (int i = 0; i < n; i++)
        if (dist[i] != -1 && dist[i] > max_d) { max_d = dist[i]; start = i; }
    free(dist);
    return start;
}

typedef struct { int node; int degree; } NodeDeg;

int nodedeg_compare(const void *a, const void *b) {
    NodeDeg *na = (NodeDeg*)a, *nb = (NodeDeg*)b;
    if (na->degree != nb->degree) return na->degree - nb->degree;
    return na->node - nb->node;
}

int* rcm_order(CSRMatrix *A) {
    int n = A->nrows;
    int *perm = (int*)malloc(n * sizeof(int));
    int *visited = (int*)calloc(n, sizeof(int));
    if (!perm || !visited) error_exit("memory allocation failed");
    int perm_idx = 0;

    int *queue = (int*)malloc(n * sizeof(int));
    if (!queue) error_exit("memory allocation failed");

    int seed = 0;
    while (seed < n) {
        /* Find the next unvisited node (lowest index) */
        while (seed < n && visited[seed]) seed++;
        if (seed >= n) break;

        /* Find pseudo-peripheral node within this component */
        int start = find_pseudo_peripheral(A, seed);

        /* BFS with degree ordering from the pseudo-peripheral start */
        int comp_start = perm_idx;
        int head = 0, tail = 0;
        visited[start] = 1; queue[tail++] = start;
        while (head < tail) {
            int u = queue[head++];
            perm[perm_idx++] = u;
            int nbr_count = 0;
            NodeDeg *nbrs = (NodeDeg*)malloc((A->row_ptr[u+1] - A->row_ptr[u]) * sizeof(NodeDeg));
            if (!nbrs) error_exit("memory allocation failed");
            for (int j = A->row_ptr[u]; j < A->row_ptr[u+1]; j++) {
                int v = A->col_idx[j];
                if (!visited[v]) {
                    int deg = A->row_ptr[v+1] - A->row_ptr[v];
                    nbrs[nbr_count].node = v; nbrs[nbr_count].degree = deg; nbr_count++;
                    visited[v] = 1;
                }
            }
            qsort(nbrs, nbr_count, sizeof(NodeDeg), nodedeg_compare);
            for (int i = 0; i < nbr_count; i++) queue[tail++] = nbrs[i].node;
            free(nbrs);
        }

        /* Reverse this component's CM ordering to get RCM */
        int comp_end = perm_idx - 1;
        while (comp_start < comp_end) {
            int tmp = perm[comp_start]; perm[comp_start] = perm[comp_end]; perm[comp_end] = tmp;
            comp_start++; comp_end--;
        }
    }
    free(queue); free(visited);

    return perm;
}

CSRMatrix* permute_matrix(CSRMatrix *A, int *perm) {
    int n = A->nrows;
    int *inv_perm = (int*)malloc(n * sizeof(int));
    if (!inv_perm) error_exit("memory allocation failed");
    for (int i = 0; i < n; i++) inv_perm[perm[i]] = i;

    COOEntry *entries = (COOEntry*)malloc(A->nnz * sizeof(COOEntry));
    if (!entries) error_exit("memory allocation failed");
    int cnt = 0;
    for (int i = 0; i < n; i++)
        for (int j = A->row_ptr[i]; j < A->row_ptr[i+1]; j++) {
            entries[cnt].row = inv_perm[i];
            entries[cnt].col = inv_perm[A->col_idx[j]];
            entries[cnt].val = A->values[j];
            cnt++;
        }
    qsort(entries, cnt, sizeof(COOEntry), coo_compare);
    CSRMatrix *P = csr_alloc(n, n, cnt);
    for (int i = 0; i < cnt; i++) P->row_ptr[entries[i].row + 1]++;
    for (int i = 0; i < n; i++) P->row_ptr[i + 1] += P->row_ptr[i];
    for (int i = 0; i < cnt; i++) { P->col_idx[i] = entries[i].col; P->values[i] = entries[i].val; }
    free(entries); free(inv_perm);
    return P;
}

void precond_apply(CSRMatrix *A, double *r, double *z, const char *precond, ICFactor *ic) {
    int n = A->nrows;
    if (strcmp(precond, "none") == 0) {
        memcpy(z, r, n * sizeof(double));
    } else if (strcmp(precond, "jacobi") == 0) {
        for (int i = 0; i < n; i++) {
            double diag = 0.0;
            for (int j = A->row_ptr[i]; j < A->row_ptr[i+1]; j++)
                if (A->col_idx[j] == i) { diag = A->values[j]; break; }
            z[i] = (diag != 0.0) ? r[i] / diag : r[i];
        }
    } else if (strcmp(precond, "ssor") == 0) {
        double omega = 1.2;
        double *tmp = (double*)calloc(n, sizeof(double));
        if (!tmp) error_exit("memory allocation failed");
        for (int i = 0; i < n; i++) {
            double diag = 0.0, sum = r[i];
            for (int j = A->row_ptr[i]; j < A->row_ptr[i+1]; j++) {
                int col = A->col_idx[j];
                if (col == i) diag = A->values[j];
                else if (col < i) sum -= A->values[j] * tmp[col];
            }
            if (diag == 0.0) { tmp[i] = 0.0; }
            else { tmp[i] = omega * sum / diag; }
        }
        for (int i = 0; i < n; i++) {
            double diag = 0.0;
            for (int j = A->row_ptr[i]; j < A->row_ptr[i+1]; j++)
                if (A->col_idx[j] == i) { diag = A->values[j]; break; }
            tmp[i] = tmp[i] * diag / omega;
        }
        for (int i = n-1; i >= 0; i--) {
            double diag = 0.0, sum = tmp[i];
            for (int j = A->row_ptr[i]; j < A->row_ptr[i+1]; j++) {
                int col = A->col_idx[j];
                if (col == i) diag = A->values[j];
                else if (col > i) sum -= A->values[j] * z[col];
            }
            if (diag == 0.0) { z[i] = 0.0; }
            else { z[i] = omega * sum / diag; }
        }
        free(tmp);
    } else if (strcmp(precond, "ic0") == 0) {
        ic0_solve(ic, r, z);
    }
}

int solve_cg(CSRMatrix *A, double *b, double *x, int n, double tol, int maxiter,
             const char *precond, double *final_rnorm, ICFactor *ic, int history) {
    double *r = (double*)calloc(n, sizeof(double));
    double *z = (double*)calloc(n, sizeof(double));
    double *p = (double*)calloc(n, sizeof(double));
    double *Ap = (double*)calloc(n, sizeof(double));
    if (!r || !z || !p || !Ap) error_exit("memory allocation failed");
    spmv(A, x, r);
    for (int i = 0; i < n; i++) r[i] = b[i] - r[i];
    double bnorm = norm2(b, n);
    if (bnorm == 0.0) bnorm = 1.0;
    precond_apply(A, r, z, precond, ic);
    memcpy(p, z, n * sizeof(double));
    double rz = dot(r, z, n);
    int iter;
    for (iter = 0; iter < maxiter; iter++) {
        double rnorm = norm2(r, n) / bnorm;
        if (history) printf("iter %d: residual = %.6e\n", iter + 1, rnorm);
        if (rnorm < tol) { *final_rnorm = rnorm; free(r); free(z); free(p); free(Ap); return iter; }
        spmv(A, p, Ap);
        double pAp = dot(p, Ap, n);
        if (pAp <= 0.0) { free(r); free(z); free(p); free(Ap); fprintf(stderr, "error: matrix is not positive definite\n"); exit(1); }
        double alpha = rz / pAp;
        for (int i = 0; i < n; i++) { x[i] += alpha * p[i]; r[i] -= alpha * Ap[i]; }
        precond_apply(A, r, z, precond, ic);
        double rz_new = dot(r, z, n);
        double beta = rz_new / rz;
        rz = rz_new;
        for (int i = 0; i < n; i++) p[i] = z[i] + beta * p[i];
    }
    *final_rnorm = norm2(r, n) / bnorm;
    free(r); free(z); free(p); free(Ap);
    return iter;
}

int solve_bicgstab(CSRMatrix *A, double *b, double *x, int n, double tol, int maxiter,
                   const char *precond, double *final_rnorm, ICFactor *ic, int history) {
    double *r = (double*)calloc(n, sizeof(double));
    double *r0 = (double*)calloc(n, sizeof(double));
    double *p = (double*)calloc(n, sizeof(double));
    double *v = (double*)calloc(n, sizeof(double));
    double *s = (double*)calloc(n, sizeof(double));
    double *t = (double*)calloc(n, sizeof(double));
    double *ph = (double*)calloc(n, sizeof(double));
    double *sh = (double*)calloc(n, sizeof(double));
    if (!r || !r0 || !p || !v || !s || !t || !ph || !sh) error_exit("memory allocation failed");
    spmv(A, x, r);
    for (int i = 0; i < n; i++) r[i] = b[i] - r[i];
    memcpy(r0, r, n * sizeof(double));
    double bnorm = norm2(b, n);
    if (bnorm == 0.0) bnorm = 1.0;
    double rho = 1.0, alpha = 1.0, omega = 1.0;
    memset(v, 0, n * sizeof(double));
    memset(p, 0, n * sizeof(double));
    int iter;
    for (iter = 0; iter < maxiter; iter++) {
        double rnorm = norm2(r, n) / bnorm;
        if (history) printf("iter %d: residual = %.6e\n", iter + 1, rnorm);
        if (rnorm < tol) {
            *final_rnorm = rnorm;
            free(r); free(r0); free(p); free(v); free(s); free(t); free(ph); free(sh);
            return iter;
        }
        double rho_new = dot(r0, r, n);
        if (fabs(rho_new) < 1e-300) { free(r); free(r0); free(p); free(v); free(s); free(t); free(ph); free(sh); fprintf(stderr, "error: BiCGSTAB numerical breakdown\n"); exit(1); }
        double beta = (rho_new / rho) * (alpha / omega);
        rho = rho_new;
        for (int i = 0; i < n; i++) p[i] = r[i] + beta * (p[i] - omega * v[i]);
        precond_apply(A, p, ph, precond, ic);
        spmv(A, ph, v);
        double r0v = dot(r0, v, n);
        if (fabs(r0v) < 1e-300) { free(r); free(r0); free(p); free(v); free(s); free(t); free(ph); free(sh); fprintf(stderr, "error: BiCGSTAB numerical breakdown\n"); exit(1); }
        alpha = rho / r0v;
        for (int i = 0; i < n; i++) s[i] = r[i] - alpha * v[i];
        double snorm = norm2(s, n) / bnorm;
        if (snorm < tol) {
            for (int i = 0; i < n; i++) x[i] += alpha * ph[i];
            *final_rnorm = snorm;
            free(r); free(r0); free(p); free(v); free(s); free(t); free(ph); free(sh);
            return iter + 1;
        }
        precond_apply(A, s, sh, precond, ic);
        spmv(A, sh, t);
        double tt = dot(t, t, n);
        omega = (tt != 0.0) ? dot(t, s, n) / tt : 0.0;
        for (int i = 0; i < n; i++) { x[i] += alpha * ph[i] + omega * sh[i]; r[i] = s[i] - omega * t[i]; }
    }
    *final_rnorm = norm2(r, n) / bnorm;
    free(r); free(r0); free(p); free(v); free(s); free(t); free(ph); free(sh);
    return iter;
}

int solve_gmres(CSRMatrix *A, double *b, double *x, int n, double tol, int maxiter,
                const char *precond, double *final_rnorm, ICFactor *ic, int do_history, int restart_m) {
    double bnorm = norm2(b, n);
    if (bnorm == 0.0) bnorm = 1.0;
    int total_iter = 0;

    /* Allocate Hessenberg matrix H[(m+1) x m], basis V[m+1][n], preconditioned Z[m][n] */
    double **V = (double**)malloc((restart_m + 1) * sizeof(double*));
    double **Z = (double**)malloc(restart_m * sizeof(double*));
    double *H = (double*)calloc((size_t)(restart_m + 1) * restart_m, sizeof(double));
    double *cs = (double*)malloc(restart_m * sizeof(double));
    double *sn = (double*)malloc(restart_m * sizeof(double));
    double *g = (double*)malloc((restart_m + 1) * sizeof(double));
    double *y = (double*)malloc(restart_m * sizeof(double));
    double *w = (double*)malloc(n * sizeof(double));
    double *r = (double*)malloc(n * sizeof(double));
    if (!V || !Z || !H || !cs || !sn || !g || !y || !w || !r)
        error_exit("memory allocation failed");
    for (int i = 0; i <= restart_m; i++) {
        V[i] = (double*)malloc(n * sizeof(double));
        if (!V[i]) error_exit("memory allocation failed");
    }
    for (int i = 0; i < restart_m; i++) {
        Z[i] = (double*)malloc(n * sizeof(double));
        if (!Z[i]) error_exit("memory allocation failed");
    }

    while (total_iter < maxiter) {
        /* Compute r = b - A*x */
        spmv(A, x, r);
        for (int i = 0; i < n; i++) r[i] = b[i] - r[i];
        double beta = norm2(r, n);
        for (int i = 0; i < n; i++) V[0][i] = r[i] / beta;

        /* Initialize RHS of least-squares */
        memset(g, 0, (restart_m + 1) * sizeof(double));
        g[0] = beta;
        memset(H, 0, (size_t)(restart_m + 1) * restart_m * sizeof(double));

        int j_final = 0; /* tracks how many Arnoldi steps completed */
        int converged_inner = 0;

        int m_eff = restart_m;
        if (m_eff > maxiter - total_iter) m_eff = maxiter - total_iter;

        for (int j = 0; j < m_eff; j++) {
            /* Arnoldi step with right preconditioning */
            /* z = M^{-1} * V[j] */
            precond_apply(A, V[j], Z[j], precond, ic);
            /* w = A * z */
            spmv(A, Z[j], w);

            /* Modified Gram-Schmidt */
            for (int i = 0; i <= j; i++) {
                double h = dot(w, V[i], n);
                H[i * restart_m + j] = h;  /* H[i][j] stored column-major-ish: H[i*m + j] */
                for (int k = 0; k < n; k++) w[k] -= h * V[i][k];
            }
            double h_jp1_j = norm2(w, n);
            H[(j + 1) * restart_m + j] = h_jp1_j;
            if (h_jp1_j > 1e-300) {
                for (int k = 0; k < n; k++) V[j + 1][k] = w[k] / h_jp1_j;
            } else {
                memset(V[j + 1], 0, n * sizeof(double));
            }

            /* Apply previous Givens rotations to new column of H */
            for (int i = 0; i < j; i++) {
                double h_i  = H[i * restart_m + j];
                double h_i1 = H[(i + 1) * restart_m + j];
                H[i * restart_m + j]       =  cs[i] * h_i + sn[i] * h_i1;
                H[(i + 1) * restart_m + j] = -sn[i] * h_i + cs[i] * h_i1;
            }

            /* Compute new Givens rotation for row j */
            {
                double h_jj  = H[j * restart_m + j];
                double h_j1j = H[(j + 1) * restart_m + j];
                double r_val = sqrt(h_jj * h_jj + h_j1j * h_j1j);
                if (r_val > 1e-300) {
                    cs[j] = h_jj / r_val;
                    sn[j] = h_j1j / r_val;
                } else {
                    cs[j] = 1.0;
                    sn[j] = 0.0;
                }
                H[j * restart_m + j] = r_val;
                H[(j + 1) * restart_m + j] = 0.0;
            }

            /* Apply new Givens rotation to RHS g */
            {
                double g_j = g[j];
                g[j]     =  cs[j] * g_j;
                g[j + 1] = -sn[j] * g_j;
            }

            total_iter++;
            double res_est = fabs(g[j + 1]) / bnorm;

            if (do_history) printf("iter %d: residual = %.6e\n", total_iter, res_est);

            j_final = j + 1;

            if (res_est < tol) {
                converged_inner = 1;
                break;
            }
        }

        /* Solve upper triangular system H * y = g (j_final equations) */
        for (int i = j_final - 1; i >= 0; i--) {
            y[i] = g[i];
            for (int k = i + 1; k < j_final; k++)
                y[i] -= H[i * restart_m + k] * y[k];
            if (fabs(H[i * restart_m + i]) > 1e-300)
                y[i] /= H[i * restart_m + i];
            else
                y[i] = 0.0;
        }

        /* Update solution: x += sum_j y[j] * Z[j] */
        for (int j = 0; j < j_final; j++)
            for (int k = 0; k < n; k++)
                x[k] += y[j] * Z[j][k];

        if (converged_inner) break;
        if (total_iter >= maxiter) break;
    }

    /* Store final residual estimate */
    {
        spmv(A, x, r);
        double res_sq = 0.0;
        for (int i = 0; i < n; i++) { double d = b[i] - r[i]; res_sq += d * d; }
        *final_rnorm = sqrt(res_sq) / bnorm;
    }

    /* Free memory */
    for (int i = 0; i <= restart_m; i++) free(V[i]);
    for (int i = 0; i < restart_m; i++) free(Z[i]);
    free(V); free(Z); free(H); free(cs); free(sn); free(g); free(y); free(w); free(r);
    return total_iter;
}

void analyze_matrix(CSRMatrix *A) {
    int n = A->nrows;
    int bandwidth = 0;
    long profile = 0;
    for (int i = 0; i < n; i++) {
        int min_col = i;
        int has_offdiag = 0;
        for (int j = A->row_ptr[i]; j < A->row_ptr[i+1]; j++) {
            int diff = abs(i - A->col_idx[j]);
            if (diff > bandwidth) bandwidth = diff;
            if (A->col_idx[j] != i) has_offdiag = 1;
            if (A->col_idx[j] < min_col) min_col = A->col_idx[j];
        }
        if (has_offdiag) profile += (i - min_col);
    }
    int is_sym = 1;
    if (A->nrows != A->ncols) { is_sym = 0; }
    else {
        for (int i = 0; i < n && is_sym; i++)
            for (int j = A->row_ptr[i]; j < A->row_ptr[i+1] && is_sym; j++) {
                int col = A->col_idx[j]; double val = A->values[j];
                int found = 0;
                for (int k = A->row_ptr[col]; k < A->row_ptr[col+1]; k++)
                    if (A->col_idx[k] == i) { if (fabs(A->values[k] - val) > 1e-15) is_sym = 0; found = 1; break; }
                if (!found) is_sym = 0;
            }
    }
    int all_strict = 1, all_weak = 1;
    for (int i = 0; i < n; i++) {
        double diag = 0.0, offsum = 0.0;
        for (int j = A->row_ptr[i]; j < A->row_ptr[i+1]; j++) {
            if (A->col_idx[j] == i) diag = fabs(A->values[j]);
            else offsum += fabs(A->values[j]);
        }
        if (diag <= offsum) all_strict = 0;
        if (diag < offsum) all_weak = 0;
    }
    const char *dd = all_strict ? "strict" : (all_weak ? "weak" : "no");

    printf("dimension: %d\n", n);
    printf("nonzeros: %d\n", A->nnz);
    printf("symmetric: %s\n", is_sym ? "yes" : "no");
    printf("bandwidth: %d\n", bandwidth);
    printf("profile: %ld\n", profile);
    printf("diag_dominant: %s\n", dd);
}

void print_usage(void) {
    fprintf(stderr, "error: invalid or incomplete arguments\n");
    exit(1);
}

int main(int argc, char *argv[]) {
    char *input_file = NULL, *rhs_file = NULL, *solver = NULL;
    char *precond = "none", *output_file = NULL, *reorder = "none";
    double tol = 1e-6; int maxiter = 10000;
    int gen_laplacian = 0, gen_laplacian3d = 0, gen_rhs = 0;
    int has_gen_laplacian = 0, has_gen_laplacian3d = 0, has_gen_rhs = 0;
    int do_analyze = 0, do_history = 0;
    int restart_m = 30, has_restart = 0;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--input") == 0 && i+1 < argc) input_file = argv[++i];
        else if (strcmp(argv[i], "--rhs") == 0 && i+1 < argc) rhs_file = argv[++i];
        else if (strcmp(argv[i], "--solver") == 0 && i+1 < argc) solver = argv[++i];
        else if (strcmp(argv[i], "--precond") == 0 && i+1 < argc) precond = argv[++i];
        else if (strcmp(argv[i], "--tol") == 0 && i+1 < argc) tol = atof(argv[++i]);
        else if (strcmp(argv[i], "--maxiter") == 0 && i+1 < argc) maxiter = atoi(argv[++i]);
        else if (strcmp(argv[i], "--generate-laplacian") == 0 && i+1 < argc) { gen_laplacian = atoi(argv[++i]); has_gen_laplacian = 1; }
        else if (strcmp(argv[i], "--generate-laplacian3d") == 0 && i+1 < argc) { gen_laplacian3d = atoi(argv[++i]); has_gen_laplacian3d = 1; }
        else if (strcmp(argv[i], "--generate-rhs") == 0 && i+1 < argc) { gen_rhs = atoi(argv[++i]); has_gen_rhs = 1; }
        else if (strcmp(argv[i], "--output") == 0 && i+1 < argc) output_file = argv[++i];
        else if (strcmp(argv[i], "--reorder") == 0 && i+1 < argc) reorder = argv[++i];
        else if (strcmp(argv[i], "--analyze") == 0) do_analyze = 1;
        else if (strcmp(argv[i], "--history") == 0) do_history = 1;
        else if (strcmp(argv[i], "--restart") == 0 && i+1 < argc) { restart_m = atoi(argv[++i]); has_restart = 1; }
    }

    int gen_count = has_gen_laplacian + has_gen_laplacian3d + has_gen_rhs;
    if (gen_count > 1) error_exit("conflicting options: cannot combine multiple generator flags");
    if (gen_count > 0 && do_analyze) error_exit("conflicting options: cannot combine generator with --analyze");
    if (gen_count > 0 && solver) error_exit("conflicting options: cannot combine generator with --solver");
    if (do_analyze && solver) error_exit("conflicting options: cannot combine --analyze with --solver");

    if (has_gen_laplacian) {
        if (gen_laplacian <= 0) error_exit("invalid size for --generate-laplacian (must be positive)");
        if (!output_file) error_exit("--generate-laplacian requires --output");
        CSRMatrix *m = generate_laplacian(gen_laplacian);
        write_mtx(output_file, m); csr_free(m); return 0;
    }
    if (has_gen_laplacian3d) {
        if (gen_laplacian3d <= 0) error_exit("invalid size for --generate-laplacian3d (must be positive)");
        if (!output_file) error_exit("--generate-laplacian3d requires --output");
        CSRMatrix *m = generate_laplacian3d(gen_laplacian3d);
        write_mtx(output_file, m); csr_free(m); return 0;
    }
    if (has_gen_rhs) {
        if (gen_rhs <= 0) error_exit("invalid size for --generate-rhs (must be positive)");
        if (!output_file) error_exit("--generate-rhs requires --output");
        Vector *v = generate_rhs(gen_rhs);
        write_vec(output_file, v); vec_free(v); return 0;
    }

    if (do_analyze) {
        if (!input_file) error_exit("--analyze requires --input");
        CSRMatrix *A = read_mtx(input_file);
        analyze_matrix(A);
        csr_free(A); return 0;
    }

    if (!input_file || !rhs_file || !solver) print_usage();

    if (strcmp(solver, "cg") != 0 && strcmp(solver, "bicgstab") != 0 && strcmp(solver, "gmres") != 0)
        error_exit("unknown solver (expected 'cg', 'bicgstab', or 'gmres')");
    if (has_restart && strcmp(solver, "gmres") != 0)
        error_exit("--restart requires --solver gmres");
    if (restart_m < 1)
        error_exit("invalid restart value");
    if (strcmp(precond, "none") != 0 && strcmp(precond, "jacobi") != 0 &&
        strcmp(precond, "ssor") != 0 && strcmp(precond, "ic0") != 0)
        error_exit("unknown preconditioner (expected 'none', 'jacobi', 'ssor', or 'ic0')");
    if (strcmp(reorder, "none") != 0 && strcmp(reorder, "rcm") != 0)
        error_exit("unknown reordering (expected 'none' or 'rcm')");

    CSRMatrix *A = read_mtx(input_file);
    Vector *b = read_vec(rhs_file);
    if (A->nrows != A->ncols) {
        char buf[256];
        snprintf(buf, sizeof(buf), "matrix is not square (%dx%d)", A->nrows, A->ncols);
        csr_free(A); vec_free(b);
        error_exit(buf);
    }
    if (A->nrows != b->n) {
        char buf[256];
        snprintf(buf, sizeof(buf), "dimension mismatch: matrix is %dx%d but RHS has %d elements", A->nrows, A->ncols, b->n);
        csr_free(A); vec_free(b);
        error_exit(buf);
    }
    int n = A->nrows;

    int *perm = NULL;
    CSRMatrix *A_work = A;
    double *b_work = b->data;
    if (strcmp(reorder, "rcm") == 0) {
        perm = rcm_order(A);
        A_work = permute_matrix(A, perm);
        b_work = (double*)malloc(n * sizeof(double));
        if (!b_work) error_exit("memory allocation failed");
        int *inv_perm = (int*)malloc(n * sizeof(int));
        if (!inv_perm) error_exit("memory allocation failed");
        for (int i = 0; i < n; i++) inv_perm[perm[i]] = i;
        for (int i = 0; i < n; i++) b_work[inv_perm[i]] = b->data[i];
        free(inv_perm);
    }

    /* Check for zero RHS: output zero solution immediately */
    double bnorm = norm2(b_work, n);
    if (bnorm == 0.0) {
        printf("solver: %s\n", solver);
        printf("preconditioner: %s\n", precond);
        printf("dimension: %d\n", n);
        printf("reordering: %s\n", reorder);
        printf("iterations: 0\n");
        printf("residual_norm: 0.000000e+00\n");
        printf("converged: yes\n");
        printf("solution:\n");
        for (int i = 0; i < n; i++) printf("x[%d] = 0.000000e+00\n", i);
        if (perm) { free(b_work); csr_free(A_work); free(perm); }
        vec_free(b); csr_free(A);
        return 0;
    }

    ICFactor *ic = NULL;
    if (strcmp(precond, "ic0") == 0) ic = ic0_factor(A_work);

    double *x = (double*)calloc(n, sizeof(double));
    if (!x) error_exit("memory allocation failed");
    double final_rnorm = 0.0;
    int iters = 0;

    if (strcmp(solver, "cg") == 0)
        iters = solve_cg(A_work, b_work, x, n, tol, maxiter, precond, &final_rnorm, ic, do_history);
    else if (strcmp(solver, "bicgstab") == 0)
        iters = solve_bicgstab(A_work, b_work, x, n, tol, maxiter, precond, &final_rnorm, ic, do_history);
    else if (strcmp(solver, "gmres") == 0)
        iters = solve_gmres(A_work, b_work, x, n, tol, maxiter, precond, &final_rnorm, ic, do_history, restart_m);

    /* Recompute true residual: ||b - A*x|| / ||b|| */
    {
        double *Ax_check = (double*)calloc(n, sizeof(double));
        if (!Ax_check) error_exit("memory allocation failed");
        spmv(A_work, x, Ax_check);
        double true_res_sq = 0.0;
        for (int i = 0; i < n; i++) {
            double d = b_work[i] - Ax_check[i];
            true_res_sq += d * d;
        }
        free(Ax_check);
        final_rnorm = sqrt(true_res_sq) / bnorm;
    }

    double *x_out = x;
    if (perm) {
        x_out = (double*)calloc(n, sizeof(double));
        if (!x_out) error_exit("memory allocation failed");
        int *inv_perm = (int*)malloc(n * sizeof(int));
        if (!inv_perm) error_exit("memory allocation failed");
        for (int i = 0; i < n; i++) inv_perm[perm[i]] = i;
        for (int i = 0; i < n; i++) x_out[i] = x[inv_perm[i]];
        free(inv_perm);
    }

    int converged = (final_rnorm < tol) ? 1 : 0;
    printf("solver: %s\n", solver);
    printf("preconditioner: %s\n", precond);
    printf("dimension: %d\n", n);
    printf("reordering: %s\n", reorder);
    printf("iterations: %d\n", iters);
    printf("residual_norm: %.6e\n", final_rnorm);
    printf("converged: %s\n", converged ? "yes" : "no");
    printf("solution:\n");
    for (int i = 0; i < n; i++) printf("x[%d] = %.6e\n", i, x_out[i]);

    if (perm) { free(x_out); free(b_work); csr_free(A_work); free(perm); }
    free(x); vec_free(b); csr_free(A);
    if (ic) ic_free(ic);
    return 0;
}
SOURCE_EOF

make clean && make
