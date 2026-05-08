#!/bin/bash
set -e

###############################################################################
# Round 2: Update analysis thresholds
# - Gradient spike: window 50->30, z-threshold 3.0->2.5, high severity 5.0->4.0
# - Training gap: 7200s -> 3600s
# - Timeline gap: >100 steps -> >50 steps
###############################################################################

#######################################
# 1. Update docs/analysis_rules.md
#######################################
# Only change gradient spike section (section 2.1), not loss divergence (2.2)
python3 - << 'PYEOF'
with open('/app/docs/analysis_rules.md', 'r') as f:
    content = f.read()

# Gradient spike: window 50 -> 30 (only in section 2.1)
content = content.replace(
    '### 2.1 Gradient Norm Spike\n\n- **Window**: Sliding window of 50 steps',
    '### 2.1 Gradient Norm Spike\n\n- **Window**: Sliding window of 30 steps')
content = content.replace(
    '`grad_norm > mean + 3.0 * stddev` (Z-score > 3.0)',
    '`grad_norm > mean + 2.5 * stddev` (Z-score > 2.5)')
content = content.replace(
    '`high` if Z-score > 5.0',
    '`high` if Z-score > 4.0')
content = content.replace(
    'At least 50 entries with `grad_norm`',
    'At least 30 entries with `grad_norm`')

# Training gap: 7200s -> 3600s
content = content.replace('time_diff > 7200 seconds', 'time_diff > 3600 seconds')
content = content.replace('more than 2 hours apart', 'more than 1 hour apart')

# Timeline gap: >100 -> >50
content = content.replace('`step_diff > 100`', '`step_diff > 50`')

with open('/app/docs/analysis_rules.md', 'w') as f:
    f.write(content)
PYEOF

# Also update gap threshold in output_schema.md
sed -i 's/gap_steps > 100/gap_steps > 50/' /app/docs/output_schema.md

#######################################
# 2. Patch internal/anomaly/detector.go
#######################################
# Change gradient spike window from 50 to 30
sed -i '/func gradientSpikes/,/^func /{s/const w = 50/const w = 30/}' /app/internal/anomaly/detector.go

# Change z-score threshold from 3.0 to 2.5
sed -i '/func gradientSpikes/,/^func /{s/z > 3\.0/z > 2.5/}' /app/internal/anomaly/detector.go

# Change high severity threshold from 5.0 to 4.0
sed -i '/func gradientSpikes/,/^func /{s/z > 5\.0/z > 4.0/}' /app/internal/anomaly/detector.go

# Change training gap threshold from 7200 to 3600
sed -i 's/gap > 7200/gap > 3600/' /app/internal/anomaly/detector.go

#######################################
# 3. Patch internal/timeline/timeline.go
#######################################
# Change gap step threshold from 100 to 50
sed -i 's/d > 100/d > 50/' /app/internal/timeline/timeline.go

#######################################
# 4. Rebuild
#######################################
cd /app && go build -o mlforge ./cmd/mlforge
echo "Round 2: thresholds updated and rebuilt successfully"
