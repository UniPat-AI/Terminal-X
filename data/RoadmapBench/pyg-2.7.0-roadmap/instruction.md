# Graph Learning Library Enhancement Roadmap

## Overview

This library is a comprehensive framework for deep learning on graphs and irregular data structures. It provides a wide collection of graph neural network models, transforms, datasets, and utilities for research and production use. The current evolution focuses on expanding evaluation capabilities for link prediction, introducing efficient hash-based indexing, and adding state-of-the-art graph transformer architectures.

---

## Goals

Our primary goal for this cycle is to establish a complete evaluation toolkit for recommendation-style link prediction. The existing metrics (Precision, Recall, F1, MAP, NDCG, MRR) cover accuracy, but real-world recommendation systems also need to measure diversity, coverage, fairness, and popularity bias. We plan to introduce five new beyond-accuracy metrics and a collection mechanism that shares computation across all metrics, plus weighted variants for Recall and NDCG that reflect graded relevance rather than binary.

In parallel, we plan to introduce `HashTensor`, a new tensor subclass that enables efficient hash-based key-value lookups—this is a foundational primitive that other library features (such as large graph indexing) will build upon. We will also add three new graph transformer and link prediction models (`SGFormer`, `Polynormer`, and an Attract-Repel link predictor) that represent recent advances in scalable graph learning.

Several independent improvements are also ready to land: a method to decompose a graph into connected components, a utility for measuring model influence across hops, tetrahedral mesh support in the face-to-edge transform, negative weight support in sparse cross entropy, and a fix for directed subgraph extraction.

The following capabilities are planned for this release:

- **Target 1: Link Prediction Metrics Suite** — Expand beyond-accuracy evaluation with five new metrics, a shared-computation collection, and weighted Recall/NDCG
- **Target 2: HashTensor** — Introduce a tensor subclass for efficient hash-map-based key-value lookups
- **Target 3: New Graph Neural Network Models** — Add SGFormer, Polynormer, and Attract-Repel link prediction architectures
- **Target 4: Graph Analysis Utilities** — Add connected component decomposition and total influence measurement
- **Target 5: Transform and Utility Enhancements** — Support tetrahedral meshes, negative cross-entropy weights, and fix directed subgraph extraction

---

## Target 1: Link Prediction Metrics Suite

Link prediction evaluation currently covers ranking accuracy (Precision, Recall, F1, MAP, NDCG, MRR) but lacks metrics for recommendation quality dimensions that matter in practice: Does the system cover the full item catalog? Does it recommend diverse items? Are recommendations personalized across users? Does it exhibit popularity bias? We plan to add five new metrics addressing these gaps, a collection mechanism that avoids redundant computation when evaluating multiple metrics simultaneously, and weighted variants of Recall and NDCG for graded-relevance scenarios.

After implementation, a user should be able to instantiate any new metric (e.g., `LinkPredCoverage(k=10, num_dst_nodes=1000)`), call `.update(pred_index_mat, edge_label_index)` in batches, and retrieve the result via `.compute()`. The `LinkPredMetricCollection` should accept a list of metrics and compute all of them in a single pass with shared data preparation.

### Requirements

1. **`LinkPredHitRatio`** — measures the fraction of users who have at least one relevant item in their top-k recommendations. Importable from `torch_geometric.metrics`.
   - Constructor: `LinkPredHitRatio(k: int)`
   - `update(pred_index_mat, edge_label_index, edge_label_weight=None)`: standard signature shared with existing metrics. `edge_label_weight` with negative values should be filtered (negative weights are not valid ground-truth).
   - `compute()` returns a scalar `Tensor`. Users with no ground-truth labels are excluded from the average.
   - `repr`: `LinkPredHitRatio(k={k})`

2. **`LinkPredCoverage`** — measures the fraction of all possible items that appear in at least one user's top-k recommendations (catalog coverage).
   - Constructor: `LinkPredCoverage(k: int, num_dst_nodes: int)`
   - Maintains an internal boolean mask of size `num_dst_nodes`; `update()` marks recommended items as seen. `edge_label_weight` is accepted but not used.
   - `compute()` returns `mask.float().mean()`. After `reset()`, `mask.sum()` should be `0`.
   - `repr`: `LinkPredCoverage(k={k}, num_dst_nodes={num_dst_nodes})`

3. **`LinkPredDiversity`** — measures intra-list diversity: how different the items in each user's top-k list are by category.
   - Constructor: `LinkPredDiversity(k: int, category: Tensor)` where `category` is a `[num_dst_nodes]` integer tensor mapping items to category IDs.
   - For each user's top-k list, diversity = fraction of item pairs that belong to different categories. The metric averages over all users.
   - `edge_label_weight` is accepted but not used.
   - `repr`: `LinkPredDiversity(k={k})` (does not show category)

4. **`LinkPredPersonalization`** — measures how dissimilar recommendations are across different users (1 - mean pairwise cosine similarity of binary recommendation vectors).
   - Constructor: `LinkPredPersonalization(k: int)` 
   - Accumulates recommendation lists across `update()` calls. `compute()` computes mean pairwise (1 - cosine_similarity) of binary recommendation vectors.
   - If no predictions have been accumulated, `compute()` returns `tensor(0.0)`.
   - After `reset()`, the internal `preds` list should be empty.
   - `repr`: `LinkPredPersonalization(k={k})`
   - Must support device placement via `.to(device)`, and the result tensor should be on the same device as the metric.

5. **`LinkPredAveragePopularity`** — measures the average popularity of recommended items (lower is better, indicates less popularity bias).
   - Constructor: `LinkPredAveragePopularity(k: int, popularity: Tensor)` where `popularity` is a `[num_dst_nodes]` float tensor (e.g., training interaction counts).
   - `update()` looks up popularity for each recommended item, averages per user, then accumulates across batches.
   - `compute()` returns the global mean across users and batches.
   - `repr`: `LinkPredAveragePopularity(k={k})`

6. **`LinkPredMetricCollection`** — a container that evaluates multiple link prediction metrics efficiently by sharing intermediate computations.
   - Constructor: `LinkPredMetricCollection(metrics)` where `metrics` is a `List` of metric instances.
   - Auto-generates keys in the format `{ClassName}@{k}` (e.g., `LinkPredMAP@10`).
   - Has a `max_k` property returning the largest `k` across all contained metrics.
   - `update(pred_index_mat, edge_label_index, edge_label_weight=None)` passes `pred_index_mat[:, :k]` per metric.
   - `compute()` returns a `Dict[str, Tensor]` mapping each key to its computed metric value.
   - `repr` format: multi-line, each metric on its own line with indentation, wrapped in `LinkPredMetricCollection([...])`.

7. **Weighted variants for `LinkPredRecall` and `LinkPredNDCG`** — the existing metrics gain a `weighted: bool` parameter (default `False`).
   - `LinkPredRecall(k, weighted=True)`: requires `edge_label_weight` in `update()` (raises `ValueError` if not provided); computes the ratio of matched weight sum to total positive weight sum per user. Negative weights are filtered out before computation.
   - `repr` when weighted: `LinkPredRecall(k={k}, weighted=True)`
   - `LinkPredNDCG(k, weighted=True)`: requires `edge_label_weight` in `update()`; uses actual weight values as relevance grades (instead of binary); IDCG is computed from the ideal descending-weight ordering.
   - `repr` when weighted: `LinkPredNDCG(k={k}, weighted=True)`
   - When `edge_label_weight` contains negative values with `weighted=True`, negative entries are silently filtered before metric computation.

---

## Target 2: HashTensor

Many graph operations require mapping between non-contiguous identifiers (node IDs, entity hashes, string labels) and compact tensor indices. Currently this requires ad-hoc Python dictionaries or manual tensor operations. We plan to introduce `HashTensor`, a `torch.Tensor` subclass that wraps a hash map and supports efficient key-based lookup with standard tensor semantics.

After implementation, a user should be able to create `ht = HashTensor([2, 1, 0])` and then query `ht[[0, 2, 99]]` to get `tensor([2, 0, -1])` (positions of matching keys, `-1` for missing). With a value tensor, `HashTensor(key, value)` returns the corresponding value rows on lookup instead of positions.

### Requirements

1. **`HashTensor` class** — importable from `torch_geometric` (top-level). Subclasses `torch.Tensor`.
   - Constructor: `HashTensor(key, value=None, *, dtype=None, device=None)`
   - `key`: a 1-D array of keys. Can be any numeric tensor dtype (bool, uint8, int8, int16, int32, int64, float16, bfloat16, float32, float64) or a list of strings.
   - `value`: optional tensor of values aligned with `key`. When `None`, lookup returns integer positions; when provided, lookup returns value rows. The value tensor is stored internally as the `_value` attribute.
   - When `value=None`: `dtype` is `torch.int64`, `size()` is `(len(key),)`.
   - When `value` is provided: `dtype` matches value's dtype, `size()` matches value's shape.
   - String keys are hashed internally (using `xxhash.xxh64`). Missing keys return `-1` (position mode) or zero-filled rows (value mode).
   - The implementation stores the key range as `_min_key` and `_max_key` attributes (scalar tensors equal to `key.min()` and `key.max()` respectively).

2. **Indexing and lookup** — `index_select(0, query_keys)` performs hash-map lookup and returns a plain `torch.Tensor` (not a `HashTensor` instance). Standard bracket indexing (`ht[query_keys]`) delegates to `index_select`.

3. **Tensor operations** — must support:
   - `clone()`: returns a new `HashTensor` with cloned value data (map structure is shared, not cloned).
   - `share_memory_()`: places all internal tensors in shared memory; `is_shared()` returns `True` afterwards.
   - `detach()` and `detach_()`: detach the value tensor from autograd.
   - `contiguous()`: makes the value tensor contiguous. The `is_contiguous()` method reflects the contiguity of the internal value tensor.
   - `pin_memory()`: pins all internal tensors to CPU pinned memory.
   - `save` / `load`: `torch.save(ht, path)` and `torch.load(path)` round-trip correctly, preserving the hash map structure.

4. **Empty tensors** — `HashTensor(empty_key)` should work and return empty results on lookup.

5. **Backend selection** — the hash map backend should be selected automatically based on available libraries, choosing the most efficient implementation for the given key range and available dependencies.

---

## Target 3: New Graph Neural Network Models

Three new architectures are ready to be added to the model library. All should be importable from `torch_geometric.nn.models` and registered in `__all__`.

### SGFormer

SGFormer (Simplified Graph Transformer) is a scalable graph transformer that combines a single-layer global attention mechanism (linear complexity) with a multi-layer GNN for local message passing. This enables capturing both global and local graph structure efficiently.

1. **`SGFormer` class** — importable from `torch_geometric.nn.models`.
   - Constructor: `SGFormer(in_channels, hidden_channels, out_channels, trans_num_layers=2, trans_num_heads=1, trans_dropout=0.5, gnn_num_layers=3, gnn_dropout=0.5, graph_weight=0.5, aggregate='add')`
   - `aggregate='add'`: combines GNN and transformer outputs via weighted sum (controlled by `graph_weight`). `aggregate='cat'`: concatenates both before a final linear layer.
   - `forward(x, edge_index, batch)` returns a tensor of shape `[num_nodes, out_channels]`.

### Polynormer

Polynormer is a polynomial-expressive graph transformer with linear complexity. It uses equivariant polynomial attention layers for local computation and optionally adds global attention for enhanced expressiveness.

2. **`Polynormer` class** — importable from `torch_geometric.nn.models`.
   - Constructor: `Polynormer(in_channels, hidden_channels, out_channels, local_layers=7, global_layers=2, in_dropout=0.15, dropout=0.5, global_dropout=0.5, heads=1, beta=0.9, qk_shared=False, pre_ln=False, post_bn=True, local_attn=False)`
   - `local_attn=False` uses GCN convolution for local computation; `local_attn=True` uses GAT convolution.
   - Has a `_global` boolean attribute (default `False`). When set to `True`, the forward pass also runs the global attention pathway and adds it to local predictions.
   - `forward(x, edge_index, batch)` returns a tensor of shape `[num_nodes, out_channels]`.

### ARLinkPredictor (Attract-Repel Link Prediction)

The Attract-Repel paradigm separates node embeddings into two components: one that captures attractive forces (connected nodes should be similar) and one that captures repulsive forces (unconnected nodes should be dissimilar).

3. **`ARLinkPredictor` class** — importable from `torch_geometric.nn.models`.
   - Constructor: `ARLinkPredictor(in_channels, hidden_channels, out_channels=None, num_layers=2, dropout=0.0, attract_ratio=0.5)`
   - `out_channels` defaults to `hidden_channels` when `None`.
   - `attract_ratio` must be in `[0, 1]`; raises `ValueError` otherwise.
   - `attract_dim = int(out_channels * attract_ratio)`; `repel_dim = out_channels - attract_dim`.
   - `encode(x) -> Tuple[Tensor, Tensor]`: returns `(attract_z, repel_z)` with shapes `[N, attract_dim]` and `[N, repel_dim]`.
   - `decode(attract_z, repel_z, edge_index) -> Tensor`: computes edge scores as attract dot product minus repel dot product; shape `[num_edges]`.
   - `forward(x, edge_index) -> Tensor`: returns `sigmoid(decode(*encode(x), edge_index))`; values in `[0, 1]`.
   - `calculate_r_fraction(attract_z, repel_z) -> float`: `||repel||^2 / (||attract||^2 + ||repel||^2 + eps)`; value in `[0, 1]`.

---

## Target 4: Graph Analysis Utilities

Two new utilities for analyzing graph structure and model behavior on graphs.

### Connected Component Decomposition

Users working with disconnected graphs often need to split them into separate connected components for independent processing. The `Data` object currently lacks a built-in method for this.

1. **`Data.connected_components()`** — a new instance method on `Data` (importable from `torch_geometric.data`).
   - Returns `List[Data]`, one `Data` object per connected component, sorted in ascending order of each component's minimum node index.
   - Each component contains the subgraph's `x`, `y`, `edge_index` (re-indexed to start from 0), and other relevant attributes.
   - Isolated nodes (no edges) each form their own component with an empty `edge_index`.
   - The method uses internal helper methods `_find_parent(node: int) -> int` and `_union(node1: int, node2: int) -> None` that operate on `_parents` and `_ranks` dictionaries.
   - `_find_parent` lazily initializes: if a node has no parent, it becomes its own parent with rank 0.
   - `_union` merges by rank: the root with higher rank becomes parent; ties go to the first argument, incrementing its rank.

### Total Influence Measurement

Understanding how information propagates across hops in a GNN is important for architecture design and debugging. We plan to add a utility that quantifies the influence of each hop distance on a model's output.

2. **`total_influence`** — importable from `torch_geometric.utils`.
   - Signature: `total_influence(model, data, max_hops, num_samples=None, normalize=True, average=True, device='cpu', vectorize=True) -> Tuple[Tensor, float]`
   - `model`: a GNN model with signature `model(x, edge_index) -> Tensor`.
   - `data`: a `Data` object with `x` and `edge_index`.
   - `max_hops`: number of hops to measure influence for.
   - `num_samples`: number of nodes to sample; `None` uses all nodes.
   - Returns a tuple `(influence, R)`:
     - `influence`: shape `[max_hops + 1]` when `average=True`, or `[num_samples, max_hops + 1]` when `average=False`. Each entry quantifies the model's sensitivity to perturbations at that hop distance.
     - `R` (float): influence-weighted receptive field breadth, in range `[0, max_hops]`.

---

## Target 5: Transform and Utility Enhancements

Three independent improvements to existing functionality.

### Tetrahedral Mesh Support in FaceToEdge

The `FaceToEdge` transform currently handles triangular meshes (face tensor of shape `[3, num_faces]`). 3D applications often use tetrahedral meshes where each cell has 4 vertices. We plan to extend `FaceToEdge` to also handle tetrahedral faces of shape `[4, num_faces]`, generating all 6 edges per tetrahedron.

1. **`FaceToEdge` tetrahedral support**:
   - When `face.size(0) == 3`: existing triangular behavior (unchanged).
   - When `face.size(0) == 4`: generate edges from all 6 vertex pairs of each tetrahedron: `(0,1)`, `(1,2)`, `(2,3)`, `(0,2)`, `(1,3)`, `(0,3)`. The resulting edge index should be made undirected and deduplicated.
   - Any other `face.size(0)` should raise `RuntimeError`.

### Negative Weight Support in Sparse Cross Entropy

The `sparse_cross_entropy` utility currently treats all `edge_label_weight` values as positive scaling factors. In some settings (e.g., contrastive learning), negative weights encode "hard negatives" that should increase the difficulty of classifying positive labels.

2. **Negative weight handling in `sparse_cross_entropy`**:
   - Entries with `edge_label_weight >= 0` continue to scale the cross-entropy loss after softmax (standard behavior).
   - Entries with `edge_label_weight < 0` modify the logits before softmax: the absolute weight's log is added to the corresponding logit position, increasing the partition function and making positive labels relatively harder to predict.
   - The function signature is unchanged: `sparse_cross_entropy(inputs, edge_label_index, edge_label_weight=None)`.

### Directed Graph Fix for k-hop Subgraph Extraction

The `k_hop_subgraph` utility has a known issue with directed graphs: it incorrectly includes backward edges that should not be reachable when `directed=True`.

3. **`k_hop_subgraph` directed fix**:
   - When `directed=True`, only edges that are reachable by following edges in the forward direction from the seed nodes should be included. Previously, the final edge selection used a node-based mask that could include backward edges between discovered nodes.
   - The fix should accumulate a preserved edge mask hop by hop, only including edges that were discovered during forward traversal.

---

## Completion Criteria

- All new classes and functions importable from their documented paths
- Existing APIs remain backward-compatible
- All new metrics integrate with the existing `update()`/`compute()`/`reset()` interface
- `HashTensor` supports standard tensor operations (clone, detach, share_memory_, save/load)
- New models accept the documented parameters and produce correctly shaped outputs
- `connected_components()` correctly handles disconnected and isolated-node graphs
- `FaceToEdge` handles both 3-vertex and 4-vertex face tensors
- `sparse_cross_entropy` handles mixed positive/negative/zero weights correctly
- `k_hop_subgraph` produces correct results for directed graphs
