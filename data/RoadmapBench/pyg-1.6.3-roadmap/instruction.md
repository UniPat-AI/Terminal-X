# Graph Neural Network Framework Enhancement Roadmap

## Overview

This library is a deep learning framework for graph-structured and irregular data, providing a comprehensive collection of graph neural network operators, data loaders, and utility functions built on top of PyTorch. The framework is evolving to support increasingly sophisticated GNN architectures while introducing normalisation techniques that enable training deeper networks without performance degradation.

---

## Goals

Our primary goal for this development cycle is to substantially expand the library's catalogue of graph convolution operators with modern architectures drawn from recent research. The centrepiece additions include a principal neighbourhood aggregation operator that combines multiple aggregation functions with degree-based scaling, a transformer-style attention convolution, and the GCNII convolution that enables very deep GCN stacking through initial residual connections and identity mapping. Alongside these, we introduce the GENConv operator and a complementary deep GCN layer wrapper that together form a complete framework for building and training extremely deep graph neural networks.

In parallel, we plan to add a suite of graph-level normalisation layers — layer normalisation, pair normalisation, and message normalisation — that are essential building blocks for stabilising deep GNN training. Finally, we will introduce utility functions for graph analysis (homophily ratio computation) and a transform for converting directed graphs to undirected ones.

The existing convolution operators in `torch_geometric/nn/conv/` (e.g., `GCNConv` in `gcn_conv.py`, `SAGEConv` in `sage_conv.py`) all follow the same pattern: inherit from `MessagePassing`, implement `reset_parameters()`, `forward()`, `message()`, and `__repr__()`. All new operators should follow this established pattern. Similarly, the existing normalisation layers in `torch_geometric/nn/norm/` (e.g., `BatchNorm`, `InstanceNorm`) provide the template for new normalisations.

The following capabilities are planned for this release:

- **Target 1: Principal Neighbourhood Aggregation Convolution** — A multi-aggregator, multi-scaler convolution operator with degree-based normalisation and optional tower architecture
- **Target 2: Transformer-Style Graph Convolution** — An attention-based convolution using multi-head dot-product attention with optional edge features and skip connections
- **Target 3: GCN-Family Convolutions (GCNII and Cluster-GCN)** — Two new GCN variants: one enabling very deep networks via initial residual connections, and one for efficient cluster-based training with diagonal enhancement
- **Target 4: Deep GCN Framework (GENConv + DeepGCNLayer)** — A generalised convolution with learnable aggregation schemes paired with a layer wrapper supporting multiple skip connection strategies
- **Target 5: Graph Normalisation Layers** — Three normalisation techniques (layer norm, pair norm, message norm) that stabilise deep GNN training
- **Target 6: Graph Utilities and Transforms** — A homophily ratio computation utility and a directed-to-undirected graph transform

---

## Target 1: Principal Neighbourhood Aggregation Convolution

Graph neural networks that rely on a single aggregation function (e.g., sum or mean) are provably limited in their expressive power. Principal Neighbourhood Aggregation (PNA) addresses this by combining multiple aggregation functions with multiple degree-based scaling functions, producing a richer neighbourhood representation. This operator also supports an optional tower architecture that processes feature subsets independently before combining them.

A typical usage: create a PNA convolution with chosen aggregators and scalers, passing a pre-computed degree histogram from the training set, then call it on node features and edge indices just like any other convolution.

### Requirements

1. **`PNAConv` class** — importable from `torch_geometric.nn.conv`, inheriting from `MessagePassing`.
   - Constructor signature: `PNAConv(in_channels, out_channels, aggregators, scalers, deg, edge_dim=None, towers=1, pre_layers=1, post_layers=1, divide_input=False, **kwargs)`
   - `aggregators`: a list of aggregation function names. Supported values: `"sum"`, `"mean"`, `"min"`, `"max"`, `"var"`, `"std"`.
   - `scalers`: a list of scaling function names. Supported values: `"identity"`, `"amplification"`, `"attenuation"`, `"linear"`, `"inverse_linear"`.
   - `deg`: a `Tensor` containing the histogram of in-degrees of the training set, used for computing degree-based scaling normalisation.
   - `edge_dim` (int or None): when provided, edge features of this dimensionality are incorporated by a linear projection and concatenated with node pair features before pre-aggregation processing.
   - `towers` (int): number of independent processing towers. When `towers > 1`, the input features are divided among towers (if `divide_input=True`) or replicated (if `False`), each tower applies its own pre-MLP, then aggregation results from all towers are concatenated and processed by a post-MLP and a final linear projection.
   - `pre_layers` / `post_layers` (int): number of MLP layers applied before / after aggregation within each tower.
   - `divide_input` (bool): if `True`, splits input features across towers; if `False`, each tower receives all input features.
   - `forward(x, edge_index, edge_attr=None)` → `Tensor`: performs the PNA convolution.
   - `reset_parameters()`: resets all learnable parameters.
   - `__repr__()` returns a string in the format `PNAConv({in_channels}, {out_channels}, towers={towers}, edge_dim={edge_dim})`, e.g. `'PNAConv(16, 32, towers=4, edge_dim=3)'`.

2. **Custom aggregation** — The `aggregate` method must implement the full combinatorial aggregation. For each aggregator in the list, compute that aggregation over incoming messages. Then for each scaler, scale the aggregated result using degree-based normalisation derived from the `deg` histogram. The output of aggregation for each tower is the concatenation of all (aggregator × scaler) combinations.

---

## Target 2: Transformer-Style Graph Convolution

Standard GNN attention mechanisms (e.g., GAT) compute attention using a single-layer neural network. Transformer-style attention instead uses multi-head dot-product attention between query and key projections, which has shown improved performance on semi-supervised classification tasks. This operator additionally supports optional edge feature integration and a learnable skip connection.

A typical usage: create a `TransformerConv` with a specified number of attention heads, optionally pass edge features alongside node features, and receive multi-head attended output.

### Requirements

1. **`TransformerConv` class** — importable from `torch_geometric.nn.conv`, inheriting from `MessagePassing`.
   - Constructor signature: `TransformerConv(in_channels, out_channels, heads=1, concat=True, beta=None, dropout=0., edge_dim=None, bias=True, **kwargs)`
   - `in_channels`: integer for homogeneous graphs, or a 2-tuple `(int, int)` for bipartite graphs where source and target nodes have different feature dimensions.
   - `out_channels`: output feature size per attention head.
   - `heads` (int): number of attention heads. Default `1`.
   - `concat` (bool): if `True`, output is the concatenation of all heads (`heads * out_channels`); if `False`, heads are averaged (`out_channels`). Default `True`.
   - `beta` (float or None): if not None, enables a learnable skip connection coefficient initialised to `beta`. Default `None`.
   - `dropout` (float): dropout probability applied to attention weights. Default `0.`.
   - `edge_dim` (int or None): if set, edge features of this dimensionality are linearly projected and added to the attention key-value computation. Default `None`.
   - `bias` (bool): additive bias. Default `True`.
   - `forward(x, edge_index, edge_attr=None)` → `Tensor`: supports both homogeneous (`Tensor`) and bipartite (`Tuple[Tensor, Tensor]`) node feature inputs.
   - `reset_parameters()`: resets all linear layers.
   - `__repr__()` returns a string in the format `TransformerConv({in_channels}, {out_channels}, heads={heads})`, following the same pattern as `GATConv`. When `in_channels` is a tuple, it is shown as-is, e.g. `'TransformerConv((8, 16), 32, heads=2)'`.

---

## Target 3: GCN-Family Convolutions (GCNII and Cluster-GCN)

Two new convolutions extend the GCN architecture family. The first, GCNII (from the "Simple and Deep Graph Convolutional Networks" paper), enables training very deep GCNs by combining an initial residual connection with an identity mapping. The second, Cluster-GCN, is designed for efficient training on large graphs using cluster-based minibatching with a diagonal enhancement term.

### Requirements

1. **`GCN2Conv` class** — importable from `torch_geometric.nn.conv`, inheriting from `MessagePassing`.
   - Constructor signature: `GCN2Conv(channels, alpha, theta=None, layer=None, shared_weights=True, cached=False, add_self_loops=True, normalize=True, **kwargs)`
   - `channels` (int): input AND output feature size (must be the same dimensionality).
   - `alpha` (float): strength of the initial residual connection (mixes between propagated features and initial features `x_0`).
   - `theta` (float or None): hyperparameter controlling identity mapping strength. Default `None`.
   - `layer` (int or None): layer index. When both `theta` and `layer` are provided, `beta = log(theta/layer + 1)`. When either `theta` or `layer` is `None`, `beta` defaults to `1.0`. Default `None`.
   - `shared_weights` (bool): if `True`, uses a single weight matrix; if `False`, uses two separate weight matrices (GCNII* variant). Default `True`.
   - `cached` (bool): if `True`, caches the normalised adjacency matrix on first call. Default `False`.
   - `add_self_loops` / `normalize` (bool): control self-loop addition and symmetric normalisation. Both default `True`.
   - When `shared_weights=False` (GCNII* variant), the convolution uses two separate weight matrices; the second is exposed as the `weight2` parameter. When `True`, a single weight matrix is used.
   - `forward(x, x_0, edge_index, edge_weight=None)` → `Tensor`: note the unique `x_0` parameter — this is the **initial** node feature representation from the input layer, used for the residual connection.
   - `reset_parameters()`: resets weights and clears cached adjacency.
   - `__repr__()` returns a string in the format `GCN2Conv({channels}, alpha={alpha}, beta={beta})`, e.g. `'GCN2Conv(16, alpha=0.2, beta=1.0)'`.

2. **`ClusterGCNConv` class** — importable from `torch_geometric.nn.conv`, inheriting from `MessagePassing`.
   - Constructor signature: `ClusterGCNConv(in_channels, out_channels, diag_lambda=0., add_self_loops=True, bias=True, **kwargs)`
   - `in_channels` / `out_channels` (int): input/output feature dimensions.
   - `diag_lambda` (float): diagonal enhancement value λ that adds a scaled self-contribution. Default `0.`.
   - `add_self_loops` (bool): Default `True`.
   - `bias` (bool): Default `True`.
   - `forward(x, edge_index, size=None)` → `Tensor`.
   - `reset_parameters()`: reinitialises all learnable parameters.
   - `__repr__()` returns a string in the format `ClusterGCNConv({in_channels}, {out_channels}, diag_lambda={diag_lambda})`, e.g. `'ClusterGCNConv(16, 32, diag_lambda=1.0)'`.

---

## Target 4: Deep GCN Framework (GENConv + DeepGCNLayer)

Training very deep GNNs (dozens of layers) requires both a suitable aggregation operator and a principled skip-connection strategy. The GENConv operator provides learnable aggregation with softmax attention or power-mean schemes, while the DeepGCNLayer wraps any convolution operator with configurable skip connections (pre-activation residual, post-activation residual, dense, or plain).

A typical usage: create a `GENConv` as the convolution, wrap it with a `DeepGCNLayer` using `block="res+"` for pre-activation residual connections, stack many such layers, and train a very deep GNN.

### Requirements

1. **`GENConv` class** — importable from `torch_geometric.nn.conv`, inheriting from `MessagePassing`.
   - Constructor signature: `GENConv(in_channels, out_channels, aggr='softmax', t=1.0, learn_t=False, p=1.0, learn_p=False, msg_norm=False, learn_msg_scale=False, norm='batch', num_layers=2, eps=1e-7, **kwargs)`
   - `in_channels` / `out_channels` (int): feature dimensions.
   - `aggr` (str): aggregation scheme. Supported values: `"softmax"` (weighted softmax aggregation with temperature `t`), `"softmax_sg"` (same but with stop-gradient on attention weights), `"power"` (generalised power-mean aggregation with exponent `p`). Default `"softmax"`.
   - `t` (float) / `learn_t` (bool): inverse temperature for softmax aggregation; learnable when `learn_t=True`. Default `1.0`, `False`.
   - `p` (float) / `learn_p` (bool): exponent for power-mean aggregation; learnable when `learn_p=True`. Default `1.0`, `False`.
   - `msg_norm` (bool) / `learn_msg_scale` (bool): if `True`, applies `MessageNorm` after aggregation; scale factor is learnable when `learn_msg_scale=True`. Default both `False`.
   - `norm` (str): normalisation for internal MLP — `"batch"`, `"layer"`, or `"instance"`. Default `"batch"`.
   - `num_layers` (int): number of MLP layers after aggregation. Default `2`.
   - `eps` (float): small constant added to messages. Default `1e-7`.
   - Supports **bipartite graphs**: `x` can be a single `Tensor` (homogeneous) or a tuple `(Tensor, Optional[Tensor])` (bipartite, where the second element may be `None`).
   - `forward(x, edge_index, edge_attr=None, size=None)` → `Tensor`.
   - `__repr__()` returns a string in the format `GENConv({in_channels}, {out_channels}, aggr={aggr})`, where `aggr` is shown without quotes, e.g. `'GENConv(16, 32, aggr=softmax)'`.

2. **`DeepGCNLayer` class** — importable from `torch_geometric.nn.models`, inheriting from `torch.nn.Module`.
   - Constructor signature: `DeepGCNLayer(conv=None, norm=None, act=None, block='res+', dropout=0., ckpt_grad=False)`
   - `conv`: the GNN convolution module.
   - `norm`: a normalisation module (e.g., `LayerNorm`, `BatchNorm`).
   - `act`: an activation module (e.g., `ReLU`).
   - `block` (str): skip connection type. Supported values:
     - `"res+"`: **pre-activation** — Norm → Act → Dropout → Conv → add residual
     - `"res"`: **post-activation** — Conv → Norm → Act → add residual
     - `"dense"`: Conv → Norm → Act → concatenate with input → Dropout
     - `"plain"`: Conv → Norm → Act → Dropout (no skip)
   - `dropout` (float): dropout probability. Default `0.`.
   - `ckpt_grad` (bool): use gradient checkpointing to save memory. Default `False`.
   - `forward(*args, **kwargs)` → `Tensor`: the first positional argument is `x` (node features); remaining args/kwargs are passed to the underlying conv.
   - `reset_parameters()`: resets conv and norm.
   - `__repr__()` returns `DeepGCNLayer(block={block_type})`.

---

## Target 5: Graph Normalisation Layers

Deep GNNs suffer from over-smoothing — node representations converge as more layers are stacked, making deep networks ineffective. Three normalisation techniques address this from different angles: layer normalisation computes per-graph statistics, pair normalisation enforces representation diversity by centering and scaling, and message normalisation rescales aggregated messages to match the scale of the node features.

### Requirements

1. **`LayerNorm` class** — importable from `torch_geometric.nn.norm`, inheriting from `torch.nn.Module`.
   - Constructor signature: `LayerNorm(in_channels, eps=1e-5, affine=True)`
   - `in_channels` (int): feature size.
   - `eps` (float): numerical stability constant. Default `1e-5`.
   - `affine` (bool): if `True`, creates learnable `weight` and `bias` parameters. Default `True`.
   - `forward(x, batch=None)` → `Tensor`: when `batch` is `None`, normalises globally across all nodes. When `batch` is provided (a LongTensor mapping each node to its graph index), normalises per-graph — each graph in the batch is normalised independently using its own mean and variance computed across all node features in that graph.
   - `reset_parameters()`: sets `weight` to ones, `bias` to zeros.
   - `__repr__()` returns `LayerNorm({in_channels})`.

2. **`PairNorm` class** — importable from `torch_geometric.nn.norm`, inheriting from `torch.nn.Module`.
   - Constructor signature: `PairNorm(scale=1., scale_individually=False, eps=1e-5)`
   - `scale` (float): scaling factor s. Default `1.`.
   - `scale_individually` (bool): if `True`, scales each node by its own L2 norm; if `False`, scales by the root mean squared norm across all nodes. Default `False`.
   - `eps` (float): numerical stability. Default `1e-5`.
   - `forward(x, batch=None)` → `Tensor`: first centers the features (subtracts mean per graph when batch is given, or global mean when None), then scales. Batch-aware: when `batch` is provided, centering and scaling are computed per-graph.
   - `__repr__()` returns `PairNorm()`.

3. **`MessageNorm` class** — importable from `torch_geometric.nn.norm`, inheriting from `torch.nn.Module`.
   - Constructor signature: `MessageNorm(learn_scale=False)`
   - `learn_scale` (bool): if `True`, the scaling parameter `s` is a learnable `Parameter`; otherwise fixed at `1.0`. Default `False`.
   - `forward(x, msg, p=2)` → `Tensor`: normalises `msg` by its Lp norm, then scales by the Lp norm of `x` times the scale factor `s`. Effectively: `normalize(msg) * ||x||_p * s`.
   - `reset_parameters()`: fills scale to `1.0`.
   - `__repr__()` returns `MessageNorm(learn_scale=True/False)`.

---

## Target 6: Graph Utilities and Transforms

Two utility additions support graph analysis workflows: a function to compute the homophily ratio of a graph (the fraction of edges connecting same-label nodes, a key metric in the graph learning literature), and a transform to convert directed graphs into undirected ones.

### Requirements

1. **`homophily_ratio` function** — importable from `torch_geometric.utils`.
   - Signature: `homophily_ratio(edge_index, y)` → `float`
   - `edge_index`: a `Tensor` of shape `[2, num_edges]` representing the graph's edges.
   - `y`: a `Tensor` of node labels.
   - Returns the fraction of edges `(i, j)` where `y[i] == y[j]`.
   - Must also accept `SparseTensor` as the first argument (instead of `Tensor`).

2. **`ToUndirected` transform** — importable from `torch_geometric.transforms`.
   - A callable class that converts a directed graph to an undirected one.
   - When the data object has an `edge_index` attribute, symmetrises the edge list so that every edge appears in both directions.
   - When the data object has an `adj_t` attribute (a `SparseTensor`), converts it to a symmetric adjacency.
   - Must handle `Data` objects that may or may not have these attributes without raising errors.
   - `__repr__()` returns `ToUndirected()`.

---

## Completion Criteria

- All new convolution classes (`PNAConv`, `TransformerConv`, `GCN2Conv`, `ClusterGCNConv`, `GENConv`) importable from `torch_geometric.nn.conv`
- `DeepGCNLayer` importable from `torch_geometric.nn.models`
- All normalisation layers (`LayerNorm`, `PairNorm`, `MessageNorm`) importable from `torch_geometric.nn.norm`
- `homophily_ratio` importable from `torch_geometric.utils`
- `ToUndirected` importable from `torch_geometric.transforms`
- Existing APIs remain unchanged (backward compatibility)
- All operators follow the established `MessagePassing` pattern where applicable
