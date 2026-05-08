#!/bin/bash
cd /app
git apply /solution/changes.patch

# Patch sort.py to add 'stable' parameter (file was renamed to _index_sort.py in v2.5.0;
# we keep sort.py but update its signature to match the v2.5.0 API)
python3 -c "
import pathlib
p = pathlib.Path('torch_geometric/utils/sort.py')
src = p.read_text()
# Add stable parameter
src = src.replace(
    'max_value: Optional[int] = None,\n) -> Tuple[torch.Tensor, torch.Tensor]:',
    'max_value: Optional[int] = None,\n    stable: bool = False,\n) -> Tuple[torch.Tensor, torch.Tensor]:'
)
# Update from torch_geometric import is_compiling
if 'from torch_geometric import is_compiling' not in src:
    src = src.replace(
        'import torch_geometric.typing',
        'import torch_geometric.typing\nfrom torch_geometric import is_compiling'
    )
# Update fallback logic
src = src.replace(
    'if not torch_geometric.typing.WITH_INDEX_SORT:  # pragma: no cover\n        return inputs.sort()',
    'if stable or not torch_geometric.typing.WITH_INDEX_SORT or is_compiling():\n        return inputs.sort(stable=stable)'
)
p.write_text(src)
"

pip install -e . -q
