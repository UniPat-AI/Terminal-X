# Graph Neural Network Library Development Roadmap

## Overview

The library's aggregation mechanism has historically been scattered across ad-hoc implementations: `MessagePassing` layers each hardcode their reduction (`"add"`, `"mean"`, `"max"`), and global readout functions live in a separate `nn.glob` package with no shared abstraction. Research increasingly shows that the choice of aggregation function has a decisive impact on GNN expressiveness, and practitioners need the flexibility to swap, combine, and learn aggregation strategies without rewriting their models. The central goal of this development cycle is to introduce a **unified aggregation framework** — a first-class `Aggregation` abstraction that both message-passing convolutions and global readouts can share, ranging from simple reductions through learnable and exotic aggregators, with a `MultiAggregation` combiner that lets users stack multiple strategies together.

Alongside the aggregation overhaul, several independent but complementary improvements are ready to land. A new family of **model-level modules** addresses specific research needs: reversible GNN connections for memory-efficient deep training, masked label propagation for semi-supervised learning, an improved molecular interaction model, and a new entry in the standard GNN model zoo. Infrastructure improvements include a **dynamic batch sampler** that prevents out-of-memory failures on variable-size graphs, **graph positional encoding transforms** used by transformer-based architectures, **rooted subgraph transforms** that lift any GNN with local structure awareness, a new **graph normalization** layer, and **unbatching utilities** for decomposing batched tensors back into per-graph components.

For context on coding conventions: examine existing modules such as `torch_geometric.nn.conv` layers for message-passing patterns, `torch_geometric.nn.models.basic_gnn` for the `BasicGNN` family, and `torch_geometric.transforms` for the `BaseTransform` pattern.

---

## Goals

The following capabilities are planned for this release:

- **Target 1: Unified Aggregation Framework**
- **Target 2: GroupAddRev — Memory-Efficient Reversible GNN**
- **Target 3: MaskLabel — Masked Label Propagation**
- **Target 4: DimeNetPlusPlus — Fast Molecular Interaction Model**
- **Target 5: MeanSubtractionNorm — Graph Normalization**
- **Target 6: DynamicBatchSampler**
- **Target 7: EdgeCNN — Edge Convolution GNN Model**
- **Target 8: Positional Encoding Transforms**
- **Target 9: Rooted Subgraph Transforms**
- **Target 10: Unbatch Utilities**

---

## Target 1: Unified Aggregation Framework

Aggregation functions appear everywhere in GNNs — in message-passing reductions and in global graph readouts — yet the library currently treats them as unrelated implementations. A unified `Aggregation` abstraction lets users choose, combine, and learn aggregation strategies through a single interface.

### Requirements

1. **`torch_geometric/nn/aggr/`** (new package):

Create a new `torch_geometric.nn.aggr` package providing a hierarchy of aggregation operators. All aggregators share a common base class and forward signature.

2. **`torch_geometric/nn/aggr/base.py`** (new file):

An abstract `Aggregation` base class inheriting from `torch.nn.Module`. It defines the aggregation interface that all concrete aggregators must follow.

- The `forward` method accepts `(x, index=None, ptr=None, dim_size=None, dim=-2)` where `x` is the input tensor, `index` is a scatter index vector, `ptr` is an optional CSR-style pointer vector, `dim_size` is the output size along `dim`, and `dim` specifies the aggregation dimension (default `-2`).
- Validation: raise `ValueError` if `dim` refers to an invalid dimension (outside `-x.dim()` to `x.dim()-1` after accounting for the input tensor shape), or if both `ptr` and `dim_size` are given and they are inconsistent (i.e. `len(ptr) - 1 != dim_size`).
- Provide helper methods: `reduce(x, index, ptr, dim_size, dim, reduce)` for dispatching to scatter/segment operations; `to_dense_batch(x, index, ptr, dim_size, dim)` for converting sparse-indexed inputs to dense padded batches; `assert_index_present(index)` and `assert_two_dimensional_input(x)` for precondition checks.

3. **`torch_geometric/nn/aggr/basic.py`** (new file):

Concrete aggregation classes, each subclassing `Aggregation`:

- `SumAggregation`, `MeanAggregation`, `MaxAggregation`, `MinAggregation`: Simple reductions that delegate to `self.reduce(...)` with the appropriate reduction string.
- `MulAggregation`: Multiplicative reduction. Must use `index`-based operation; should raise `NotImplementedError` when only `ptr` is provided (scatter-free multiplication is not supported).
- `VarAggregation`, `StdAggregation`: Variance and standard deviation aggregations (computed from mean and squared deviations).
- `SoftmaxAggregation(learn=False, t=1.0, channels=1)`: Weighted sum where weights come from a softmax with temperature `t`. When `learn=True`, `t` becomes a learnable parameter. When `channels > 1`, each channel gets its own temperature parameter.
- `PowerMeanAggregation(learn=False, p=1.0, channels=1)`: Generalized power mean aggregation. When `learn=True`, `p` becomes a learnable parameter. When `channels > 1`, each channel gets its own power parameter.
- All classes must support both `index`-based and `ptr`-based invocation (except `MulAggregation` which is `index`-only).
- `__repr__` of simple aggregations returns `"{ClassName}()"`. For `SoftmaxAggregation` and `PowerMeanAggregation`, repr includes the `learn` parameter: `"{ClassName}(learn={learn})"`.

4. **`torch_geometric/nn/aggr/multi.py`** (new file):

`MultiAggregation` — combines multiple aggregators and merges their outputs.

- `__init__(aggrs, aggrs_kwargs=None, mode='cat', mode_kwargs=None)` where `aggrs` is a list of aggregation instances or string names (resolved to classes).
- Supported combine modes: `"cat"` (concatenate outputs), `"proj"` (project concatenated output via a linear layer), `"attn"` (multi-head attention combination), `"sum"`, `"mean"`, `"max"`, `"min"`, `"logsumexp"`, `"std"`, `"var"`.
- For `"proj"` mode: `mode_kwargs` must include `in_channels` and `out_channels`.
- For `"attn"` mode: `mode_kwargs` must include `in_channels`, `out_channels`, and `num_heads`.
- `"cat"` expands output dimension by the number of aggregators; all other modes keep the dimension unchanged.
- `__repr__` lists the individual aggregators and the mode.
- Provides `reset_parameters()`.

5. **`torch_geometric/nn/aggr/__init__.py`**: Export all classes listed above. They must also be importable from `torch_geometric.nn` (e.g. `from torch_geometric.nn import MeanAggregation`).

---

## Target 2: GroupAddRev — Memory-Efficient Reversible GNN

Training very deep GNNs (hundreds of layers) is limited by GPU memory that grows linearly with depth. Grouped additive reversible connections enable O(1) memory training by reconstructing intermediate activations during the backward pass instead of storing them.

### Requirements

1. **`torch_geometric/nn/models/rev_gnn.py`** (new file):

`GroupAddRev` — a wrapper module that makes any GNN convolution layer reversible.

- `__init__(conv, split_dim=-1, num_groups=None, disable=False, num_bwd_passes=1)` where `conv` is a single `nn.Module` (or `nn.ModuleList`), `num_groups` partitions features into groups for additive coupling, `disable` turns off the reversible mechanism (useful for debugging), and `num_bwd_passes` controls how many backward passes are supported for a single forward (e.g. when calling `backward(retain_graph=True)` repeatedly).
- `forward(x, *args, **kwargs)`: Applies the grouped reversible transformation to the input features, forwarding `*args` and `**kwargs` to each `conv` call. After the forward pass, the input tensor's storage is freed (i.e., `x.storage()` becomes empty), so the caller must not reuse `x`.
- `inverse(output, *args, **kwargs)`: Reconstructs the original input from the output. `torch.allclose(x_original, inverse(forward(x_original)))` should hold to within floating-point tolerance.
- When `disable=True`, forward behaves like a normal module (no memory freeing, no reversibility), and standard backpropagation is used.
- `__repr__` format: `"GroupAddRev({conv_repr}, num_groups={num_groups})"`.

2. **Expected behaviour**: after `out = rev_layer(h, edge_index)`, the input `h` has zero storage footprint. Despite this, `out.mean().backward()` must produce correct parameter gradients. When `disable=True`, storage is not freed and backward works via standard autograd.

3. **`torch_geometric/nn/models/__init__.py`**: Export `GroupAddRev` so it is importable from `torch_geometric.nn`.

---

## Target 3: MaskLabel — Masked Label Propagation

In semi-supervised node classification, label information is typically only used in the loss function. Masked label propagation injects label embeddings directly into node features during training (masking a portion to prevent information leakage), unifying message passing over both features and labels.

### Requirements

1. **`torch_geometric/nn/models/mask_label.py`** (new file):

`MaskLabel` — embeds ground-truth labels and injects them into node features.

- `__init__(num_classes, out_channels, method="add")` where `num_classes` is the number of label classes, `out_channels` matches the feature dimension, and `method` is either `"add"` or `"concat"`.
- `forward(x, y, mask)`: For nodes where `mask` is `True`, replace or augment features with learned label embeddings. Nodes where `mask` is `False` should keep their original features `x` unchanged.
  - `"add"` method: output has the same shape as `x` — label embeddings are added to features for masked nodes.
  - `"concat"` method: output has shape `(N, x.size(1) + out_channels)` — features `x` are concatenated with label embeddings (masked nodes get actual label embeddings, unmasked nodes get zeros).
- `ratio_mask(mask, ratio)` (static method): Given a boolean mask, randomly subsample it so that approximately `ratio` fraction of `True` entries remain `True`.
- `__repr__` returns `"MaskLabel()"`.

2. **`torch_geometric/nn/models/__init__.py`**: Export `MaskLabel`.

---

## Target 4: DimeNetPlusPlus — Fast Molecular Interaction Model

The existing `DimeNet` model for molecular property prediction is computationally expensive. `DimeNetPlusPlus` replaces certain interaction and output blocks with more efficient variants, achieving comparable accuracy at significantly lower computational cost.

### Requirements

1. **`torch_geometric/nn/models/dimenet.py`** (modify existing file):

Add `DimeNetPlusPlus` as a subclass of the existing `DimeNet`, along with its supporting blocks.

- `InteractionPPBlock` — a streamlined interaction block replacing `InteractionBlock`. Takes `hidden_channels`, `int_emb_size`, `basis_emb_size`, `num_spherical`, `num_radial`, `num_before_skip`, `num_after_skip`, and an activation function.
- `OutputPPBlock` — a streamlined output block replacing `OutputBlock`. Takes `num_radial`, `hidden_channels`, `out_emb_channels`, `out_channels`, `num_output_layers`, and an activation function.
- Both `InteractionPPBlock` and `OutputPPBlock` must implement a `reset_parameters()` method, consistent with the interface of the blocks they replace (`InteractionBlock` and `OutputBlock`). This is required because `DimeNet.reset_parameters()` calls `reset_parameters()` on each interaction and output block.
- `DimeNetPlusPlus(hidden_channels, out_channels, num_blocks, int_emb_size, basis_emb_size, out_emb_channels, num_spherical, num_radial, cutoff=5.0, max_num_neighbors=32, envelope_exponent=5, num_before_skip=1, num_after_skip=2, num_output_layers=3, act='swish')` — builds on `DimeNet.__init__` but swaps in `InteractionPPBlock` and `OutputPPBlock`.
- The `forward(z, pos, batch=None)` method is inherited from `DimeNet` and should work unchanged once the blocks are swapped.

2. **`torch_geometric/nn/models/__init__.py`**: Export `DimeNetPlusPlus`.

---

## Target 5: MeanSubtractionNorm — Graph Normalization

Over-smoothing in deep GCNs can be mitigated by subtracting the mean representation at each layer. This normalization shifts each node's features by the graph-level (or global) mean, keeping representations distinguishable across layers.

### Requirements

1. **`torch_geometric/nn/norm/mean_subtraction_norm.py`** (new file):

`MeanSubtractionNorm` — a parameter-free normalization module.

- `forward(x, batch=None, dim_size=None)`:
  - Without `batch`: subtracts the global mean of all rows from each row.
  - With `batch`: subtracts the per-graph mean (computed according to the batch assignment vector) from each row.
  - After normalization, the mean of the output should be approximately zero (globally or per graph).
- `__repr__` returns `"MeanSubtractionNorm()"`.

2. **`torch_geometric/nn/norm/__init__.py`**: Export `MeanSubtractionNorm`.

---

## Target 6: DynamicBatchSampler

Fixed batch sizes can cause out-of-memory errors when graphs vary widely in size. A dynamic batch sampler fills each mini-batch with a variable number of samples until a budget (maximum number of nodes or edges) is reached, ensuring predictable memory usage.

### Requirements

1. **`torch_geometric/loader/dynamic_batch_sampler.py`** (new file):

`DynamicBatchSampler` — a PyTorch `Sampler` that yields lists of indices forming variable-size batches.

- `__init__(dataset, max_num, mode='node', shuffle=False, skip_too_big=False, num_steps=None)`:
  - `dataset`: the dataset to sample from.
  - `max_num`: maximum budget per batch (number of nodes or edges).
  - `mode`: `"node"` or `"edge"` — which quantity to budget.
  - `shuffle`: whether to shuffle indices each epoch.
  - `skip_too_big`: if `True`, skip samples that individually exceed `max_num`; if `False`, include them as their own batch (with a warning).
  - `num_steps`: optional cap on the number of mini-batches per epoch.
- Works with `torch_geometric.loader.DataLoader` via the `batch_sampler` argument.
- In each batch, the total node count (or edge count) must not exceed `max_num`.

2. **`torch_geometric/loader/__init__.py`**: Export `DynamicBatchSampler`.

---

## Target 7: EdgeCNN — Edge Convolution GNN Model

The `BasicGNN` model family (GCN, GraphSAGE, GIN, GAT, PNA) provides a convenient high-level interface for building standard GNN architectures with configurable depth, normalization, and jumping knowledge. `EdgeCNN` extends this family with the `EdgeConv` message-passing operator.

### Requirements

1. **`torch_geometric/nn/models/basic_gnn.py`** (modify existing file):

Add `EdgeCNN` as a new member of the `BasicGNN` family.

- `EdgeCNN` subclasses `BasicGNN`.
- It does not support `edge_weight` or `edge_attr` (set `supports_edge_weight = False`, `supports_edge_attr = False`).
- Its `init_conv` method creates an `EdgeConv`-based convolution layer suitable for the given channel dimensions.
- Inherits all `BasicGNN` parameters: `in_channels`, `hidden_channels`, `num_layers`, `out_channels`, `dropout`, `act`, `act_first`, `act_kwargs`, `norm`, `norm_kwargs`, `jk`.
- `__repr__` follows the existing `BasicGNN` pattern: `"EdgeCNN({in}, {out}, num_layers={n})"`.

2. **`torch_geometric/nn/models/__init__.py`**: Export `EdgeCNN`.

---

## Target 8: Positional Encoding Transforms

Graph transformer architectures rely on positional encodings to inject structural information. Two standard approaches are Laplacian eigenvectors (spectral) and random walk landing probabilities (spatial). Both should be available as composable data transforms.

### Requirements

1. **`torch_geometric/transforms/add_positional_encoding.py`** (new file):

Two transform classes, both subclassing `BaseTransform`:

2. **`AddLaplacianEigenvectorPE(k, attr_name='laplacian_eigenvector_pe', is_undirected=False, **kwargs)`**:
- Computes the first `k` non-trivial eigenvectors of the graph Laplacian and stores them as a node-level attribute.
- Should handle both directed and undirected graphs (set `is_undirected` accordingly for optimized computation).
- If `attr_name` is `None`, concatenates the PE to `data.x`. If `attr_name` is `'x'`, replaces `data.x`.
- `__repr__` returns `"AddLaplacianEigenvectorPE()"`.

3. **`AddRandomWalkPE(walk_length, attr_name='random_walk_pe')`**:
- Computes the diagonal entries of the random walk transition matrix powers `M, M^2, ..., M^{walk_length}` as positional features for each node. Here M = AD^{-1} where A is the adjacency and D is the degree matrix.
- Self-loops contribute a PE value of 1.0 at walk length 1 for nodes with self-loops.
- If `attr_name` is `None`, concatenates to `data.x`. If `attr_name` is `'x'`, replaces `data.x`.
- `__repr__` returns `"AddRandomWalkPE()"`.

4. **`torch_geometric/transforms/__init__.py`**: Export both classes.

---

## Target 9: Rooted Subgraph Transforms

Rooted subgraph methods lift any GNN by giving each node access to its local subgraph structure, enabling the model to distinguish nodes that would otherwise receive identical messages. Two strategies are supported: ego networks (k-hop neighborhoods) and random-walk-based subgraphs.

### Requirements

1. **`torch_geometric/transforms/rooted_subgraph.py`** (new file):

A specialized data class and two transform implementations:

2. **`RootedSubgraphData`** — a `Data` subclass that stores subgraph topology alongside the original graph:
- Additional attributes: `sub_edge_index` (edges within the union of all subgraphs, with node indices into the flattened subgraph node list), `n_id` (mapping from subgraph nodes to original node indices), `e_id` (mapping from subgraph edges to original edge indices), `n_sub_batch` (which root's subgraph each subgraph-node belongs to), `e_sub_batch` (which root's subgraph each subgraph-edge belongs to).
- `map_data()` method: expands all node-level attributes (e.g. `x`, `batch`) from original-graph indexing to subgraph indexing via `n_id`, and all edge-level attributes (e.g. `edge_attr`) via `e_id`. Also replaces `edge_index` with `sub_edge_index`, updates `num_nodes`, and removes `sub_edge_index`, `n_id`, `e_id`, and `e_sub_batch` from the output. **Retains `n_sub_batch`** — it is still needed after mapping to distinguish which root's subgraph each node belongs to (e.g. during mini-batching). Returns a standard `Data`-compatible object suitable for mini-batching.
- To support mini-batching via `DataLoader`, `RootedSubgraphData` must override `__inc__` so that `sub_edge_index` is offset by the total number of flattened subgraph nodes (i.e. `n_id.size(0)`) and `n_sub_batch` is offset by the number of root nodes (i.e. the original graph's `num_nodes`). All other attributes follow the default `Data` behavior.

3. **`RootedEgoNets(num_hops)`** — extracts `num_hops`-hop ego networks for every node:
- For each node, finds its k-hop neighborhood and the induced edges.
- Produces a `RootedSubgraphData` with the appropriate subgraph indices.
- Data layout convention: subgraph nodes are appended in root-node order (root 0's subgraph first, then root 1's, etc.). Within each ego network, nodes appear in ascending order of their original node indices. Edges are the induced subgraph edges, ordered consistently with the node ordering.
- `__repr__` returns `"RootedEgoNets(num_hops={num_hops})"`.

4. **`RootedRWSubgraph(walk_length)`** — extracts subgraphs via random walks from every node:
- For each node, performs a random walk of given length and collects the unique visited nodes (deduplicated, always including the root node itself) and their induced edges.
- Produces a `RootedSubgraphData`.
- `__repr__` returns `"RootedRWSubgraph(walk_length={walk_length})"`.
- Requires the `torch_cluster` package for the random walk implementation.

Both transforms should produce output compatible with `DataLoader` for mini-batching.

5. **`torch_geometric/transforms/__init__.py`**: Export `RootedEgoNets` and `RootedRWSubgraph`.

---

## Target 10: Unbatch Utilities

After graph batching, it is sometimes necessary to decompose a batched tensor or edge index back into individual per-graph components. These utility functions reverse the batching operation.

### Requirements

1. **`torch_geometric/utils/unbatch.py`** (new file):

Two functions:

2. **`unbatch(src, batch, dim=0)`**: Splits a tensor `src` along dimension `dim` according to the `batch` assignment vector. Returns a list of tensors, one per graph.

3. **`unbatch_edge_index(edge_index, batch)`**: Splits a batched `edge_index` tensor into per-graph edge index tensors, re-mapping node indices to start from zero within each graph.

4. **`torch_geometric/utils/__init__.py`**: Export both functions.

---

## Completion Criteria

- The entire `torch_geometric.nn.aggr` package is importable with all listed aggregation classes
- All new models (`GroupAddRev`, `MaskLabel`, `DimeNetPlusPlus`, `EdgeCNN`) are importable from `torch_geometric.nn`
- `MeanSubtractionNorm` is importable from `torch_geometric.nn`
- `DynamicBatchSampler` is importable from `torch_geometric.loader`
- Both positional encoding transforms and both rooted subgraph transforms are importable from `torch_geometric.transforms`
- `unbatch` and `unbatch_edge_index` are importable from `torch_geometric.utils`
- All existing APIs remain unchanged (backward compatibility)
