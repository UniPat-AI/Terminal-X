# Graph Neural Network Library Development Roadmap

## Overview

This development phase centers on three strategic goals: building a foundational knowledge graph embedding (KGE) framework, significantly expanding the library's suite of message-passing and aggregation operators, and introducing a metrics-driven approach to model explainability.

The KGE module is the most architecturally significant addition. It establishes a new `kge` sub-package under the neural network module, with a shared base class that provides common infrastructure (embedding tables, data loading, training/evaluation loops) for three distinct scoring functions: a translation-based model, a bilinear diagonal model, and a complex-valued embedding model. This shared-base design means the KGE module is both a feature contribution and an architectural pattern that future embedding models will follow.

In parallel, the release delivers a wave of new neural network operators spanning dense attention layers, graph transformers, anti-symmetric convolutions for stable deep networks, non-trainable propagation layers, point cloud convolutions, molecular force field models, and four new adaptive readout aggregations. These operators are independent of each other and of the KGE module, but they share a common motivation: broadening the library's coverage of published GNN architectures so users can experiment without leaving the ecosystem. The release also strengthens the utility and transform layers with new data manipulation primitives (padding, deduplication, one-hot encoding, tensor selection, nested tensor conversion) and adds quantitative explainability metrics that complement the existing explanation framework.

Existing code under `torch_geometric.nn.conv`, `torch_geometric.nn.aggr`, `torch_geometric.nn.dense`, `torch_geometric.nn.models`, `torch_geometric.transforms`, and `torch_geometric.utils` provides the patterns and base classes to follow.

---

## Goals

We plan to deliver the following capabilities, organized around three priorities:

1. **Knowledge Graph Embeddings (Target 1)** — the most architecturally significant addition, establishing a reusable KGE framework with a shared base class and three scoring models for link prediction.
2. **Expanded operator coverage (Targets 2–6)** — dense attention layers, temporal encoding, graph transformers, molecular force field models, and adaptive readout aggregations that broaden the range of GNN architectures users can build without external code.
3. **Transforms, utilities, and tooling (Targets 7–12)** — data manipulation primitives (padding, deduplication, one-hot, selection, nested tensors), quantitative explainability metrics, neighborhood trimming, and model summary inspection.

---

## Target 1: Knowledge Graph Embedding Module

Knowledge graph completion is a major application area that the library currently does not address. Users need a way to learn entity and relation embeddings from knowledge graphs and evaluate link prediction quality, all within the library's existing training paradigm.

### Requirements

1. **`nn/kge/` sub-package** (new directory):

Create a KGE framework consisting of a base class and three concrete models.

2. **`nn/kge/base.py`**: A `KGEModel` base class (extending `torch.nn.Module`) that provides:
- Constructor accepting `num_nodes`, `num_relations`, `hidden_channels`, and an optional `sparse` flag for sparse gradient support.
- `node_emb` and `rel_emb` as `torch.nn.Embedding` layers.
- Abstract interface: `forward(head_index, rel_type, tail_index)` returning per-triplet scores, `loss(head_index, rel_type, tail_index)` returning a scalar loss, `loader(head_index, rel_type, tail_index, **kwargs)` returning a mini-batch loader, and `test(head_index, rel_type, tail_index, batch_size, log, k=10)` returning `(mean_rank, hits_at_k)`. The `k` parameter defaults to `10` (i.e., Hits@10 is reported by default).
- A `reset_parameters` method.

3. **`nn/kge/transe.py`**: `TransE` — models relations as translations in embedding space. The scoring function is the negative L_p norm of `(head + relation - tail)`. Constructor adds `margin` (default 1.0) and `p_norm` (default 1.0) parameters.

4. **`nn/kge/complex.py`**: `ComplEx` — uses complex-valued embeddings with a Hermitian dot product scoring function. The scoring formula is `score(h, r, t) = Re(<h, r, conj(t)>)`, which expands to `sum(h_re * r_re * t_re + h_re * r_im * t_im + h_im * r_re * t_im - h_im * r_im * t_re)` over the hidden dimensions. Requires additional imaginary embedding tables `node_emb_im` and `rel_emb_im`.

5. **`nn/kge/distmult.py`**: `DistMult` — uses a diagonal bilinear scoring function: the element-wise product of head, relation, and tail embeddings, summed to a scalar.

6. **`nn/kge/__init__.py`**: Export `KGEModel`, `TransE`, `ComplEx`, `DistMult`.

7. **`nn/__init__.py`**: Make all KGE classes importable via `from torch_geometric.nn import TransE, ComplEx, DistMult`.

String representations should follow the pattern `ModelName(num_nodes, num_relations=R, hidden_channels=H)`.

---

## Target 2: Dense Graph Attention Convolution

Dense (batched adjacency matrix) variants of GNN layers enable integration with architectures that operate on fixed-size graph representations. A dense version of Graph Attention Networks is needed to complement the existing sparse `GATConv`.

### Requirements

1. **`nn/dense/dense_gat_conv.py`** (new file):

A `DenseGATConv` layer that operates on dense adjacency matrices and batched node feature tensors (shape `[B, N, F]`). It should:
- Accept `in_channels`, `out_channels`, `heads` (default 1), `concat` (default True), `negative_slope` (default 0.2), `dropout` (default 0.0), `bias` (default True).
- Apply a shared linear transformation via a `lin` parameter, then compute attention coefficients using learnable `att_src` and `att_dst` vectors.
- Support optional `mask` tensors to indicate valid nodes per graph in the batch.
- Support adjacency broadcasting (a single `[N, N]` adjacency shared across a `[B, N, F]` batch).
- String representation: `DenseGATConv(in, out, heads=H)`.

2. **`nn/dense/__init__.py`**: Export `DenseGATConv`.

---

## Target 3: Temporal Encoding

Temporal graph networks need a way to encode continuous timestamps into fixed-dimensional vectors. The library already provides `PositionalEncoding` for general positional information; a companion `TemporalEncoding` is needed for time-aware models.

### Requirements

1. **`nn/encoding.py`** (modify existing file):

Add a `TemporalEncoding` module alongside the existing `PositionalEncoding`. It maps scalar time values to vectors using a cosine projection with exponentially decreasing frequencies. Constructor accepts `out_channels`. String representation: `TemporalEncoding(out_channels)`.

2. **`nn/__init__.py`**: Export `TemporalEncoding` alongside the existing `PositionalEncoding`.

---

## Target 4: New Convolutional Layers

Four new message-passing layers address distinct architectural needs: stable deep propagation, non-trainable signal diffusion, general graph transformers, and 3D point cloud processing.

### Requirements

1. **`nn/conv/simple_conv.py`** (new file): `SimpleConv` — a non-trainable propagation layer that passes (optionally weighted) neighbor features through a configurable aggregation scheme. Accepts `aggr` (aggregation type, default `"sum"`) and `combine_root` (how to combine root node features: `None`, `"sum"`, or `"cat"`). String representation: `SimpleConv()`.

2. **`nn/conv/antisymmetric_conv.py`** (new file): `AntiSymmetricConv` — ensures stable deep GNN propagation by using anti-symmetric weight matrices. Accepts `in_channels`, an optional `phi` message-passing module (defaults to `GCNConv`), `num_iters` (default 1), `epsilon` (default 0.1), `gamma` (default 0.1), and activation. The `forward` method accepts `(x, edge_index, edge_weight=None)`, where `edge_weight` is an optional per-edge scalar weight tensor passed through to the inner `phi` convolution. String representation: `AntiSymmetricConv(in_channels, phi=..., num_iters=N, epsilon=E, gamma=G)`, where `in_channels` is the first positional argument.

3. **`nn/conv/gps_conv.py`** (new file): `GPSConv` — a General, Powerful, Scalable graph transformer layer combining local message passing with global multi-head self-attention. Accepts `channels`, a `conv` MessagePassing module, `heads`, `dropout`, `attn_dropout`, `act`, and `norm`. The `norm` parameter accepts either a module instance or a string (`'batch_norm'` or `'layer_norm'`) that will be resolved to the corresponding normalization layer. Includes a `reset_parameters()` method that resets all learnable sub-modules. Supports optional `batch` argument to restrict attention within individual graphs. String representation: `GPSConv(channels, conv=..., heads=H)`.

4. **`nn/conv/point_gnn_conv.py`** (new file): `PointGNNConv` — processes 3D point clouds using position-aware message passing with alignment offsets. Accepts three MLP modules: `mlp_h` (offset prediction), `mlp_f` (edge feature computation from relative positions and neighbor features), and `mlp_g` (node update after aggregation). String representation uses a multi-line format following PyTorch's convention for modules with multiple sub-modules: `PointGNNConv(\n  mlp_h=MLP(...),\n  mlp_f=MLP(...),\n  mlp_g=MLP(...),\n)`.

5. **`nn/conv/__init__.py`**: Export all four new layers.

---

## Target 5: GNNFF Molecular Force Field Model

Molecular dynamics simulations require models that predict per-atom forces from atomic numbers and 3D positions. The Graph Neural Network Force Field architecture provides this capability.

### Requirements

1. **`nn/models/gnnff.py`** (new file):

A `GNNFF` model that predicts 3D force vectors from atomic numbers `z` and positions `pos`. Constructor accepts `hidden_node_channels`, `hidden_edge_channels`, `num_layers`, and optional `cutoff` distance. The forward method `forward(z, pos)` returns a tensor of shape `(num_atoms, 3)` with dtype `torch.float` (float32). Includes `reset_parameters()`.

2. **`nn/models/__init__.py`**: Export `GNNFF`.

---

## Target 6: Adaptive Readout Aggregations

Graph-level tasks require permutation-aware (or intentionally permutation-breaking) readout functions beyond simple sum/mean/max. Four new aggregation operators provide different inductive biases.

### Requirements

1. **`nn/aggr/deep_sets.py`** (new file): `DeepSetsAggregation` — implements the Deep Sets pattern: apply a local neural network to each element, sum-aggregate, then apply a global neural network. Accepts optional `local_nn` and `global_nn`. String representation: `DeepSetsAggregation(local_nn=<local_repr>, global_nn=<global_repr>)` where `<local_repr>` and `<global_repr>` are the string representations of the respective sub-networks (flat single-line format, not the default multi-line Module format).

2. **`nn/aggr/mlp.py`** (new file): `MLPAggregation` — a non-permutation-invariant aggregation that flattens elements (padded to `max_num_elements`) and processes through an MLP. Accepts `in_channels`, `out_channels`, `max_num_elements`, and MLP keyword arguments. String representation: `MLPAggregation(in, out, max_num_elements=M)`.

3. **`nn/aggr/set_transformer.py`** (new file): `SetTransformerAggregation` — uses multi-head attention with seed vectors for set-level pooling. Accepts `channels`, `num_seed_points`, `num_encoder_blocks`, `num_decoder_blocks`, `heads`, `concat`, `layer_norm`, `dropout`. Constructor defaults: `num_seed_points=1`, `num_encoder_blocks=1`, `num_decoder_blocks=1`, `heads=1`, `concat=True`, `layer_norm=False`, `dropout=0.0`. String representation: `SetTransformerAggregation(channels, num_seed_points=N, heads=H, layer_norm=bool, dropout=D)`, where `channels` is the first positional argument.

4. **`nn/aggr/gru.py`** (new file): `GRUAggregation` — treats the set as a sequence and returns the final GRU hidden state. Accepts `in_channels`, `out_channels`, and GRU keyword arguments. String representation: `GRUAggregation(in, out)`.

5. **`nn/aggr/__init__.py`**: Export all four new aggregations.

All aggregations follow the standard `Aggregation` base class interface: `forward(x, index)` where `x` is the feature matrix and `index` assigns each row to a group.

---

## Target 7: Pad Transform

Batching graphs of different sizes for dense operations requires padding node and edge tensors to uniform dimensions. A flexible padding transform is needed that works with both homogeneous and heterogeneous graphs.

### Requirements

1. **`transforms/pad.py`** (new file):

A `Pad` transform accepting `max_num_nodes` (int or dict of node-type to int), optional `max_num_edges`, `node_pad_value`, `edge_pad_value`, `mask_pad_value`, and `exclude_keys`. When `max_num_edges` is not specified, the number of edges is padded to `max_num_nodes²` for homogeneous graphs, or `max_num_nodes_src × max_num_nodes_dst` for each edge type in heterogeneous graphs. Attributes listed in `exclude_keys` are removed from the output entirely. Non-tensor attributes (e.g., scalar metadata) are preserved unchanged. The `node_pad_value` and `edge_pad_value` must be numeric (int/float), a `Padding` instance, or a dict; passing other types (e.g., strings) should raise `ValueError`. String representation: `Pad(max_num_nodes=N, max_num_edges=E, node_pad_value=<padding_repr>, edge_pad_value=<padding_repr>)`.

The padding value system is hierarchical, built on a common abstract base class `Padding` (with an abstract method `get_value(store_type=None, attr_name=None)` returning a numeric value). All padding value types inherit from `Padding`, and `Padding` itself must also be importable from `torch_geometric.transforms.pad`:
- `UniformPadding(value=0.0)` — same value everywhere. The `value` parameter defaults to `0.0`, so `UniformPadding()` is valid and returns `0.0` for all queries. Passing a non-numeric `value` should raise `ValueError`. String representation: `UniformPadding(value=V)`.
- `AttrNamePadding(mapping, default=0.0)` — different values per attribute name. The `mapping` argument must be a `dict` with string keys. The `default` parameter (defaults to `0.0`) is returned for attribute names not present in `mapping`. Values in the mapping can be plain numbers or `UniformPadding` instances (not `NodeTypePadding` or `EdgeTypePadding`). Passing a non-dict `mapping`, a non-string key, or a disallowed value type should raise `ValueError`.
- `NodeTypePadding(mapping, default=0.0)` / `EdgeTypePadding(mapping, default=0.0)` — different values per node/edge type. The `default` parameter (defaults to `0.0`) is returned for store types not present in `mapping`. Values in the mapping can be `AttrNamePadding`, `UniformPadding`, or plain numbers (treated as uniform padding for that type). For `EdgeTypePadding`, mapping keys must be `(src_type, rel_type, dst_type)` 3-tuples; non-tuple keys or tuples whose length is not 3 should raise `ValueError`.

Padded edges should point from the first padded node to itself (self-loops on a virtual padding node). Raise `AssertionError` if the data already has more nodes/edges than the maximum. When `max_num_nodes` is a dict, it must cover every node type present in the data; a missing node type should also raise `AssertionError`. Boolean mask attributes should be padded with `mask_pad_value`.

2. **`transforms/__init__.py`**: Export `Pad`.

---

## Target 8: RemoveDuplicatedEdges Transform

Graphs may contain duplicate edges (same source-target pair appearing multiple times). A deduplication transform that optionally aggregates edge attributes is needed.

### Requirements

1. **`transforms/remove_duplicated_edges.py`** (new file):

A `RemoveDuplicatedEdges` transform that merges duplicate edges. Accepts `key` (list of edge attribute names to merge, default `["edge_attr", "edge_weight"]`) and `reduce` (reduction operation, default `"add"`). String representation: `RemoveDuplicatedEdges()`.

2. **`transforms/__init__.py`**: Export `RemoveDuplicatedEdges`.

---

## Target 9: New Utility Functions

Several new utility functions provide common building blocks for data manipulation and model analysis.

### Requirements

1. **`utils/one_hot.py`** (new file): `one_hot(index, num_classes=None, dtype=None)` — memory-efficient one-hot encoding. Returns a float tensor by default.

2. **`utils/select.py`** (new file): `select(src, index_or_mask, dim)` — unified selection by integer index or boolean mask, working on both tensors and lists. Also `narrow(src, dim, start, length)` for contiguous slicing on tensors and lists.

3. **`utils/nested.py`** (new file): `to_nested_tensor(x, batch=None, ptr=None, batch_size=None)` — converts a batched tensor to a PyTorch nested tensor using batch assignment or pointer vectors. If both `batch` and `ptr` are `None`, the entire tensor is treated as a single sequence (all elements belong to batch 0). `from_nested_tensor(nested, return_batch=False)` — converts back to a contiguous tensor. The returned tensor is a view into the nested tensor's storage (zero-copy); in-place modifications to the output will also modify the nested tensor. Raises `ValueError` if the inner tensors have incompatible trailing dimensions.

4. **`utils/embedding.py`** (new file): `get_embeddings(model, *args, **kwargs)` — extracts intermediate output embeddings from all `MessagePassing` layers in a model. If no `MessagePassing` layers are found, emits a `UserWarning` with the message `"The 'model' does not have any 'MessagePassing' layers"`.

5. **`utils/__init__.py`**: Export `one_hot`, `select`, `narrow`, `to_nested_tensor`, `from_nested_tensor`, `get_embeddings`.

---

## Target 10: Explainability Metrics

The existing explainability framework produces explanations but lacks quantitative evaluation tools. A metrics sub-module is needed to measure explanation quality against ground truth and against model behavior.

**Prerequisite API changes** (must be implemented before the metrics):

1. **`Explainer` constructor**: Add `explanation_type` as a required positional parameter. The updated constructor signature is: `Explainer(model, algorithm, explanation_type, model_config, node_mask_type=None, edge_mask_type=None, threshold_config=None)`. Valid `explanation_type` values are `'model'` or `'phenomenon'`. Store it as `self.explanation_type`.
2. **`ModelMode` enum**: Expand from `{classification, regression}` to `{binary_classification, multiclass_classification, regression}`. The `ModelConfig` must accept `mode='multiclass_classification'` (or `'binary_classification'`).
3. **`Explainer` helper methods**: The fidelity and unfaithfulness metric functions take `(explainer, explanation)` as arguments and use `explainer.explanation_type`, `explainer.model_config`, and the following helper methods to compute scores:
   - `get_prediction(explanation)` — runs `self.model` on the data stored in `explanation` (using its `x`, `edge_index`, etc.) and returns the model's output prediction.
   - `get_masked_prediction(explanation)` — applies the explanation's masks (`node_mask`, `edge_mask`) to the input data, runs the model on the masked data, and returns the prediction.
   - `get_target(explanation)` — for `explanation_type='phenomenon'`, returns `explanation.target`; for `explanation_type='model'`, returns the model's hard prediction (argmax of model output).

### Requirements

1. **`explain/metric/` sub-package** (new directory):

2. **`explain/metric/fidelity.py`**: Three functions:

- `fidelity(explainer, explanation)` — evaluates how faithfully an explanation captures model behavior by comparing predictions with and without the explanation mask. Returns `(pos_fidelity, neg_fidelity)`. The computation depends on `explanation_type`: for `'model'` type, `pos_fidelity = 1 - mean(complement_pred == original_pred)` and `neg_fidelity = 1 - mean(masked_pred == original_pred)`, where `original_pred` is the hard prediction (argmax) from `get_target`, `masked_pred` is the hard prediction from `get_masked_prediction`, and `complement_pred` is the hard prediction when the complement of the mask is applied. For `'phenomenon'` type, `pos_fidelity = mean(abs((original_pred == target) - (complement_pred == target)))` and `neg_fidelity = mean(abs((original_pred == target) - (masked_pred == target)))`, where `target` comes from `get_target`.

- `characterization_score(pos_fidelity, neg_fidelity, pos_weight, neg_weight)` — combines positive and negative fidelity into a single score using the **weighted harmonic mean** formula. The weights must sum to 1.0. Computation: `denom = (pos_weight / pos_fidelity) + (neg_weight / (1.0 - neg_fidelity))`, then `charact = 1.0 / denom`. For example, with `pos_fidelity=0.6, neg_fidelity=0.2, pos_weight=0.2, neg_weight=0.8`: `denom = 0.2/0.6 + 0.8/0.8 = 0.333 + 1.0 = 1.333`, `charact = 1/1.333 = 0.75`.

- `fidelity_curve_auc(pos_fidelity, neg_fidelity, x)` — computes the area under the fidelity characterization curve. The curve is `y = pos_fidelity / (1.0 - neg_fidelity)`, and the AUC is computed via `torch.trapezoid(y, x)`. Also define a helper `auc(x, y)` that validates `x` is in ascending order and returns `torch.trapezoid(y, x)`.

3. **`explain/metric/faithfulness.py`**: `unfaithfulness(explainer, explanation, top_k=None)` — measures how much predictions change when features are perturbed according to the explanation mask. Returns a scalar between 0 and 1.

4. **`explain/metric/basic.py`**: `groundtruth_metrics(pred_mask, target_mask, metrics=None, threshold=0.5)` — compares predicted explanation masks against ground-truth masks, returning `(accuracy, recall, precision, f1_score, auroc)`.

5. **`explain/metric/__init__.py`**: Export `groundtruth_metrics`, `fidelity`, `characterization_score`, `fidelity_curve_auc`, `unfaithfulness`.

6. **`explain/__init__.py`**: Re-export all metrics via `from .metric import *`.

---

## Target 11: trim_to_layer Utility

When using neighborhood sampling with multi-layer GNNs, each layer only needs the nodes and edges relevant to its own hop. A utility to trim batched data to the minimal representation per layer reduces unnecessary computation.

### Requirements

1. **`utils/trim_to_layer.py`** (new file):

`trim_to_layer(layer, num_sampled_nodes_per_hop, num_sampled_edges_per_hop, x, edge_index, edge_attr=None)` — trims node features, edge indices, and optional edge attributes to only include data needed for the given layer and beyond. `num_sampled_nodes_per_hop` is a list of length `num_layers + 1`, where index `i` gives the count of nodes sampled at hop `i` (index 0 = seed nodes). `num_sampled_edges_per_hop` is a list of length `num_layers`, where index `i` gives the count of edges at hop `i`. For a given `layer`, keep only the first `sum(num_sampled_nodes_per_hop[layer:])` nodes and the first `sum(num_sampled_edges_per_hop[layer:])` edges, slicing `x[:total_nodes]`, `edge_index[:, :total_edges]`, and `edge_attr[:total_edges]`. Returns `(x_trimmed, edge_index_trimmed, edge_attr_trimmed)` as a tuple. Works with both homogeneous inputs (tensors) and heterogeneous inputs (dicts keyed by node/edge types). For heterogeneous inputs, `num_sampled_nodes_per_hop` is a dict mapping each node type to its per-hop count list, and `num_sampled_edges_per_hop` is a dict mapping each edge type tuple to its per-hop count list; each type is trimmed independently.

2. **`utils/__init__.py`**: Export `trim_to_layer`.

---

## Target 12: Model Summary Utility

Users need a way to inspect model architecture, layer shapes, and parameter counts in a tabular format, similar to Keras `model.summary()`, but aware of graph neural network specifics (MessagePassing layers as default leaf modules).

### Requirements

1. **`nn/summary.py`** (new file):

`summary(model, *args, max_depth=3, leaf_module=MessagePassing, **kwargs)` — runs a forward pass with the given arguments to determine input/output shapes at each layer, and returns a formatted table string. The `max_depth` parameter controls the maximum depth of nested layers to display; any layers deeper than this depth will not be included in the table (root is depth 0, its direct children are depth 1, etc.).

2. **Output format**: Use the `tabulate` library (`import tabulate`) with `tablefmt='psql'` to generate the table. This produces tables with `+---+` top/bottom borders and `| |` cell separators. The table columns must be: `Layer`, `Input Shape`, `Output Shape`, `#Param`. When a layer receives multiple positional tensor arguments (e.g., `x` and `edge_index`), display all their shapes in the Input Shape cell (e.g., `[100, 32], [2, 20]`). Modules with zero trainable parameters should display `--` in the `#Param` column. The `#Param` value reports the total number of trainable parameters accessible from that module, including all descendant submodules (i.e., `sum(p.numel() for p in module.parameters())`). Modules whose `forward()` is never called during the forward pass (e.g., container modules like `ModuleList`) will not trigger hooks; display `--` for their Input Shape and Output Shape.

3. **Layer column tree-style prefixes**: The Layer column uses Unicode tree prefixes to indicate module hierarchy. The root module has no prefix. Direct children (depth 1) use `├─` prefix. Deeper descendants (depth > 1) use `│    └─` prefix (with `│` and 4 spaces per ancestor level). The format is `prefix(name)ClassName`, where `name` comes from `nn.Module._modules` keys. Each registered submodule key must appear in the output, even if the same module instance is registered under multiple keys (reused layers). For example:
```
| GCN                 |
| ├─(act)ReLU         |
| ├─(convs)ModuleList |
| │    └─(0)GCNConv   |
| │    └─(1)GCNConv   |
```
For deeper nesting (depth > 2), add additional `│    ` for each ancestor level: `│    │    └─(name)Type`.

The `leaf_module` parameter controls which module type is treated as a leaf (default: `MessagePassing`). When `leaf_module=None`, all layers are expanded (no module is treated as a leaf). Supports heterogeneous models via `to_hetero`, JIT-scripted models (`torch.jit.ScriptModule`), and models with `ModuleDict`. For JIT-scripted models, Input Shape and Output Shape columns should display `'--'` for all ScriptModule layers. The module hierarchy (children) and parameter counts should still be reported; JIT children appear as `RecursiveScriptModule`.

4. **`nn/__init__.py`**: Export `summary`.

---

## Completion Criteria

- All new classes and functions importable from their documented paths
- Existing APIs remain unchanged (backward compatibility)
- KGE models support the full train/evaluate workflow: forward scoring, loss computation, mini-batch loading, and rank-based evaluation
- All new convolution layers support both `edge_index` tensor and `SparseTensor` adjacency inputs
- Transforms work on both homogeneous `Data` and heterogeneous `HeteroData` objects where applicable
- Utility functions handle both tensor and list inputs where documented
