#!/bin/bash
# solve.sh — Implements PyG 2.0.0 → 2.1.0 upgrade
# Strategy: copy new source files directly, then minimally patch __init__.py files
set -e
cd /app

# Fix numpy version (numpy 2.0 ABI breaks torch 1.13.0 .numpy() calls)
pip install -q 'numpy<2'

# ── Phase 1: nn/aggr package ─────────────────────────────────────────────────
mkdir -p torch_geometric/nn/aggr
cp /solution/new_files/nn/aggr/__init__.py torch_geometric/nn/aggr/__init__.py
cp /solution/new_files/nn/aggr/base.py      torch_geometric/nn/aggr/base.py
cp /solution/new_files/nn/aggr/basic.py     torch_geometric/nn/aggr/basic.py
cp /solution/new_files/nn/aggr/multi.py     torch_geometric/nn/aggr/multi.py
cp /solution/new_files/nn/aggr/lstm.py      torch_geometric/nn/aggr/lstm.py
cp /solution/new_files/nn/aggr/set2set.py   torch_geometric/nn/aggr/set2set.py
cp /solution/new_files/nn/aggr/attention.py torch_geometric/nn/aggr/attention.py
cp /solution/new_files/nn/aggr/scaler.py    torch_geometric/nn/aggr/scaler.py
cp /solution/new_files/nn/aggr/sort.py      torch_geometric/nn/aggr/sort.py
cp /solution/new_files/nn/aggr/quantile.py  torch_geometric/nn/aggr/quantile.py
cp /solution/new_files/nn/aggr/gmt.py       torch_geometric/nn/aggr/gmt.py
cp /solution/new_files/nn/aggr/equilibrium.py torch_geometric/nn/aggr/equilibrium.py
# resolver.py (required by aggr/base.py)
cp /solution/new_files/nn/resolver.py torch_geometric/nn/resolver.py

# Add aggr import to nn/__init__.py
python3 - <<'EOF'
import re
path = 'torch_geometric/nn/__init__.py'
content = open(path).read()
insert = "from .aggr import *  # noqa\n"
if 'from .aggr' not in content:
    content = content.replace("from .conv import *  # noqa\n", insert + "from .conv import *  # noqa\n")
    open(path, 'w').write(content)
    print("Added aggr import to nn/__init__.py")
else:
    print("aggr import already present")
EOF

# ── Phase 2: GroupAddRev (rev_gnn.py) ────────────────────────────────────────
cp /solution/new_files/nn/models/rev_gnn.py torch_geometric/nn/models/rev_gnn.py

# ── Phase 3: MaskLabel (mask_label.py) ───────────────────────────────────────
cp /solution/new_files/nn/models/mask_label.py torch_geometric/nn/models/mask_label.py

# ── Phase 4: DimeNetPlusPlus (dimenet.py + dimenet_utils.py) ─────────────────
cp /solution/new_files/nn/models/dimenet.py       torch_geometric/nn/models/dimenet.py
cp /solution/new_files/nn/models/dimenet_utils.py torch_geometric/nn/models/dimenet_utils.py

# MLP (required by basic_gnn.py v2.1.0)
cp /solution/new_files/nn/models/mlp.py torch_geometric/nn/models/mlp.py

# ── Phase 5: MeanSubtractionNorm ─────────────────────────────────────────────
cp /solution/new_files/nn/norm/mean_subtraction_norm.py torch_geometric/nn/norm/mean_subtraction_norm.py

# ── Phase 6: DynamicBatchSampler ─────────────────────────────────────────────
cp /solution/new_files/loader/dynamic_batch_sampler.py torch_geometric/loader/dynamic_batch_sampler.py

# ── Phase 7: EdgeCNN (basic_gnn.py update) ───────────────────────────────────
cp /solution/new_files/nn/models/basic_gnn.py torch_geometric/nn/models/basic_gnn.py

# ── Phase 8: AddLaplacianEigenvectorPE, AddRandomWalkPE ─────────────────────
cp /solution/new_files/transforms/add_positional_encoding.py torch_geometric/transforms/add_positional_encoding.py

# ── Phase 9: RootedEgoNets, RootedRWSubgraph ────────────────────────────────
cp /solution/new_files/transforms/rooted_subgraph.py torch_geometric/transforms/rooted_subgraph.py

# ── Phase 10: unbatch, unbatch_edge_index ───────────────────────────────────
cp /solution/new_files/utils/unbatch.py torch_geometric/utils/unbatch.py
# Also need get_self_loop_attr in loop.py (required by add_positional_encoding)
cp /solution/new_files/utils/loop.py torch_geometric/utils/loop.py
# Also need scatter (required by aggr/base.py)
cp /solution/new_files/utils/scatter.py torch_geometric/utils/scatter.py

# ── Patch __init__.py files (minimal additions) ──────────────────────────────
python3 - <<'EOF'
import os

def append_import(path, line, marker=None):
    """Insert `line` into file after `marker` line, or append before __all__."""
    content = open(path).read()
    if line.split('import')[1].strip().split(',')[0].strip().strip('(') in content:
        return  # already present
    if marker and marker in content:
        content = content.replace(marker, marker + '\n' + line)
    else:
        # append before __all__
        content = content.replace('\n__all__', '\n' + line + '\n__all__')
    open(path, 'w').write(content)

# nn/models/__init__.py: add GroupAddRev, MaskLabel, EdgeCNN, DimeNetPlusPlus, MLP
models_init = 'torch_geometric/nn/models/__init__.py'
c = open(models_init).read()
if 'GroupAddRev' not in c:
    # Insert mlp before basic_gnn (to avoid circular import)
    c = c.replace(
        'from .basic_gnn import GCN, GraphSAGE, GIN, GAT\n',
        'from .mlp import MLP\nfrom .basic_gnn import GCN, GraphSAGE, GIN, GAT, PNA, EdgeCNN\n'
    )
    c = c.replace(
        'from .dimenet import DimeNet\n',
        'from .dimenet import DimeNet, DimeNetPlusPlus\n'
    )
    c += "\nfrom .rev_gnn import GroupAddRev\nfrom .mask_label import MaskLabel\n"
    # Update __all__
    c = c.replace("'DimeNet',", "'DimeNet',\n    'DimeNetPlusPlus',")
    if "'EdgeCNN'" not in c:
        c = c.replace("'GCN',", "'GCN',\n    'EdgeCNN',\n    'MLP',")
    if "'GroupAddRev'" not in c:
        c += "\n__all__ = __all__ + ['GroupAddRev', 'MaskLabel']\n"
    open(models_init, 'w').write(c)
    print("Updated nn/models/__init__.py")

# nn/norm/__init__.py: add MeanSubtractionNorm
norm_init = 'torch_geometric/nn/norm/__init__.py'
c = open(norm_init).read()
if 'MeanSubtractionNorm' not in c:
    c += "\nfrom .mean_subtraction_norm import MeanSubtractionNorm\n"
    # Update both __all__ and classes for wildcard export
    c = c.replace("classes = __all__", "classes = __all__ + ['MeanSubtractionNorm']\n__all__ = classes")
    open(norm_init, 'w').write(c)
    print("Updated nn/norm/__init__.py")

# loader/__init__.py: add DynamicBatchSampler
loader_init = 'torch_geometric/loader/__init__.py'
c = open(loader_init).read()
if 'DynamicBatchSampler' not in c:
    c += "\nfrom .dynamic_batch_sampler import DynamicBatchSampler\n"
    if '__all__' in c:
        c = c.replace("__all__ = [", "__all__ = [\n    'DynamicBatchSampler',")
    open(loader_init, 'w').write(c)
    print("Updated loader/__init__.py")

# transforms/__init__.py: add PE and rooted subgraph
transforms_init = 'torch_geometric/transforms/__init__.py'
c = open(transforms_init).read()
if 'AddLaplacianEigenvectorPE' not in c:
    c += "\nfrom .add_positional_encoding import AddLaplacianEigenvectorPE, AddRandomWalkPE\n"
    c += "from .rooted_subgraph import RootedEgoNets, RootedRWSubgraph\n"
    if '__all__' in c:
        c = c.rstrip() + "\n__all__ = __all__ + ['AddLaplacianEigenvectorPE', 'AddRandomWalkPE', 'RootedEgoNets', 'RootedRWSubgraph']\n"
    open(transforms_init, 'w').write(c)
    print("Updated transforms/__init__.py")

# utils/__init__.py: add unbatch, scatter, and get_self_loop_attr
utils_init = 'torch_geometric/utils/__init__.py'
c = open(utils_init).read()
if 'unbatch' not in c:
    c += "\nfrom .unbatch import unbatch, unbatch_edge_index\n"
    if '__all__' in c:
        c = c.rstrip() + "\n__all__ = __all__ + ['unbatch', 'unbatch_edge_index']\n"
    open(utils_init, 'w').write(c)
    print("Updated utils/__init__.py")

c = open(utils_init).read()
if 'from .scatter import scatter' not in c:
    c += "\nfrom .scatter import scatter\n"
    open(utils_init, 'w').write(c)
    print("Added scatter to utils/__init__.py")

if 'get_self_loop_attr' not in c:
    c = open(utils_init).read()
    old_loop = ('from .loop import (contains_self_loops, remove_self_loops,\n'
                '                   segregate_self_loops, add_self_loops,\n'
                '                   add_remaining_self_loops)')
    new_loop = ('from .loop import (contains_self_loops, remove_self_loops,\n'
                '                   segregate_self_loops, add_self_loops,\n'
                '                   add_remaining_self_loops, get_self_loop_attr)')
    c = c.replace(old_loop, new_loop)
    open(utils_init, 'w').write(c)
    print("Added get_self_loop_attr to utils/__init__.py")

print("Done patching __init__ files")
EOF

# Reinstall package
pip install -e . -q
