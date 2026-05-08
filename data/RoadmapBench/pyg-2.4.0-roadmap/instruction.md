# Graph Neural Network Library Development Roadmap

## Overview

This version marks a significant step toward making the library viable for industrial-scale graph workloads while simultaneously broadening its algorithmic toolkit. The centrepiece is a new **on-disk dataset infrastructure**: a `Database` abstraction (with an SQLite backend) and an `OnDiskDataset` base class that let users store, retrieve, and iterate over graph collections that do not fit in CPU memory — a hard requirement for billion-scale molecular databases or web-scale knowledge graphs. The design mirrors the existing `InMemoryDataset` API where possible, but replaces in-memory Python lists with schema-driven SQL storage for maximum throughput.

In parallel, the model zoo receives several new components that reflect current research directions. Two new convolution layers — one for higher-order neighbourhood mixing and one for exploiting edge directionality — join a new learnable aggregation operator and a linear-time attention mechanism. Three complete model implementations round out the neural-network additions: a propagation-aware MLP that behaves as a standard MLP during training but adopts a GNN architecture at inference time; a knowledge-graph embedding model based on rotations in complex space; and a molecular fingerprint generator built on graph convolutions. These are independent of each other and of the on-disk infrastructure.

The release also delivers three new graph transforms — a graph-upsampling augmentation that inserts "slow" virtual nodes, a utility for adding only the self-loops that are missing (preserving existing ones), and a node-property–based splitting strategy for evaluating distributional-shift robustness — plus two new data primitives: a first-class `HyperGraphData` type for hypergraphs and a sparse-label cross-entropy utility for settings where the label matrix is given only by sparse indices.

---

## Goals

The following capabilities are planned for this release:

- **Target 1: On-Disk Dataset and Database Backend**
- **Target 2: New Convolution and Aggregation Layers**
- **Target 3: New Models**
- **Target 4: New Transforms**
- **Target 5: Data Extensions**

---

## Target 1: On-Disk Dataset and Database Backend

Users working with very large graph collections — molecular databases with billions of entries, for instance — cannot hold everything in memory at once. The library needs an on-disk storage layer that is transparent to the existing data-loading pipeline.

### Requirements

1. **`torch_geometric/data/database.py`** (new file):

Implement a `Database` abstract base class and a concrete `SQLiteDatabase` backend (plus a stub `RocksDatabase` that raises if the `rocksdict` package is missing).

- **`TensorInfo`** dataclass: holds a `dtype` (torch dtype) and a `size` tuple; used to describe tensor columns in a schema.
- **Schema**: a schema is either a single type (`int`, `float`, `str`, `object`, or a `TensorInfo`/`dict(dtype=..., size=...)`) for single-column storage, or a `dict` mapping column names to types for multi-column storage. The database should convert between Python/Tensor objects and the underlying SQL representation transparently.
- **`Database`** (ABC): defines `insert`, `multi_insert`, `get`, `multi_get`, `__len__`, `__repr__`, `__getitem__` (supporting integer, slice, and tensor indexing), `__setitem__`, and `close`.
- **`SQLiteDatabase(Database)`**: backed by Python's `sqlite3` module. Initialised with a filesystem `path` and a `name` (table name). `get(idx)` returns the stored object; `multi_get(indices)` returns a list. Must support both the single-schema and dict-schema modes. Data round-tripped through insert/get must be equal to the original (tensors compared element-wise). `__repr__` should show `SQLiteDatabase({num_rows})`.

2. **`torch_geometric/data/on_disk_dataset.py`** (new file):

Implement `OnDiskDataset(Dataset)` — a dataset base class that delegates storage to a `Database`.

- Constructor takes `root`, optional `transform`/`pre_filter`, `backend` (default `'sqlite'`), and `schema` (default `None`). If no `schema` is given, the database stores and retrieves complete data objects transparently. When `schema` is supplied, individual fields are stored according to their declared types for more efficient access.
- Provide `append(data_or_dict)`, `extend(data_list)`, `get(idx)`, and `multi_get(indices)` methods that proxy to the underlying database.
- `len(dataset)` should reflect the number of stored entries. Re-opening the same `root` directory must recover previously stored data.
- Subclasses may override `serialize(data)` and `deserialize(data)` hooks for custom encoding.

3. **`torch_geometric/data/__init__.py`**: export `Database`, `SQLiteDatabase`, `RocksDatabase`, and `OnDiskDataset` from this package.

---

## Target 2: New Convolution and Aggregation Layers

Several recently published GNN papers introduce operators that the library should support natively. Each is self-contained and extends an existing base class.

### Requirements

1. **`torch_geometric/nn/conv/mixhop_conv.py`** (new file):

Implement `MixHopConv(MessagePassing)` — the Mix-Hop graph convolution that concatenates representations at multiple powers of the normalised adjacency matrix.

- Constructor: `MixHopConv(in_channels, out_channels, powers=[0,1,2], add_self_loops=True, bias=True)`.
- Forward signature: `forward(x, edge_index, edge_weight=None) -> Tensor`. Output shape: `(num_nodes, len(powers) * out_channels)`. The output at each node is the concatenation of linearly-transformed features corresponding to each requested adjacency power.
- `__repr__` should show `MixHopConv({in_channels}, {out_channels}, powers={powers})`.
- Must work with both `Tensor` edge_index and `torch.sparse` CSC adjacency.

2. **`torch_geometric/nn/conv/dir_gnn_conv.py`** (new file):

Implement `DirGNNConv(torch.nn.Module)` — a generic wrapper that runs a given `MessagePassing` conv on both the original and reversed edge directions, combining via a convex weighting.

- Constructor: `DirGNNConv(conv, alpha=0.5, root_weight=True)`. Wraps a `MessagePassing` conv to handle both edge directions; optionally adds a learned root transform.
- Forward: `forward(x, edge_index) -> Tensor`. Computes `alpha * conv_out(x, flipped_edges) + (1-alpha) * conv_in(x, edge_index)`, plus root transform if enabled.
- `__repr__` shows `DirGNNConv({conv_repr}, alpha={alpha})`.
- Must support static (batched) graph input, i.e. `x` of shape `(B, N, F)`.

3. **`torch_geometric/nn/aggr/lcm.py`** (new file):

Implement `LCMAggregation(Aggregation)` — learnable commutative monoid aggregation.

- Constructor: `LCMAggregation(in_channels, out_channels, project=True)`. If `in_channels != out_channels` and `project=False`, raise `ValueError` with `"must be projected"`.
- Forward: takes `x`, `index`, plus optional `ptr`/`dim_size`/`dim`/`max_num_elements`. Optionally projects, then aggregates elements sharing the same index into a single output vector.
- `__repr__` shows `LCMAggregation({in_channels}, {out_channels}, project={project})`.

4. **`torch_geometric/nn/attention/performer.py`** and **`torch_geometric/nn/attention/__init__.py`** (new files):

Implement `PerformerAttention(torch.nn.Module)` — linear-time attention via random feature projections.

- Constructor: `PerformerAttention(channels, heads, head_channels=64, kernel=ReLU(), qkv_bias=False, attn_out_bias=True, dropout=0.0)`.
- Forward: `forward(x, mask=None) -> Tensor` where `x` has shape `(B, N, channels)` and optional `mask` has shape `(B, N)`. Returns a tensor of shape `(B, N, channels)`, matching the input shape.
- `__repr__` shows `PerformerAttention(heads={heads}, head_channels={head_channels}, kernel={kernel})`.
- Export `PerformerAttention` from `torch_geometric.nn.attention`.

5. **`torch_geometric/nn/conv/__init__.py`**: export `MixHopConv` and `DirGNNConv`.
6. **`torch_geometric/nn/aggr/__init__.py`**: export `LCMAggregation`.

---

## Target 3: New Models

Three complete model implementations address different application domains: transductive node classification, knowledge-graph completion, and molecular fingerprinting.

### Requirements

1. **`torch_geometric/nn/models/pmlp.py`** (new file):

Implement `PMLP(torch.nn.Module)` — the Propagational MLP that acts as a pure MLP during training and a GNN during evaluation.

- Constructor: `PMLP(in_channels, hidden_channels, out_channels, num_layers, dropout=0., norm=True, bias=True)`. During evaluation, applies mean neighbourhood aggregation (with self-loop) between MLP layers.
- Forward: `forward(x, edge_index=None) -> Tensor`. During training, `edge_index` is ignored (pure MLP). During evaluation, `edge_index` is required — raise `ValueError("'edge_index' needs to be present")` if missing.
- `__repr__` shows `PMLP({in_channels}, {out_channels}, num_layers={num_layers})`.

2. **`torch_geometric/nn/kge/rotate.py`** (new file):

Implement `RotatE(KGEModel)` — knowledge-graph embedding via rotations in complex space.

- Constructor: `RotatE(num_nodes, num_relations, hidden_channels, margin=1.0, sparse=False)`. Creates real and imaginary node embedding tables plus a relation-phase embedding.
- Forward: `forward(head_index, rel_type, tail_index) -> Tensor`. Scores each triple as `margin - ||h * r - t||` in complex space.
- `loss(head_index, rel_type, tail_index)`: computes binary cross-entropy between positive and negative (randomly sampled) triples.
- Inherits `loader(...)` and `test(...)` from `KGEModel`.
- `__repr__` shows `RotatE({num_nodes}, num_relations={num_relations}, hidden_channels={hidden_channels})`.

3. **`torch_geometric/nn/models/neural_fingerprint.py`** (new file):

Implement `NeuralFingerprint(torch.nn.Module)` — generates molecular fingerprints via graph convolutions.

- Constructor: `NeuralFingerprint(in_channels, hidden_channels, out_channels, num_layers)`. Uses graph convolution layers for message-passing and linear layers for fingerprint projection at each depth.
- `reset_parameters()`: resets all learnable parameters of the module.
- Forward: `forward(x, edge_index, batch=None, batch_size=None) -> Tensor`. At each graph-convolution depth, a fixed-length fingerprint vector is produced and accumulated across all depths to yield the final output. The output shape is `(batch_size, out_channels)`, where `batch_size` equals the number of distinct graphs. When `batch=None`, the entire input is treated as one graph, giving output shape `(1, out_channels)`.
- `__repr__` shows `NeuralFingerprint({in_channels}, {out_channels}, num_layers={num_layers})`.

4. **`torch_geometric/nn/models/__init__.py`**: export `PMLP` and `NeuralFingerprint`.
5. **`torch_geometric/nn/kge/__init__.py`**: export `RotatE`.

---

## Target 4: New Transforms

Three new transforms extend the library's data augmentation and data-splitting capabilities.

### Requirements

1. **`torch_geometric/transforms/half_hop.py`** (new file):

Implement `HalfHop(BaseTransform)` — a graph upsampling augmentation that inserts "slow" virtual nodes between neighbours.

- Constructor: `HalfHop(alpha=0.5, p=1.0)` where `alpha` controls feature interpolation and `p` is the probability of half-hopping each non-self-loop edge.
- Forward: for each half-hopped edge `(src, dst)`, create a slow node with features `alpha*x_src + (1-alpha)*x_dst`, then rewire edges through it: `src→slow`, `slow→dst`, `dst→slow`. The output `edge_index` is constructed by first keeping all non-half-hopped edges (self-loops and edges not selected by `p`) in their original order, then appending all `src→slow` edges, then all `slow→dst` edges, then all `dst→slow` edges (each group in the order the original edges were processed).
- Set `data.slow_node_mask` (bool tensor, `True` for slow nodes).
- Self-loops are never half-hopped.
- `__repr__` shows `HalfHop(alpha={alpha}, p={p})`.

2. **`torch_geometric/transforms/add_remaining_self_loops.py`** (new file):

Implement `AddRemainingSelfLoops(BaseTransform)` — adds self-loops only for nodes that lack them, preserving existing self-loops.

- Constructor: `AddRemainingSelfLoops(attr='edge_weight', fill_value=1.0)`.
- For homogeneous graphs: adds self-loops for nodes that do not already have one, using the existing `add_remaining_self_loops` utility.
- For heterogeneous graphs: only processes same-type edges (non-bipartite stores); cross-type edges are untouched.
- Supports `fill_value` as a float, tensor, or reduction string (`'add'`, `'mean'`, etc.).

3. **`torch_geometric/transforms/node_property_split.py`** (new file):

Implement `NodePropertySplit(BaseTransform)` — creates node-level train/val/test splits with distributional shift.

- Constructor: `NodePropertySplit(property_name, ratios, ascending=True)` where `property_name` is one of `'popularity'`, `'locality'`, or `'density'`, and `ratios` is a list of 5 floats summing to 1.0.
- Forward: computes the structural property via NetworkX, then partitions nodes into `id_train_mask`, `id_val_mask`, `id_test_mask`, `ood_val_mask`, `ood_test_mask` (all boolean tensors). The OOD nodes are those with extreme property values.
- Masks must be non-overlapping and cover all nodes.
- `__repr__` shows `NodePropertySplit({property_name})`.

4. **`torch_geometric/transforms/__init__.py`**: export `HalfHop`, `AddRemainingSelfLoops`, and `NodePropertySplit`.

---

## Target 5: Data Extensions

Two new data primitives expand the kinds of graphs and loss functions the library supports natively.

### Requirements

1. **`torch_geometric/data/hypergraph_data.py`** (new file):

Implement `HyperGraphData(Data)` — a data object for hypergraphs where each hyperedge can connect more than two nodes.

- `edge_index` has shape `[2, total_incidences]` where `edge_index[0]` holds node indices and `edge_index[1]` holds hyperedge indices.
- `num_edges` returns the number of distinct hyperedges (i.e. `edge_index[1].max() + 1`).
- `__cat_dim__('edge_index', ...)` returns `-1` (concatenate along the last dimension).
- `__inc__('edge_index', ...)` returns `tensor([[num_nodes], [num_edges]])` — ensuring correct index offsets when batching.
- `validate()` must pass on well-formed hypergraph data.
- Support `subgraph(subset)` that returns the induced hypergraph: remove hyperedges that would connect only a single node within the subset (i.e., keep hyperedges with **more than one** incident node in `subset`); relabel node indices so the output has `num_nodes == len(subset)` and node attributes are subsetted accordingly. When `subset` is a LongTensor, preserve the user-supplied order (do not sort the subset); use the mapping `subset[i]` → new index `i` for relabelling.
- Must work with `DataLoader` for batching multiple hypergraphs.

2. **`torch_geometric/utils/cross_entropy.py`** (new file):

Implement `sparse_cross_entropy(inputs, edge_label_index) -> Tensor` — a sparse-label variant of cross-entropy where the binary target matrix is given by sparse indices.

- `inputs`: a `(N, C)` float tensor of logits.
- `edge_label_index`: a `(2, M)` long tensor where each column `(i, j)` indicates that class `j` is a positive label for sample `i`.
- Returns a scalar loss: `mean_over_samples(sum_over_positive_classes(logsumexp - logit))`.
- Must compute correct gradients (both forward and backward passes must be numerically accurate).

---

## Completion Criteria

- All new classes and functions importable from their documented paths
- Existing APIs remain unchanged (backward compatibility)
- `OnDiskDataset` and `SQLiteDatabase` must persist data across re-opens
- Convolution layers must work with standard `Tensor` edge indices
- `PMLP` must behave differently in training vs. evaluation mode
- `HyperGraphData` must batch correctly via `DataLoader`
- `sparse_cross_entropy` must match `F.cross_entropy` numerically (both forward and backward)
