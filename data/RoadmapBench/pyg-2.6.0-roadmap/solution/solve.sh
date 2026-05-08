#!/bin/bash
# Oracle solution: implement pyg 2.5.0 → 2.6.0 (11 Phases)
set -e
cd /app

# ── Common: update typing.py (needed by index.py) ────────────────────────────
python3 - <<'EOF'
import pathlib

f = pathlib.Path('torch_geometric/typing.py')
txt = f.read_text()

if 'WITH_PT24' not in txt:
    txt = txt.replace(
        "WITH_PT23 = WITH_PT20 and int(torch.__version__.split('.')[1]) >= 3",
        "WITH_PT23 = WITH_PT20 and int(torch.__version__.split('.')[1]) >= 3\n"
        "WITH_PT24 = WITH_PT20 and int(torch.__version__.split('.')[1]) >= 4\n"
        "WITH_PT25 = WITH_PT20 and int(torch.__version__.split('.')[1]) >= 5"
    )

if 'INDEX_DTYPES' not in txt:
    insert = (
        "\nif WITH_PT20:\n"
        "    INDEX_DTYPES = {torch.int32, torch.int64}\n"
        "else:\n"
        "    INDEX_DTYPES = {torch.int64}\n"
    )
    txt = txt.replace('MAX_INT64 = torch.iinfo(torch.int64).max',
                      'MAX_INT64 = torch.iinfo(torch.int64).max\n' + insert)

f.write_text(txt)
print("typing.py updated (INDEX_DTYPES, WITH_PT24, WITH_PT25)")
EOF

# ── Phase 1: Index class ──────────────────────────────────────────────────────

# 1a. Apply new files and critical utility fixes via git apply (selective)
git apply --include=torch_geometric/_onnx.py \
           --include=torch_geometric/device.py \
           --include=torch_geometric/index.py \
           --include=torch_geometric/utils/_scatter.py \
           /solution/changes.patch || true

# 1b. Update torch_geometric/__init__.py to export Index (minimal insert)
python3 - <<'EOF'
import pathlib
f = pathlib.Path('torch_geometric/__init__.py')
txt = f.read_text()

if 'from .index import Index' not in txt:
    txt = txt.replace(
        'from ._compile import compile, is_compiling',
        'from ._compile import compile, is_compiling\n'
        'from ._onnx import is_in_onnx_export\n'
        'from .index import Index\n'
        'from .device import is_mps_available, is_xpu_available, device'
    )
    txt = txt.replace("'EdgeIndex',", "'Index',\n    'EdgeIndex',")

f.write_text(txt)
print("__init__.py updated (Index, device, _onnx)")
EOF


# ── Phase 2: RemoveSelfLoops transform ───────────────────────────────────────

# 2a. Apply new file
git apply --include=torch_geometric/transforms/remove_self_loops.py \
           /solution/changes.patch || true

# 2b. Minimal insert in transforms/__init__.py
python3 - <<'EOF'
import pathlib
f = pathlib.Path('torch_geometric/transforms/__init__.py')
txt = f.read_text()

if 'RemoveSelfLoops' not in txt:
    txt = txt.replace(
        'from .remove_isolated_nodes import RemoveIsolatedNodes',
        'from .remove_self_loops import RemoveSelfLoops\nfrom .remove_isolated_nodes import RemoveIsolatedNodes'
    )
    txt = txt.replace(
        "'RemoveIsolatedNodes',",
        "'RemoveSelfLoops',\n    'RemoveIsolatedNodes',"
    )

f.write_text(txt)
print("transforms/__init__.py updated (RemoveSelfLoops)")
EOF


# ── Phase 3: normalize_edge_index utility ────────────────────────────────────

# 3a. Apply new file
git apply --include=torch_geometric/utils/_normalize_edge_index.py \
           /solution/changes.patch || true

# 3b. Minimal insert in utils/__init__.py
python3 - <<'EOF'
import pathlib
f = pathlib.Path('torch_geometric/utils/__init__.py')
txt = f.read_text()

if 'normalize_edge_index' not in txt:
    txt = txt.replace(
        'from .laplacian import get_laplacian',
        'from ._normalize_edge_index import normalize_edge_index\nfrom .laplacian import get_laplacian'
    )
    txt = txt.replace(
        "'get_laplacian',",
        "'normalize_edge_index',\n    'get_laplacian',"
    )

f.write_text(txt)
print("utils/__init__.py updated (normalize_edge_index)")
EOF


# ── Phase 4: VariancePreservingAggregation ───────────────────────────────────

git apply --include=torch_geometric/nn/aggr/base.py \
           --include=torch_geometric/nn/aggr/variance_preserving.py \
           /solution/changes.patch || true

python3 - <<'EOF'
import pathlib
f = pathlib.Path('torch_geometric/nn/aggr/__init__.py')
txt = f.read_text()

if 'VariancePreservingAggregation' not in txt:
    txt = txt.replace(
        'from .lcm import LCMAggregation',
        'from .lcm import LCMAggregation\n'
        'from .variance_preserving import VariancePreservingAggregation'
    )
    txt = txt.replace(
        "'LCMAggregation',",
        "'LCMAggregation',\n    'VariancePreservingAggregation',"
    )

f.write_text(txt)
print("nn/aggr/__init__.py updated (VariancePreservingAggregation)")
EOF


# ── Phase 5: PatchTransformerAggregation ─────────────────────────────────────

git apply --include=torch_geometric/nn/aggr/patch_transformer.py \
           /solution/changes.patch || true

python3 - <<'EOF'
import pathlib
f = pathlib.Path('torch_geometric/nn/aggr/__init__.py')
txt = f.read_text()

if 'PatchTransformerAggregation' not in txt:
    txt = txt.replace(
        'from .variance_preserving import VariancePreservingAggregation',
        'from .variance_preserving import VariancePreservingAggregation\n'
        'from .patch_transformer import PatchTransformerAggregation'
    )
    txt = txt.replace(
        "'VariancePreservingAggregation',",
        "'VariancePreservingAggregation',\n    'PatchTransformerAggregation',"
    )

f.write_text(txt)
print("nn/aggr/__init__.py updated (PatchTransformerAggregation)")
EOF


# ── Phase 6: LinkPredMRR ──────────────────────────────────────────────────────

git apply --include=torch_geometric/metrics/link_pred.py \
           /solution/changes.patch || true

python3 - <<'EOF'
import pathlib
f = pathlib.Path('torch_geometric/metrics/__init__.py')
txt = f.read_text()

if 'LinkPredMRR' not in txt:
    txt = txt.replace(
        'from .link_pred import (LinkPredPrecision, LinkPredRecall, LinkPredF1,\n'
        '                        LinkPredMAP, LinkPredNDCG)',
        'from .link_pred import (LinkPredPrecision, LinkPredRecall, LinkPredF1,\n'
        '                        LinkPredMAP, LinkPredNDCG, LinkPredMRR)'
    )
    # Handle reformatted import if previous replacement didn't match
    if 'LinkPredMRR' not in txt:
        txt = txt.replace(
            'LinkPredNDCG,\n)',
            'LinkPredNDCG,\n    LinkPredMRR,\n)'
        )
        txt = txt.replace(
            'LinkPredNDCG)',
            'LinkPredNDCG, LinkPredMRR)'
        )
    txt = txt.replace(
        "'LinkPredNDCG',",
        "'LinkPredNDCG',\n    'LinkPredMRR',"
    )

f.write_text(txt)
print("metrics/__init__.py updated (LinkPredMRR)")
EOF


# ── Phase 7: HeteroJumpingKnowledge ──────────────────────────────────────────

git apply --include=torch_geometric/nn/models/jumping_knowledge.py \
           /solution/changes.patch || true

python3 - <<'EOF'
import pathlib
f = pathlib.Path('torch_geometric/nn/models/__init__.py')
txt = f.read_text()

if 'HeteroJumpingKnowledge' not in txt:
    txt = txt.replace(
        'from .jumping_knowledge import JumpingKnowledge',
        'from .jumping_knowledge import JumpingKnowledge, HeteroJumpingKnowledge'
    )
    txt = txt.replace(
        "'JumpingKnowledge',",
        "'JumpingKnowledge',\n    'HeteroJumpingKnowledge',"
    )

f.write_text(txt)
print("nn/models/__init__.py updated (HeteroJumpingKnowledge)")
EOF


# ── Phase 8: ClusterPooling ───────────────────────────────────────────────────

git apply --include=torch_geometric/nn/pool/cluster_pool.py \
           /solution/changes.patch || true

python3 - <<'EOF'
import pathlib
f = pathlib.Path('torch_geometric/nn/pool/__init__.py')
txt = f.read_text()

if 'ClusterPooling' not in txt:
    txt = txt.replace(
        'from .edge_pool import EdgePooling',
        'from .edge_pool import EdgePooling\nfrom .cluster_pool import ClusterPooling'
    )
    txt = txt.replace(
        "'EdgePooling',",
        "'EdgePooling',\n    'ClusterPooling',"
    )

f.write_text(txt)
print("nn/pool/__init__.py updated (ClusterPooling)")
EOF


# ── Phase 9: EdgeIndex.unbind() returns Index ─────────────────────────────────

git apply --include=torch_geometric/edge_index.py \
           /solution/changes.patch || true

# Ensure Index is exported (may already be done by Phase 1, but idempotent)
python3 - <<'EOF'
import pathlib
f = pathlib.Path('torch_geometric/__init__.py')
txt = f.read_text()
if 'from .index import Index' not in txt:
    txt = txt.replace(
        'from ._compile import compile, is_compiling',
        'from ._compile import compile, is_compiling\n'
        'from .index import Index'
    )
    txt = txt.replace("'EdgeIndex',", "'Index',\n    'EdgeIndex',")
    f.write_text(txt)
    print("__init__.py updated (Index export for Phase 9)")
else:
    print("Index already exported")
EOF


# ── Phase 10: GATConv / GATv2Conv residual parameter ─────────────────────────

git apply --include=torch_geometric/nn/conv/gat_conv.py \
           /solution/changes.patch || true

git apply --include=torch_geometric/nn/conv/gatv2_conv.py \
           /solution/changes.patch || true


# Re-install
pip install -e . -q
echo "Done: all 10 phases applied"
