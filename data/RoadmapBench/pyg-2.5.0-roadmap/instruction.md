# Graph Library Development Roadmap

## Overview

The library's long-term trajectory is to modernize its internal representation of graph connectivity while simultaneously broadening the kinds of tasks it can support out of the box. On the connectivity front, the existing sparse-tensor story relies on a third-party package that adds installation friction and limits the compiler's ability to optimise full models. The next step is to introduce a first-class `EdgeIndex` tensor — a 2×N integer tensor subclass that carries sparse-size metadata, sort-order bookkeeping, and cached CSR/CSC pointer arrays, all while remaining a plain `torch.Tensor` to the rest of the ecosystem. Because it implements `__torch_function__`, standard PyTorch operators preserve its metadata, and it can be compiled and scripted without special handling. `EdgeIndex` is the strategic centrepiece of this release: once every layer and utility is EdgeIndex-aware, the external sparse-tensor dependency can be retired.

In parallel, the library is expanding its evaluation toolkit to cover retrieval-based workflows — recommender systems, knowledge-graph completion, and link-prediction tasks that rank candidates rather than classify them. A new `metrics` sub-package provides the standard retrieval metrics (precision, recall, F1, MAP, NDCG) computed at a configurable top-k cutoff, with mini-batch accumulation. Together with `EdgeIndex`, this lays the groundwork for end-to-end pipelines that run entirely within a single install.

Beyond these two pillars, several self-contained improvements round out the release: new graph and motif generators for explainability research, diffusion-noise-schedule utilities for generative graph modelling, temporal-data convenience methods on the core `Data` object, and additional flexibility in the sparse cross-entropy loss. These can be tackled independently and in any order, but `EdgeIndex` should be implemented first because later releases will wire it into every message-passing layer.

---

## Goals

The following capabilities are planned for this release:

- **Target 1: EdgeIndex — A First-Class Sparse COO Tensor**
- **Target 2: Link-Prediction Retrieval Metrics**
- **Target 3: Noise Scheduler Utilities for Diffusion Models**
- **Target 4: TreeGraph and GridMotif Generators**
- **Target 5: Temporal Convenience Methods on Data**
- **Target 6: Weighted Sparse Cross-Entropy**

---

## Target 1: EdgeIndex — A First-Class Sparse COO Tensor

The library currently represents graph connectivity as a plain `[2, num_edges]` integer tensor. This loses structural information (sort order, sparsity shape, symmetry) and forces downstream code to recompute CSR/CSC pointers on every forward pass. `EdgeIndex` fixes this by subclassing `torch.Tensor` and attaching metadata that follows the tensor through slicing, flipping, concatenation, and sparse-matrix multiplication.

### Requirements

1. **`torch_geometric/edge_index.py`** (new file):

A `SortOrder` enum with values `ROW` and `COL`. A helper `set_tuple_item(values, dim, value)` that returns a new tuple with one element replaced. `dim` supports negative indexing (Python convention); out-of-range indices raise `IndexError`.

An `EdgeIndex` class that subclasses `torch.Tensor`:

- **Construction**: accepts data that resolves to a 2D integer tensor of shape `[2, num_edges]`. When `data` is already an `EdgeIndex`, its `sparse_size`, `sort_order`, and `is_undirected` are inherited as defaults (overridable by explicit keyword arguments). Keyword-only metadata: `sparse_size: Tuple[Optional[int], Optional[int]]`, `sort_order: Optional[str]` (one of `'row'`, `'col'`), `is_undirected: bool`. When `is_undirected=True` and only one dimension of `sparse_size` is given, the other is inferred to be equal. If both dimensions are explicitly provided, they must be equal; otherwise a `ValueError` is raised at construction time. Invalid dtypes (non-integer), wrong dimensionality, a shape whose first dimension is not 2, or non-contiguous data must be rejected at construction time.

- **Metadata accessors**: `sparse_size(dim=None)`, `sort_order` (property, returns `Optional[str]`), `is_sorted` / `is_sorted_by_row` / `is_sorted_by_col` (bool properties), `is_undirected` (bool property).

- **Validation**: a `validate()` method that checks indices are non-negative, within `sparse_size` bounds, sort order is truthful, and undirectedness is consistent. Returns `self`.

- **Cache management**: `fill_cache_()` eagerly computes and stores the CSR/CSC `indptr` and transpose permutation when a sort order is set. The cached attributes are: `_indptr` (the CSR or CSC pointer array), `_T_perm` (permutation to obtain the transposed edge order), `_T_index` (a `(row, col)` tuple of the transposed edge index), and `_T_indptr` (the pointer array for the transposed layout; `None` when the graph is undirected since the transpose is the same). `get_num_rows()` / `get_num_cols()` infer and cache sizes from data when not already set. When `is_undirected` is `True`, inferring one dimension also sets the other to the same value.

- **Conversions**: `as_tensor()` returns a plain `torch.Tensor` (no `EdgeIndex` wrapper). `sort_by(sort_order)` returns a `SortReturnType` named tuple with fields `values` (the sorted `EdgeIndex`) and `indices` (the permutation). Construction from `torch.sparse_coo`, `torch.sparse_csr`, and `torch.sparse_csc` tensors must recover sort order and `indptr` where applicable.

- **Tensor operations via `__torch_function__`**: `clone`, `to`, `cpu/cuda`, `share_memory_`, `contiguous` must preserve `EdgeIndex` type and metadata **when the result remains integer-typed**; converting to a non-integer dtype (e.g. `.to(torch.float)`) returns a plain `Tensor`. `flip(dims)` on dim 0 swaps row↔col and adjusts sort order and caches accordingly. `index_select` / `narrow` / `__getitem__` on the column dimension must preserve sort order and trim `indptr`. `cat` along the column dimension must adjust sparse sizes. Arithmetic (`__add__`, `__sub__` with integer scalar or 1-element integer tensor offsets) must return an `EdgeIndex` whose `sparse_size` is adjusted by adding/subtracting the scalar offset to each non-None dimension (e.g. `new_size[i] = old_size[i] ± offset`; a `None` dimension remains `None`).

- **Sparse algebra**: a `matmul` path supporting both `adj @ x` and `adj.matmul(x)` for sparse–dense matrix multiplication. Supports the reduce modes `'sum'`, `'mean'`, `'min'`, `'max'`. A `sparse_narrow(dim, start, length)` method that narrows along a sparse dimension: `dim=0` selects a range of rows, `dim=1` selects a range of columns. The returned `EdgeIndex` has indices shifted by `-start`, `sparse_size` updated to reflect the narrowed range, and `sort_order` set to match the narrowed dimension (`'row'` for `dim=0`, `'col'` for `dim=1`). When a cached `_indptr` exists for the narrowed dimension, slice it accordingly; otherwise, compute `_indptr` for the narrowed result. When `length` is 0 (empty result), `_indptr` is always set to `None` regardless of cache state.

- **Dense / sparse conversions**: `to_dense(value, ...)` returns a dense matrix, `to_sparse_coo()`, `to_sparse_csr()`, `to_sparse_csc()`, optionally accepting a value tensor. `to_sparse_csr()` requires the `EdgeIndex` to be sorted by row, and `to_sparse_csc()` requires it to be sorted by col; if the required sort order is not set, a `ValueError` is raised.

- **Serialization**: `save` / `load` via `torch.save` / `torch.load` must round-trip metadata. Works correctly inside a `DataLoader` with `num_workers >= 0`.

- **`__repr__`**: prints the underlying data with a suffix of the form `sparse_size=(..., ...), nnz=N)`, followed by optional `, sort_order='...'`, `, device=...`, and `, dtype=...` annotations only when non-default (sort_order not None, device not cpu, dtype not long).

2. **`torch_geometric/__init__.py`**: export `EdgeIndex` so it is importable as `from torch_geometric import EdgeIndex`.

---

## Target 2: Link-Prediction Retrieval Metrics

Retrieval-based evaluation is fundamental for recommender-system and knowledge-graph tasks, yet the library currently offers no retrieval metrics. This target adds a `metrics` sub-package with five standard top-k retrieval metrics that support mini-batch accumulation.

### Requirements

1. **`torch_geometric/metrics/__init__.py`** and **`torch_geometric/metrics/link_pred.py`** (new module):

An abstract `LinkPredMetric` base class (inheriting from `torchmetrics.Metric` when `torchmetrics` is installed, falling back to `torch.nn.Module` otherwise):

- Constructor takes `k: int` (must be positive).
- Internal state: `accum` (float tensor, sum-reduced) and `total` (int tensor, sum-reduced; counts the number of source nodes that have at least one ground-truth target).
- `update(pred_index_mat, edge_label_index)`: `pred_index_mat` is `[batch_size, k]` containing predicted top-k destination indices; `edge_label_index` is `[2, num_ground_truth]` in COO format. For each source node in the batch, determines which of the predicted top-k destinations are correct, delegates per-metric scoring to `_compute`, and accumulates the results into internal state.
- `compute()`: returns `accum / total` (or zero when `total == 0`).
- `reset()`: zeros state.
- `__repr__`: `'{ClassName}(k={k})'`.

Five concrete subclasses, each implementing `_compute(pred_isin_mat, y_count)`:

| Class | Formula |
|---|---|
| `LinkPredPrecision` | hits / k |
| `LinkPredRecall` | hits / y_count |
| `LinkPredF1` | harmonic mean of precision and recall |
| `LinkPredMAP` | mean of cumulative-precision at each hit position, divided by min(y_count, k) |
| `LinkPredNDCG` | DCG (log2-discounted hits) / IDCG (ideal DCG from y_count) |

Export all five classes from `torch_geometric.metrics`.

---

## Target 3: Noise Scheduler Utilities for Diffusion Models

Graph generative models based on score matching and denoising diffusion need carefully constructed noise schedules. This target adds two pure-function utilities that generate standard schedules as 1-D tensors.

### Requirements

1. **`torch_geometric/utils/noise_scheduler.py`** (new file):

`get_smld_sigma_schedule(sigma_min, sigma_max, num_scales, dtype=None, device=None)`:
Returns `num_scales` sigma values spaced logarithmically from `sigma_max` down to `sigma_min` (both inclusive).

`get_diffusion_beta_schedule(schedule_type, beta_start, beta_end, num_diffusion_timesteps, dtype=None, device=None)`:
Returns a 1-D tensor of `num_diffusion_timesteps` beta values according to `schedule_type`:
- `'linear'`: linspace from `beta_start` to `beta_end`.
- `'quadratic'`: beta values follow a quadratic curve from `beta_start` to `beta_end`.
- `'constant'`: all values equal to `beta_end`.
- `'sigmoid'`: beta values follow a sigmoid curve scaled to `[beta_start, beta_end]`.
- Any other value raises `ValueError`.

Both functions accept optional `dtype` and `device` keyword arguments.

---

## Target 4: TreeGraph and GridMotif Generators

Explainability benchmarks need synthetic graph structures with known ground-truth motifs. This target adds a tree graph generator and a grid motif generator, extending the existing generator framework.

### Requirements

1. **`torch_geometric/datasets/graph_generator/tree_graph.py`** (new file):

A standalone `tree(depth, branch=2, undirected=False, device=None)` function returning `(edge_index, depth_tensor)` where `depth_tensor[i]` is the depth of node `i`. Edges point from parent to child; when `undirected=True`, edges are made bidirectional.

A `TreeGraph(depth, branch=2, undirected=False)` class extending `GraphGenerator`. Its `__call__` returns a `Data(edge_index=..., depth=..., num_nodes=...)`. Its `__repr__` follows the format `TreeGraph(depth={depth}, branch={branch}, undirected={undirected})`.

2. **`torch_geometric/datasets/graph_generator/__init__.py`**: export `TreeGraph`.

3. **`torch_geometric/datasets/motif_generator/grid.py`** (new file):

A `GridMotif()` class extending `CustomMotif`. It represents a 3×3 grid graph (9 nodes, 24 undirected edges) with node labels `y = [0, 1, 0, 1, 2, 1, 0, 1, 0]`.

4. **`torch_geometric/datasets/motif_generator/__init__.py`**: export `GridMotif`.

---

## Target 5: Temporal Convenience Methods on Data

Working with dynamic graphs requires filtering and sorting events by timestamp. This target adds four methods to the `Data` / `BaseData` class hierarchy.

### Requirements

1. **`torch_geometric/data/data.py`** (modify existing):

On the `BaseData` class, add:

- `is_sorted_by_time() -> bool`: returns `True` when every store's `time` attribute is sorted (delegates to each store's `is_sorted_by_time()`).
- `sort_by_time() -> Self`: returns a shallow copy with each store sorted by its `time` attribute.
- `snapshot(start_time, end_time) -> Self`: returns a shallow copy keeping only events whose `time` falls in `[start_time, end_time]`.
- `up_to(end_time) -> Self`: returns a shallow copy keeping only events whose `time` is `<= end_time`.

These methods operate on `time` as an edge-level attribute and must propagate slicing to all edge-level tensors (e.g., `edge_index`, `edge_attr`). Node-level attributes remain unmodified.

---

## Target 6: Weighted Sparse Cross-Entropy

The existing `sparse_cross_entropy` utility computes a memory-efficient cross-entropy loss from sparse label indices, but treats all labels equally. This target adds per-label weighting for use-cases like class-imbalanced link prediction.

### Requirements

1. **`torch_geometric/utils/cross_entropy.py`** (modify existing):

Extend `sparse_cross_entropy(inputs, edge_label_index, edge_label_weight=None)` to accept an optional `edge_label_weight` tensor of shape `[num_labels]`. When provided, each label's contribution to the loss is multiplied by its weight before summing, and the gradient flows correctly through the custom autograd function. The weight tensor must not require gradients.

---

## Completion Criteria

- `EdgeIndex` is importable as `from torch_geometric import EdgeIndex`
- All five link-prediction metrics are importable from `torch_geometric.metrics`
- Noise-scheduler functions are importable from `torch_geometric.utils.noise_scheduler`
- `TreeGraph` and `GridMotif` are importable from their respective generator packages
- `Data` objects support `is_sorted_by_time()`, `sort_by_time()`, `snapshot()`, and `up_to()`
- `sparse_cross_entropy` accepts an optional `edge_label_weight` argument
- Existing APIs remain unchanged (backward compatibility)
