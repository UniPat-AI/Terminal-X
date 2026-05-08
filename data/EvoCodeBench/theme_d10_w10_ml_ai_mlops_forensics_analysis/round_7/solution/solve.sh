#!/bin/bash
set -e

###############################################################################
# Round 7: Rework severity system from 4 to 5 levels (add "info")
###############################################################################

# 1. Update docs/analysis_rules.md
python3 - << 'PYEOF'
with open('/app/docs/analysis_rules.md', 'r') as f:
    content = f.read()

# Update severity description
content = content.replace(
    'Anomalies are classified by severity: `critical`, `high`, `medium`, `low`.',
    'Anomalies are classified by severity: `critical`, `high`, `medium`, `low`, `info`.')

# Update LR anomaly severity from medium to info
content = content.replace(
    '- **Severity**: `medium`\n- **Output fields**: `prev_lr`, `curr_lr`, `step`',
    '- **Severity**: `info`\n- **Output fields**: `prev_lr`, `curr_lr`, `step`')

# Update provenance chain break severity from high to medium
content = content.replace(
    '- **Severity**: `high`\n- **Output fields**: `file`, `parent_hash`, `found` (bool)',
    '- **Severity**: `medium`\n- **Output fields**: `file`, `parent_hash`, `found` (bool)')

# Update training gap severity from low to info
content = content.replace(
    '- **Severity**: `low`\n- **Output fields**: `after_step`, `before_step`, `after_ts`, `before_ts`, `gap_seconds`',
    '- **Severity**: `info`\n- **Output fields**: `after_step`, `before_step`, `after_ts`, `before_ts`, `gap_seconds`')

with open('/app/docs/analysis_rules.md', 'w') as f:
    f.write(content)
PYEOF

# 2. Update docs/output_schema.md - by_severity includes info
python3 - << 'PYEOF'
with open('/app/docs/output_schema.md', 'r') as f:
    content = f.read()

# Add info to by_severity example if present
if '"low": 1' in content and '"info"' not in content.split('by_severity')[1].split('}')[0] if 'by_severity' in content else True:
    content = content.replace(
        '"low": 1\n    }',
        '"low": 1,\n      "info": 1\n    }')

with open('/app/docs/output_schema.md', 'w') as f:
    f.write(content)
PYEOF

# 3. Patch internal/anomaly/detector.go
python3 - << 'PYEOF'
with open('/app/internal/anomaly/detector.go', 'r') as f:
    content = f.read()

# Add "info" to sevOrder map
content = content.replace(
    'var sevOrder = map[string]int{"critical": 0, "high": 1, "medium": 2, "low": 3}',
    'var sevOrder = map[string]int{"critical": 0, "high": 1, "medium": 2, "low": 3, "info": 4}')

# Change lr_anomaly severity from "medium" to "info"
content = content.replace(
    'Type: "lr_anomaly", Severity: "medium"',
    'Type: "lr_anomaly", Severity: "info"')

# Change provenance_chain_break severity from "high" to "medium"
content = content.replace(
    'Type: "provenance_chain_break", Severity: "high"',
    'Type: "provenance_chain_break", Severity: "medium"')

# Change training_gap severity from "low" to "info"
content = content.replace(
    'Type: "training_gap", Severity: "low"',
    'Type: "training_gap", Severity: "info"')

# Update sort to include type as secondary key (after severity, before epoch)
old_sort = '''	sort.SliceStable(all, func(i, j int) bool {
		si, sj := sevOrder[all[i].Severity], sevOrder[all[j].Severity]
		if si != sj {
			return si < sj
		}
		ei, ej := 1<<30, 1<<30
		if all[i].Epoch != nil {
			ei = *all[i].Epoch
		}
		if all[j].Epoch != nil {
			ej = *all[j].Epoch
		}
		if ei != ej {
			return ei < ej
		}
		sti, stj := 1<<30, 1<<30
		if all[i].Step != nil {
			sti = *all[i].Step
		}
		if all[j].Step != nil {
			stj = *all[j].Step
		}
		return sti < stj
	})'''

new_sort = '''	sort.SliceStable(all, func(i, j int) bool {
		si, sj := sevOrder[all[i].Severity], sevOrder[all[j].Severity]
		if si != sj {
			return si < sj
		}
		if all[i].Type != all[j].Type {
			return all[i].Type < all[j].Type
		}
		ei, ej := 1<<30, 1<<30
		if all[i].Epoch != nil {
			ei = *all[i].Epoch
		}
		if all[j].Epoch != nil {
			ej = *all[j].Epoch
		}
		if ei != ej {
			return ei < ej
		}
		sti, stj := 1<<30, 1<<30
		if all[i].Step != nil {
			sti = *all[i].Step
		}
		if all[j].Step != nil {
			stj = *all[j].Step
		}
		return sti < stj
	})'''

content = content.replace(old_sort, new_sort)

with open('/app/internal/anomaly/detector.go', 'w') as f:
    f.write(content)
PYEOF

# 4. Patch cmd/mlforge/main.go - update sevRank to include "info"
python3 - << 'PYEOF'
with open('/app/cmd/mlforge/main.go', 'r') as f:
    content = f.read()

# Update sevRank to include "info"
content = content.replace(
    'var sevRank = map[string]int{"critical": 0, "high": 1, "medium": 2, "low": 3}',
    'var sevRank = map[string]int{"critical": 0, "high": 1, "medium": 2, "low": 3, "info": 4}')

with open('/app/cmd/mlforge/main.go', 'w') as f:
    f.write(content)
PYEOF

# 5. Rebuild
cd /app && go build -o mlforge ./cmd/mlforge
echo "Round 7 build successful"
