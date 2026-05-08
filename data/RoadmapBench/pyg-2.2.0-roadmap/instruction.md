# Graph Neural Network Framework Development Roadmap

## Overview

This library is a framework for deep learning on graphs and other irregular data structures, built on top of PyTorch. It provides a unified interface for graph convolutions, data handling, transformations, and training pipelines, and is evolving toward richer tools for understanding, augmenting, and scaling graph-based models.

---

## Goals

Our primary goal for this release is to introduce a **unified explainability framework** — a new top-level module that provides a principled, extensible architecture for explaining GNN model predictions or underlying dataset phenomena. The framework is designed around composable configuration objects, a base algorithm interface, and a central orchestrator that connects models, explanation algorithms, and post-processing steps into a coherent pipeline.

In parallel, we plan to expand the library's toolkit across several independent axes: new graph **augmentation utilities** for data-level regularization (node/edge dropout, feature masking, random edge injection), new **convolution layers** that address spectral smoothing and continuous attribute refinement, new **data transforms** for mask/index conversion and missing-feature propagation, a **fused aggregation** mechanism that computes multiple scatter reductions in a single pass for performance, and new **graph analysis utilities** including degree assortativity and random-walk-based metapath generation.

The following capabilities are planned for this release:

- **Target 1: New Neural Network Modules** — Add two new graph convolution layers and a sinusoidal positional encoding module
- **Target 2: Graph Augmentation Utilities** — Introduce five augmentation functions for graph-level data regularization
- **Target 3: New Data Transforms** — Add index-to-mask conversion transforms and a missing-feature propagation transform
- **Target 4: Fused Aggregation** — Implement a fused computation backend for combining multiple scatter reductions efficiently
- **Target 5: Explainability Framework** — Build a unified module for explaining GNN predictions with configurable algorithms and thresholding
- **Target 6: Graph Metrics and Meta-path Utilities** — Add degree assortativity computation and random-walk-based metapath edge generation

---

## Target 1: New Neural Network Modules

Graph neural network research frequently introduces new message-passing schemes to address specific limitations — spectral oversmoothing in deep networks, or the inability to refine continuous node attributes through Weisfeiler-Leman–style iterations. Additionally, sinusoidal positional encodings (originally from sequence models) are increasingly used to inject positional information into graph features. This target adds two new convolution layers and one encoding module.

**Typical usage**: A user would instantiate `SSGConv(in_channels, out_channels, alpha=0.1, K=5)` and drop it into a GNN pipeline just like `GCNConv`, use `WLConvContinuous()` for parameter-free color refinement, or apply `PositionalEncoding(128)` to inject position-aware features before feeding into downstream layers.

### Requirements

1. **Simple Spectral Graph Convolution (`SSGConv`)** — a message-passing layer importable from `torch_geometric.nn.conv` that implements the SSG operator from *"Simple Spectral Graph Convolution"* (He et al.).
   - Constructor: `SSGConv(in_channels, out_channels, alpha, K=1, cached=False, add_self_loops=True, bias=True)`
   - `alpha` (float): teleport probability blending original features with propagated features. Higher alpha means more weight on original features.
   - `K` (int): number of propagation hops. More hops incorporate information from a wider neighborhood.
   - `cached` (bool): when `True`, caches the aggregated propagation result after the first forward pass for reuse in subsequent calls (useful in transductive settings). `reset_parameters()` clears the cache.
   - `forward(x, edge_index, edge_weight=None)`: accepts both `Tensor` edge_index and `SparseTensor` adjacency. Returns a tensor of shape `(num_nodes, out_channels)`.
   - `repr` format: `'SSGConv({in_channels}, {out_channels}, K={K}, alpha={alpha})'`

2. **Continuous Weisfeiler-Leman Convolution (`WLConvContinuous`)** — a parameter-free message-passing layer importable from `torch_geometric.nn.conv` that performs WL refinement on continuous node features.
   - Constructor: `WLConvContinuous()` (no learnable parameters; uses `aggr='add'` by default)
   - `forward(x, edge_index, edge_weight=None)`: computes `x_out = 0.5 * (x_dst + degree_inv * sum_neighbors(x_j * edge_weight))`. When `edge_weight` is `None`, defaults to all-ones weights. Isolated nodes (degree 0) produce `0.5 * x_dst`.
   - Supports bipartite graphs via `(x_src, x_dst)` tuple input and `size=(src_nodes, dst_nodes)`. `x_dst` may be `None`, in which case the self-contribution term `0.5 * x_dst` is omitted.
   - `repr` format: `'WLConvContinuous()'`

3. **Positional Encoding (`PositionalEncoding`)** — a module importable from `torch_geometric.nn` that applies sinusoidal positional encoding to scalar positions.
   - Constructor: `PositionalEncoding(out_channels, base_freq=1e-4, granularity=1.0)`
   - `out_channels` must be even; raises `ValueError` if odd.
   - `forward(x)`: takes a 1-D tensor of scalar positions and returns a 2-D tensor of shape `(len(x), out_channels)` encoding each position using sinusoidal functions at varying frequencies.
   - `repr` format: `'PositionalEncoding({out_channels})'`

---

## Target 2: Graph Augmentation Utilities

Data augmentation is a standard regularization technique in deep learning, but graph-structured data requires specialized augmentation strategies that respect topological structure. This target introduces five augmentation functions — two that operate on the graph topology (dropping nodes or edges) and three that operate on features and connectivity (shuffling, masking, and adding random edges). All functions support a `training` flag that makes them no-ops during evaluation.

**Typical usage**: During training, a user could call `dropout_node(edge_index, p=0.2)` or `mask_feature(x, p=0.3, mode='col')` on each batch to randomly perturb the graph, then switch to evaluation mode where these functions automatically become identity operations.

### Requirements

1. **`dropout_node`** — importable from `torch_geometric.utils`.
   - Signature: `dropout_node(edge_index, p=0.5, num_nodes=None, training=True) -> Tuple[Tensor, Tensor, Tensor]`
   - Randomly drops nodes with probability `p` via Bernoulli sampling, then removes all edges connected to dropped nodes using subgraph extraction.
   - Returns `(filtered_edge_index, edge_mask, node_mask)`: `edge_mask` is a boolean tensor over original edges indicating which survive; `node_mask` is a boolean tensor over nodes indicating which survive.
   - When `training=False`: returns original edge_index unchanged, with all-`True` masks.

2. **`dropout_edge`** — importable from `torch_geometric.utils`.
   - Signature: `dropout_edge(edge_index, p=0.5, force_undirected=False, training=True) -> Tuple[Tensor, Tensor]`
   - Randomly drops edges with probability `p` via Bernoulli sampling.
   - Returns `(filtered_edge_index, edge_mask)`.
   - When `force_undirected=True`: drops edges symmetrically — if edge (u,v) is dropped, (v,u) is also dropped. The returned `edge_mask` contains integer indices of surviving edge pairs rather than booleans.
   - When `training=False`: returns original edge_index unchanged, with all-`True` mask.

3. **`shuffle_node`** — importable from `torch_geometric.utils`.
   - Signature: `shuffle_node(x, batch=None, training=True) -> Tuple[Tensor, Tensor]`
   - Randomly permutes the feature matrix along the node dimension.
   - Returns `(shuffled_x, permutation_indices)`.
   - When `batch` is provided, shuffles within each graph independently (respecting batch boundaries).
   - When `training=False`: returns the original `x` and an identity permutation.

4. **`mask_feature`** — importable from `torch_geometric.utils`.
   - Signature: `mask_feature(x, p=0.5, mode='col', fill_value=0., training=True) -> Tuple[Tensor, Tensor]`
   - Masks features using Bernoulli sampling with probability `p`. Three modes:
     - `'col'`: masks entire feature columns (same mask across all nodes)
     - `'row'`: masks entire node rows (all features of a node)
     - `'all'`: element-wise masking
   - Masked positions are replaced with `fill_value` (default `0.`).
   - Returns `(masked_x, boolean_mask)` where mask shape matches the sampling dimension.
   - Raises `ValueError` if `p` is not in `[0, 1]`.
   - When `training=False` or `p=0.0`: returns original `x` and all-`True` mask.

5. **`add_random_edge`** — importable from `torch_geometric.utils`.
   - Signature: `add_random_edge(edge_index, p, force_undirected=False, num_nodes=None, training=True) -> Tuple[Tensor, Tensor]`
   - Adds random edges in proportion to existing edge count (ratio `p` of `num_edges`).
   - Returns `(new_edge_index, added_edge_index)` where `new_edge_index` concatenates original and added edges.
   - When `force_undirected=True`: added edges are mirrored to maintain undirectedness.
   - Supports bipartite graphs via `num_nodes=(num_src, num_dst)` tuple. Raises `RuntimeError` if `force_undirected=True` with bipartite (heterogeneous) `num_nodes`.
   - Raises `ValueError` if `p` is not in `[0, 1]`.
   - When `training=False`: returns original edge_index and empty added tensor.

---

## Target 3: New Data Transforms

Data transforms are a core abstraction for preprocessing graph data before training. This target adds three new transforms: two that convert between index-based and mask-based attribute representations (useful for train/val/test splits), and one that propagates known node features to fill in missing values.

**Typical usage**: After loading a dataset with `train_index` / `test_index` attributes, a user would apply `IndexToMask(replace=True)` to convert them to `train_mask` / `test_mask` for boolean-based node selection. For partially observed features, `FeaturePropagation(missing_mask)` fills in missing values before training.

### Requirements

1. **`IndexToMask`** — a `BaseTransform` importable from `torch_geometric.transforms`.
   - Constructor: `IndexToMask(attrs=None, sizes=None, replace=False)`
   - Converts index attributes (those ending in `'_index'`, excluding `'edge_index'`) to boolean mask attributes (suffix `'_mask'`).
   - When `attrs=None`, auto-discovers all qualifying index attributes by suffix.
   - `sizes` (optional int or list of ints): specifies the size of each resulting mask. If not provided, defaults to `data.num_nodes` when available, otherwise falls back to the maximum index value + 1. Raises `ValueError` if `len(attrs) != len(sizes)`.
   - `replace=True`: deletes the original index attributes after conversion.
   - Supports both `Data` and `HeteroData` inputs.
   - `repr` format: `'IndexToMask(attrs={attrs}, sizes={sizes}, replace={replace})'`

2. **`MaskToIndex`** — a `BaseTransform` importable from `torch_geometric.transforms`.
   - Constructor: `MaskToIndex(attrs=None, replace=False)`
   - Converts mask attributes (those ending in `'_mask'`) to index attributes (suffix `'_index'`) using `torch.where()` / `nonzero()`.
   - When `attrs=None`, auto-discovers all qualifying mask attributes by suffix.
   - `replace=True`: deletes the original mask attributes after conversion.
   - Supports both `Data` and `HeteroData` inputs.
   - `repr` format: `'MaskToIndex(attrs={attrs}, replace={replace})'`

3. **`FeaturePropagation`** — a `BaseTransform` importable from `torch_geometric.transforms` that fills in missing node features using iterative propagation from known features.
   - Constructor: `FeaturePropagation(missing_mask, num_iterations=40)`
   - `missing_mask` (Tensor): a boolean tensor of the same shape as `data.x`, where `True` indicates missing values.
   - Applies iterative message passing over the graph structure to infer missing node features from known ones.
   - Works with both `edge_index` (Tensor) and `adj_t` (SparseTensor) in the data object.
   - After transformation, all previously missing positions receive inferred values (no NaN remains).
   - `repr` format: `'FeaturePropagation(missing_features={pct}%, num_iterations={n})'` where `pct` is the percentage of `True` values in the missing_mask, displayed to one decimal place.

---

## Target 4: Fused Aggregation

Aggregation operations (sum, mean, min, max, etc.) are the computational backbone of message-passing GNNs. When a model uses multiple aggregations simultaneously — such as combining sum and mean, or all of sum/mean/var/std — computing each one independently is wasteful because they share intermediate results. This target introduces a fused aggregation class that computes multiple scatter-based reductions in a single optimized pass, reusing shared intermediates.

**Typical usage**: A user configuring `MultiAggregation(['sum', 'mean', 'var', 'std'])` can wrap the aggregators in `FusedAggregation` and get identical results with lower latency, especially when several aggregations share intermediate quantities like sum or count.

### Requirements

1. **`FusedAggregation`** — an `Aggregation` subclass importable from `torch_geometric.nn.aggr.fused`.
   - Constructor: `FusedAggregation(aggrs)` where `aggrs` is a list of aggregation instances or string names.
   - Supported aggregation types (the "fusable" set): `SumAggregation`, `MeanAggregation`, `MinAggregation`, `MaxAggregation`, `MulAggregation`, `VarAggregation`, `StdAggregation` (or their string equivalents `'sum'`, `'mean'`, `'min'`, `'max'`, `'mul'`, `'var'`, `'std'`).
   - `forward(x, index=None, ptr=None, dim_size=None, dim=-2) -> List[Tensor]`: returns a list of tensors, one per aggregator, each of shape `(dim_size, num_features)`.
   - The fused output must be numerically equivalent (within floating-point tolerance) to computing each aggregation individually and collecting the results.
   - Gradients must flow correctly through all aggregation paths.
   - `repr` format: `'FusedAggregation()'`

---

## Target 5: Explainability Framework

Understanding why a GNN makes a particular prediction is critical for trust and debugging. This target introduces a unified explainability module — a new top-level package that provides a principled architecture for explaining GNN predictions. The framework separates three concerns: (1) what to explain and how to mask inputs (configuration), (2) how to compute explanations (algorithm), and (3) how to represent and threshold explanation results. This modular design allows new explanation algorithms to be plugged in without changing the orchestration logic.

**Typical usage**: A user would create an `Explainer` wrapping their trained GNN model and a chosen algorithm (e.g., `DummyExplainer` or `GNNExplainer`), then call `explainer(x, edge_index)` to obtain an `Explanation` object whose masks highlight which nodes, edges, or features contributed most to the prediction.

### Requirements

1. **Configuration dataclasses** — importable from `torch_geometric.explain`:

   - **`ExplainerConfig(explanation_type, node_mask_type=None, edge_mask_type=None)`**:
     - `explanation_type`: `'model'` (explain model behavior) or `'phenomenon'` (explain ground-truth labels). Accepts string or enum; string inputs are automatically coerced to the corresponding enum type (so `cfg.explanation_type.value == 'model'` holds after construction).
     - `node_mask_type`, `edge_mask_type`: `'object'` (one scalar per node/edge), `'common_attributes'` (shared feature mask), or `'attributes'` (per-element feature mask). Accepts string, enum, or `None`. String inputs are coerced to enum.
     - Validation: at least one of `node_mask_type` or `edge_mask_type` must be non-None; raises `ValueError` otherwise.
     - Mask type to `Explanation` field mapping: `'object'` produces `node_mask`/`edge_mask`; `'common_attributes'` or `'attributes'` produces `node_feat_mask`/`edge_feat_mask`.
     - Invalid enum strings raise `ValueError`.

   - **`ModelConfig(mode, task_level, return_type=None)`**:
     - `mode`: `'classification'` or `'regression'`.
     - `task_level`: `'node'`, `'edge'`, or `'graph'`.
     - `return_type`: `'raw'`, `'probs'`, or `'log_probs'`. For `regression` mode, defaults to `'raw'` if not provided. Raises `ValueError` if `regression` is combined with non-`'raw'` return_type.

   - **`ThresholdConfig(threshold_type, value)`**:
     - `threshold_type`: `'hard'`, `'topk'`, or `'topk_hard'`. String inputs are automatically coerced to a `ThresholdType` enum and stored as `self.type` (so `cfg.type.value == 'hard'` holds after construction). `value` is stored as `self.value`.
     - For `'hard'`: `value` must be a float in `[0, 1]`. Masks are binarized: values >= threshold become 1, others become 0.
     - For `'topk'`: `value` must be a positive int. Keeps the top-k highest values and zeros the rest (preserving original magnitudes).
     - For `'topk_hard'`: same as `topk` but sets kept values to exactly 1.0 (binary output).
     - Raises `ValueError` for invalid type strings, out-of-range values, or wrong value types.

2. **`Explanation`** — a subclass of `Data` importable from `torch_geometric.explain`.
   - Constructor: `Explanation(node_mask=None, edge_mask=None, node_feat_mask=None, edge_feat_mask=None, **kwargs)`
   - `available_explanations` property: returns a list of keys ending with `'_mask'` that are not `None` (e.g., `['node_mask', 'edge_mask']`).
   - `validate(raise_on_error=True)`: validates that mask dimensions match the graph structure — `node_mask` length matches `num_nodes`, `edge_mask` length matches `num_edges`, `node_feat_mask` shape matches `x` shape, `edge_feat_mask` shape matches `edge_attr` shape. Returns `True` if all checks pass. Raises `ValueError` with a descriptive message on mismatch.
   - `get_explanation_subgraph()`: returns a new `Explanation` containing only nodes/edges with nonzero attribution (mask > 0).
   - `get_complement_subgraph()`: returns a new `Explanation` containing only nodes/edges with zero attribution (mask == 0).

3. **`Explainer`** — the central orchestrator importable from `torch_geometric.explain`.
   - Constructor: `Explainer(model, algorithm, explainer_config, model_config, threshold_config=None)`
     - `model`: a `torch.nn.Module` (the GNN to explain).
     - `algorithm`: an `ExplainerAlgorithm` instance (computes explanations).
     - Config arguments accept either dataclass instances or keyword dicts that will be auto-cast.
   - `get_prediction(*args, **kwargs) -> Tensor`: runs the model in `torch.no_grad()` mode, preserving training state. For classification, returns `argmax` of the output; for regression, returns raw output.
   - `__call__(x, edge_index, *, target=None, index=None, **kwargs) -> Explanation`: the main entry point.
     - For `explanation_type='phenomenon'`: `target` is required (ground-truth labels). Raises `ValueError` if `target` is `None`.
     - For `explanation_type='model'`: auto-infers target via `get_prediction()` if not provided.
     - Delegates to the algorithm's `forward()`, then applies thresholding via `threshold_config`.
   - Thresholding post-processing: applies the configured threshold to all masks in the returned `Explanation`.

4. **`DummyExplainer`** — a minimal `ExplainerAlgorithm` subclass importable from `torch_geometric.explain.algorithm.dummy_explainer`, used as a placeholder algorithm for testing.
   - Returns a uniform (all-ones) mask matching the shape implied by the configured `node_mask_type` / `edge_mask_type`. For `'attributes'`, the mask shape matches the input feature tensor; for `'object'`, the mask has one scalar per node or edge.

---

## Target 6: Graph Metrics and Meta-path Utilities

Graph-level statistics and heterogeneous graph utilities are important for both analysis and preprocessing. This target adds a function for computing degree assortativity (a measure of whether high-degree nodes tend to connect to other high-degree nodes) and a transform for generating metapath-based edges via random walks on heterogeneous graphs.

**Typical usage**: A researcher would call `assortativity(edge_index)` to quickly characterize a graph's degree-degree correlation pattern, and apply `AddRandomMetaPaths` to a heterogeneous graph before training to create shortcut edges that capture multi-hop semantic relationships.

### Requirements

1. **`assortativity`** — a function importable from `torch_geometric.utils`.
   - Signature: `assortativity(edge_index) -> float`
   - Computes the degree assortativity coefficient (Pearson correlation of degrees across edges).
   - Returns a float in `[-1, 1]`: positive values indicate assortative mixing (high-degree nodes connect to high-degree), negative values indicate disassortative mixing (high-degree connects to low-degree).
   - Accepts both `Tensor` edge_index and `SparseTensor`.
   - For a perfectly assortative graph (e.g., a set of cliques where all connected nodes share the same degree): returns `1.0`.
   - For a perfectly disassortative graph (e.g., a star graph): returns `-1.0`.

2. **`AddRandomMetaPaths`** — a `BaseTransform` importable from `torch_geometric.transforms`.
   - Constructor: `AddRandomMetaPaths(metapaths, drop_orig_edge_types=False, keep_same_node_type=False, drop_unconnected_node_types=False, walks_per_node=1, sample_ratio=1.0)`
   - `metapaths`: a list of metapaths, where each metapath is a list of `(src_type, dst_type)` edge type tuples defining the walk sequence.
   - Generates new edges by performing random walks along each metapath. For a metapath `[(A, B), (B, C)]`, it creates edges of type `(A, metapath_i, C)` by walking from each A-node through B to C.
   - `walks_per_node` (int or list of ints): number of random walks per source node per metapath. When an int, applied uniformly; when a list, one value per metapath. Internally always stored as a per-metapath list (e.g., passing `walks_per_node=1` for a single metapath stores `[1]`); the repr always shows this list form.
   - `sample_ratio` (float): fraction of source nodes to use as walk starting points (default 1.0 = all nodes).
   - `drop_orig_edge_types=True`: removes all original edge types, keeping only metapath edges.
   - `keep_same_node_type=True`: retains original edges whose source and target are the same node type.
   - `drop_unconnected_node_types=True`: removes node types that have no remaining edges.
   - Stores a `metapath_dict` attribute on the output data mapping new edge types to their metapath definitions.
   - `repr` format: `'AddRandomMetaPaths(sample_ratio={r}, walks_per_node={w})'` where `w` is the list of per-metapath walk counts.

---

## Completion Criteria

- All new classes and functions are importable from their documented paths
- Existing APIs remain unchanged (backward compatibility)
- Fused aggregation results are numerically equivalent to individual aggregations
- Explainability framework components compose correctly: config validation, explanation creation, threshold post-processing
- All augmentation functions are no-ops when `training=False`
- Transforms work with both `Data` and `HeteroData` where documented
