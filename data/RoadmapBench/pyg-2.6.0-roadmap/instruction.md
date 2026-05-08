# Graph Library Development Roadmap

## Overview

The library's long-term direction is to replace `SparseTensor` with a
first-class tensor-based representation for sparse graph data. `EdgeIndex`
was the first step — a 2D sparse tensor carrying COO-formatted connectivity
with optional metadata and cache facilities. The next step is `Index`: a 1D
companion that carries node assignments, cluster memberships, or any
single-axis index vector with the same metadata semantics. Once `Index` exists,
`EdgeIndex.unbind(0)` can return `Index` instances rather than plain tensors,
giving callers type-aware row and column vectors — this is the integration
point that makes the two abstractions coherent.

In parallel, several independent improvements are ready to land: new
aggregation operators, a new pooling operator, a graph normalisation utility,
heterogeneous counterparts to existing homogeneous modules, new evaluation
metrics, and minor improvements to existing convolution layers. These are
self-contained and can be implemented in any order, but `Index` should be
tackled first as it is a dependency for the `EdgeIndex` integration.

The codebase lives at `/app/torch_geometric/`. Read through it before starting
— pay attention to how similar classes and functions are structured, how modules
are exported, and the project's coding conventions.

---

## Goals

The following capabilities are planned for this release:

- **Target 1: `Index` — 1D Sparse Index Tensor**
- **Target 2: `RemoveSelfLoops` Transform**
- **Target 3: `normalize_edge_index` Utility**
- **Target 4: `VariancePreservingAggregation`**
- **Target 5: `PatchTransformerAggregation`**
- **Target 6: `LinkPredMRR` — Mean Reciprocal Rank metric**
- **Target 7: `HeteroJumpingKnowledge`**
- **Target 8: `ClusterPooling`**
- **Target 9: `EdgeIndex.unbind()` returns `Index` instances**
- **Target 10: `GATConv` / `GATv2Conv` `residual` parameter**

---

## Target 1: `Index` — 1D Sparse Index Tensor

Implement a new `Index` class in **`torch_geometric/index.py`** and export it
so that `from torch_geometric import Index` works.

`Index` is a `torch.Tensor` subclass that stores 1D integer index data together
with two optional metadata fields:

- `dim_size` (`Optional[int]`): the size of the indexed dimension (i.e. the
  number of distinct possible values).
- `is_sorted` (`bool`, default `False`): whether the indices are in
  non-decreasing order.

Study **`torch_geometric/edge_index.py`** carefully before writing any code.
`Index` should be modelled closely after `EdgeIndex` — follow the same
tensor-subclass architecture so that standard PyTorch operations on `Index`
tensors propagate metadata correctly.

### Behaviour contract

**Construction**: accepts integer dtypes only (`torch.long`, `torch.int`);
must be 1D and contiguous. Reject invalid inputs at construction time.
The constructor should accept only `data` as a positional argument; `dtype`,
`device`, `dim_size`, and `is_sorted` must be keyword-only. When the input is
already a `torch.Tensor`, passing extra positional arguments or `dtype=` /
`device=` keyword arguments must raise `TypeError`.

**Validation**: a `validate()` method checks that stored values are
non-negative, that no value exceeds `dim_size` (when set), and that
`is_sorted=True` is truthful. Returns `self` for chaining.

**Metadata access and caching**: provide a `get_indptr()` method that lazily
computes and caches the CSR pointer array (`indptr`) when `is_sorted=True`;
attempting to call `get_indptr()` on an unsorted index must raise an error.
Also provide methods to lazily compute and cache `dim_size` (from
`max(values) + 1`). An eager `fill_cache_()` method should populate both
caches at once. Provide a `dim_resize_(size: Optional[int]) -> Index` method
that resizes `dim_size` in-place: when `size` is larger, pad `indptr` with
repeated last values; when smaller, truncate `indptr`; when `None`, clear
`dim_size` (and discard the `indptr` cache). Return `self` for chaining.

**Escape hatch**: provide an `as_tensor()` method to retrieve the underlying
plain `torch.Tensor` (not an `Index` subclass).

**Sort**: provide a `sort()` method returning `(sorted_index, permutation)`;
support both ascending and descending order. After ascending sort, the
returned `Index` has `is_sorted=True`; after descending sort, `is_sorted=False`
(since `is_sorted` only tracks non-decreasing/ascending order).

**Tensor operation dispatch** — operations on `Index` tensors must behave as
follows:

| Operation | Result type | Metadata rules |
|---|---|---|
| `torch.cat([Index, Index, ...])` | `Index` | `dim_size = max(dim_sizes)`, `is_sorted = False` |
| `torch.cat([Index, Tensor, ...])` | plain `Tensor` | — |
| `clone()` / `torch.clone()` | `Index` | all metadata preserved |
| `index[:]` / `index[a:b]` | `Index` | `dim_size` and `is_sorted` preserved |
| `index[bool_mask]` | `Index` | `dim_size` and `is_sorted` preserved |
| `index[int_tensor]` | `Index` | `dim_size` preserved, `is_sorted = False` |
| `index.flip(0)` | `Index` | `dim_size` preserved, `is_sorted = False` |
| arithmetic (e.g. `index * 1`) | plain `Tensor` | — |

**`__repr__`** should render as `Index([...], dim_size=N, is_sorted=True)`
(omit optional fields when not set).

---

## Target 2: `RemoveSelfLoops` Transform

The `torch_geometric/transforms/` package contains graph transformation classes
(e.g., `AddSelfLoops`, `AddRemainingSelfLoops`). We need a new counterpart that
**removes** self-loops from a homogeneous or heterogeneous graph.

### Requirements

1. **`torch_geometric/transforms/remove_self_loops.py`** (new file):

Implement `RemoveSelfLoops(BaseTransform)` that removes self-loops from
every applicable edge store in a homogeneous or heterogeneous graph.

Behaviour:
- Self-loops are removed from each non-bipartite edge store that has an
  `edge_index`.
- Bipartite edge stores (`store.is_bipartite()`) and stores without
  `edge_index` are left unchanged.
- When the configured `attr` is present on a store, its rows are filtered
  in sync with the edge index.

Constructor: `RemoveSelfLoops(attr: str = 'edge_weight')`

- `attr`: the name of the edge attribute (e.g. `'edge_weight'`, `'edge_attr'`)
  to pass to `remove_self_loops` as `edge_attr`. Default is `'edge_weight'`.

Method:
- `forward(data: Union[Data, HeteroData]) -> Union[Data, HeteroData]`:
  applies self-loop removal to every applicable edge store and returns the
  modified data object.

`__repr__` must return `'RemoveSelfLoops()'`.

Decorate the class with `@functional_transform('remove_self_loops')` (imported
from `torch_geometric.data.datapipes`).

2. **`torch_geometric/transforms/__init__.py`**: add `from .remove_self_loops
import RemoveSelfLoops` so that `RemoveSelfLoops` is accessible as
`from torch_geometric.transforms import RemoveSelfLoops`. Also add
`'RemoveSelfLoops'` to `graph_transforms`.

---

## Target 3: `normalize_edge_index` Utility

GNN practitioners frequently need to normalise edge weights before message
passing. Currently the library has utilities like `get_laplacian` but lacks a
single convenience function for the standard row-normalisation used in GCN-like
models. Implement `normalize_edge_index`.

### Requirements

1. **`torch_geometric/utils/_normalize_edge_index.py`** (new file):

```
normalize_edge_index(
    edge_index: Tensor,
    num_nodes: Optional[int] = None,
    add_self_loops: bool = True,
    symmetric: bool = True,
) -> Tuple[Tensor, Tensor]
```

The function returns `(edge_index, edge_weight)`:

1. If `add_self_loops=True`, first add self-loops to `edge_index` using
   `torch_geometric.utils.add_self_loops`.
2. Compute per-node degree for the source nodes (row indices).
3. If `symmetric=True`: apply symmetric normalization
   D^{-1/2} · A · D^{-1/2}, i.e. `edge_weight[i] = deg[src]^{-0.5} *
   deg[dst]^{-0.5}`.
4. If `symmetric=False`: apply asymmetric normalization D^{-1} · A, i.e.
   `edge_weight[i] = deg[src]^{-1}`.
5. Replace any `inf` values in the degree-based coefficients with 0 (to handle
   isolated nodes).

The returned `edge_weight` values must satisfy `0 ≤ weight ≤ 1`.

2. **`torch_geometric/utils/__init__.py`**: add
`from ._normalize_edge_index import normalize_edge_index` and include
`'normalize_edge_index'` in `__all__`.

---

## Target 4: `VariancePreservingAggregation`

The `torch_geometric/nn/aggr/` package contains aggregation operators used in
graph neural networks. Add a new aggregation class that preserves variance.

### Requirements

1. **`torch_geometric/nn/aggr/variance_preserving.py`** (new file):

Implement `VariancePreservingAggregation(Aggregation)` that computes:

```
out[i] = sqrt(|mean_aggr(x, i)| * |sum_aggr(x, i)|) * sign(sum_aggr(x, i))
```

In other words, for each target node `i`:
- Compute the **mean** and **sum** of its source embeddings
- Return `sqrt(|mean| * |sum|) * sign(sum)` element-wise

The constructor takes no arguments. `__repr__` returns
`'VariancePreservingAggregation()'`.

Also, update `torch_geometric/nn/aggr/base.py`: the `reduce` method of the
`Aggregation` base class must also support negative `dim` values (e.g.,
`dim=-1`). Currently it does not handle this correctly.

2. **`torch_geometric/nn/aggr/__init__.py`**: add the import and export for
`VariancePreservingAggregation`.

---

## Target 5: `PatchTransformerAggregation`

Add another new aggregation class that uses a transformer over fixed-size
patches of the node neighbourhood.

### Requirements

1. **`torch_geometric/nn/aggr/patch_transformer.py`** (new file):

Implement `PatchTransformerAggregation(Aggregation)` with signature:

```python
PatchTransformerAggregation(
    in_channels: int,
    out_channels: int,
    patch_size: int,
    hidden_channels: int = 128,
    num_transformer_blocks: int = 1,
    heads: int = 1,
    dropout: float = 0.0,
    aggr: Union[str, List[str]] = 'sum',
)
```

The aggregation takes a variable-length neighbourhood for each target node,
divides it into fixed-size patches (padding with zeros as needed), processes
the patches through a stack of Transformer encoder layers, then reduces the
patch-level outputs into a single vector per node using the configured inner
aggregation statistics (e.g. `'sum'`). A final linear layer projects the
result to `out_channels`.

`reset_parameters()` must reset all learnable sub-modules.

`__repr__` returns `'PatchTransformerAggregation({in}, {out}, patch_size={p})'`.

2. **`torch_geometric/nn/aggr/__init__.py`**: add the import and export for
`PatchTransformerAggregation`.

---

## Target 6: `LinkPredMRR` — Mean Reciprocal Rank metric

The `torch_geometric/metrics/` package already contains link prediction metrics
(Precision, Recall, F1, MAP, NDCG). Add one more: MRR (Mean Reciprocal Rank).

### Requirements

1. **`torch_geometric/metrics/link_pred.py`** (modify existing file, add class):

Implement `LinkPredMRR(LinkPredMetric)` with:

```python
def _compute(self, pred_isin_mat: Tensor, y_count: Tensor) -> Tensor:
```

For each query, find the rank of the **first** correctly predicted item and
return `1 / rank`. If no prediction is correct, return `0`.

2. **`torch_geometric/metrics/__init__.py`**: add `LinkPredMRR` to the import and
to `link_pred_metrics`.

---

## Target 7: `HeteroJumpingKnowledge`

The library has a `JumpingKnowledge` aggregation module for homogeneous graphs.
Add a heterogeneous version.

### Requirements

1. **`torch_geometric/nn/models/jumping_knowledge.py`** (modify existing file):

Implement `HeteroJumpingKnowledge(torch.nn.Module)` with:

```python
def __init__(self, types: List[str], mode: str,
             channels: Optional[int] = None,
             num_layers: Optional[int] = None) -> None
def reset_parameters(self) -> None
def forward(self, xs_dict: Dict[str, List[Tensor]]) -> Dict[str, Tensor]
```

The module wraps the existing `JumpingKnowledge` to work on heterogeneous
graphs. It maintains one JK aggregation instance per node type. `forward`
applies each per-type JK module to its corresponding list of layer
embeddings and returns the result as a dict.

`__repr__` must include the mode, e.g. `'HeteroJumpingKnowledge(mode=cat)'`.

2. **`torch_geometric/nn/models/__init__.py`**: add `HeteroJumpingKnowledge` to
the import line and to `__all__`.

---

## Target 8: `ClusterPooling`

Add a new edge-based graph pooling operator.

### Requirements

1. **`torch_geometric/nn/pool/cluster_pool.py`** (new file):

Implement `ClusterPooling(torch.nn.Module)` with:

```python
def __init__(self, in_channels: int, edge_score_method: str = 'tanh',
             dropout: float = 0.0, threshold: Optional[float] = None)
def reset_parameters(self)
def forward(self, x, edge_index, batch) -> Tuple[Tensor, Tensor, Tensor, UnpoolInfo]
```

The operator works by:
- Scoring each edge based on its endpoint features
- Applying the chosen activation (`tanh`, `sigmoid`, or `log_softmax`) to the
  scores
- Contracting high-scoring edges to form clusters, then merging node features
  within each cluster and remapping edges to the new pooled graph

The edge scoring, clustering, and remapping logic should produce a valid
smaller graph that preserves batch structure.

Also define `UnpoolInfo(NamedTuple)` with fields `edge_index`, `cluster`, `batch`.

`__repr__` returns `'ClusterPooling({in_channels})'`.

2. **`torch_geometric/nn/pool/__init__.py`**: add `from .cluster_pool import ClusterPooling`
and `'ClusterPooling'` to `__all__`.

---

## Target 9: `EdgeIndex.unbind()` returns `Index` instances

With `Index` implemented, update `EdgeIndex` so that the unbind dispatch
integrates the two abstractions.

### Requirements

1. **`torch_geometric/edge_index.py`** (modify existing file):

Add an `unbind` dispatch for `EdgeIndex` such that:

- `edge_index.unbind(0)` returns a tuple of two `Index` instances (one per
  row), each with `dim_size` set from the `EdgeIndex` sparse size and
  `is_sorted` set appropriately from the `EdgeIndex.sort_order`.
- `edge_index.unbind(1)` (or other dims) returns plain tensors as before.

2. **`torch_geometric/__init__.py`**: `Index` must already be importable as
`from torch_geometric import Index` (done in Target 1).

---

## Target 10: `GATConv` / `GATv2Conv` `residual` parameter

Add optional residual connections to the graph attention convolution layers.

### Requirements

1. **`torch_geometric/nn/conv/gat_conv.py`** (modify existing file):

Add a `residual: bool = False` parameter to `GATConv.__init__`. When
`residual=True`:
- Create `self.res = Linear(in_channels, heads * out_channels, bias=False)`
  (or use `in_channels[0]` if `in_channels` is a tuple).
- In `forward`, add `self.res(x_src)` to the output before returning.
- `reset_parameters` must also call `self.res.reset_parameters()`.

When `residual=False`, `self.res` must not exist (the attribute should be
absent — tests check `hasattr(conv, 'res')`).

2. **`torch_geometric/nn/conv/gatv2_conv.py`** (modify existing file):

Apply the same `residual` parameter and `self.res` logic to `GATv2Conv`.

---

## Completion Criteria

- All new classes and functions importable from their documented paths
- `from torch_geometric import Index` works (without circular import)
- `from torch_geometric.transforms import RemoveSelfLoops` works
- `from torch_geometric.utils import normalize_edge_index` works
- `from torch_geometric.nn import VariancePreservingAggregation` works
- `from torch_geometric.nn import PatchTransformerAggregation` works
- `from torch_geometric.metrics import LinkPredMRR` works
- `from torch_geometric.nn import HeteroJumpingKnowledge` works
- `from torch_geometric.nn import ClusterPooling` works
- `EdgeIndex.unbind(0)` returns `Index` instances
- `GATConv(in, out, residual=True)` and `GATv2Conv(in, out, residual=True)` work
- Existing APIs remain unchanged (backward compatibility)
