#!/bin/bash
set -e

###############################################################################
# Round 8: EWMA-based gradient spike detection and EMA-based loss divergence
###############################################################################

# Update analysis_rules.md section 2.1 and 2.2
if [ -f /app/docs/analysis_rules.md ]; then
  # Replace Section 2.1 and 2.2 descriptions with EWMA/EMA versions
  cat > /tmp/r8_rules_patch.py << 'PYEOF'
import re
with open("/app/docs/analysis_rules.md", "r") as f:
    content = f.read()

# Update section 2.1 if it exists
if "Gradient Spike" in content:
    # Replace the gradient spike section description
    content = re.sub(
        r'(##+ *2\.1[^\n]*Gradient Spike[^\n]*\n)(.*?)(?=\n##)',
        r'''\1
Detection uses Exponential Weighted Moving Average (EWMA) with alpha=0.1 for both mean and variance tracking.

- EWMA mean: `ewma_mean = alpha * x + (1-alpha) * prev_mean`
- EWMA variance: `ewma_var = alpha * (x - ewma_mean)^2 + (1-alpha) * prev_var`
- Z-score: `(x - ewma_mean) / sqrt(ewma_var)`
- Minimum warmup: 30 entries before detection begins
- Threshold: Z > 2.5 triggers medium severity, Z > 4.0 triggers high severity

''',
        content, flags=re.DOTALL
    )

if "Loss Divergence" in content:
    content = re.sub(
        r'(##+ *2\.2[^\n]*Loss Divergence[^\n]*\n)(.*?)(?=\n##)',
        r'''\1
Detection uses Exponential Moving Average (EMA) with alpha=0.05 to track baseline loss.

- EMA: `ema = alpha * current_loss + (1-alpha) * prev_ema`
- Trigger: when `current_loss > 2.0 * ema_loss`
- Guard: |ema_loss| must be > 1e-6
- Severity: critical if ratio > 5.0, else high

''',
        content, flags=re.DOTALL
    )

with open("/app/docs/analysis_rules.md", "w") as f:
    f.write(content)
PYEOF
  python3 /tmp/r8_rules_patch.py 2>/dev/null || true
fi

###############################################################################
# Replace gradientSpikes function in detector.go
###############################################################################

cat > /tmp/r8_detector_patch.py << 'PYEOF'
import re

with open("/app/internal/anomaly/detector.go", "r") as f:
    content = f.read()

# Replace gradientSpikes function
old_gs_pattern = r'func gradientSpikes\(entries \[\]types\.TimelineEntry\) \[\]types\.Anomaly \{.*?\nreturn out\n\}'
new_gs = '''func gradientSpikes(entries []types.TimelineEntry) []types.Anomaly {
\tconst warmup = 30
\tconst alpha = 0.1
\ttype gn struct {
\t\tv float64
\t\te types.TimelineEntry
\t}
\tvar gs []gn
\tfor _, e := range entries {
\t\tif e.GradNorm != nil {
\t\t\tgs = append(gs, gn{*e.GradNorm, e})
\t\t}
\t}
\tvar out []types.Anomaly
\tif len(gs) <= warmup {
\t\treturn out
\t}
\tewmaMean := gs[0].v
\tewmaVar := 0.0
\tfor i := 1; i < len(gs); i++ {
\t\tx := gs[i].v
\t\tdiff := x - ewmaMean
\t\tewmaMean = alpha*x + (1-alpha)*ewmaMean
\t\tewmaVar = alpha*diff*diff + (1-alpha)*ewmaVar
\t\tif i < warmup {
\t\t\tcontinue
\t\t}
\t\tsd := math.Sqrt(ewmaVar)
\t\tif sd < 1e-9 {
\t\t\tcontinue
\t\t}
\t\tz := (x - ewmaMean) / sd
\t\tif z > 2.5 {
\t\t\tsev := "medium"
\t\t\tif z > 4.0 {
\t\t\t\tsev = "high"
\t\t\t}
\t\t\tep, st := gs[i].e.Epoch, gs[i].e.Step
\t\t\tsrc := ""
\t\t\tif len(gs[i].e.Sources) > 0 {
\t\t\t\tsrc = gs[i].e.Sources[0]
\t\t\t}
\t\t\twv := make([]interface{}, 0)
\t\t\twstart := i - 5
\t\t\tif wstart < 0 {
\t\t\t\twstart = 0
\t\t\t}
\t\t\tfor wi := wstart; wi < i; wi++ {
\t\t\t\twv = append(wv, gs[wi].v)
\t\t\t}
\t\t\tout = append(out, types.Anomaly{
\t\t\t\tType: "gradient_spike", Severity: sev, Epoch: &ep, Step: &st,
\t\t\t\tDetails: map[string]interface{}{
\t\t\t\t\t"observed": gs[i].v, "ewma_mean": ewmaMean,
\t\t\t\t\t"ewma_stddev": sd, "z_score": z,
\t\t\t\t\t"window_values": wv,
\t\t\t\t}, Source: src,
\t\t\t})
\t\t}
\t}
\treturn out
}'''

# Replace lossDivergence function
old_ld_pattern = r'func lossDivergence\(entries \[\]types\.TimelineEntry\) \[\]types\.Anomaly \{.*?\nreturn out\n\}'
new_ld = '''func lossDivergence(entries []types.TimelineEntry) []types.Anomaly {
\tconst alpha = 0.05
\ttype le struct {
\t\tv float64
\t\te types.TimelineEntry
\t}
\tvar ls []le
\tfor _, e := range entries {
\t\tif e.Loss != nil {
\t\t\tls = append(ls, le{*e.Loss, e})
\t\t}
\t}
\tvar out []types.Anomaly
\tif len(ls) < 2 {
\t\treturn out
\t}
\tema := ls[0].v
\tfor i := 1; i < len(ls); i++ {
\t\tema = alpha*ls[i].v + (1-alpha)*ema
\t\tif math.Abs(ema) <= 1e-6 {
\t\t\tcontinue
\t\t}
\t\tratio := ls[i].v / ema
\t\tif ratio > 2.0 {
\t\t\tsev := "high"
\t\t\tif ratio > 5.0 {
\t\t\t\tsev = "critical"
\t\t\t}
\t\t\tep, st := ls[i].e.Epoch, ls[i].e.Step
\t\t\tsrc := ""
\t\t\tif len(ls[i].e.Sources) > 0 {
\t\t\t\tsrc = ls[i].e.Sources[0]
\t\t\t}
\t\t\tlwv := make([]interface{}, 0)
\t\t\tlwstart := i - 5
\t\t\tif lwstart < 0 {
\t\t\t\tlwstart = 0
\t\t\t}
\t\t\tfor wi := lwstart; wi < i; wi++ {
\t\t\t\tlwv = append(lwv, ls[wi].v)
\t\t\t}
\t\t\tout = append(out, types.Anomaly{
\t\t\t\tType: "loss_divergence", Severity: sev, Epoch: &ep, Step: &st,
\t\t\t\tDetails: map[string]interface{}{
\t\t\t\t\t"current_loss": ls[i].v, "ema_loss": ema,
\t\t\t\t\t"ratio": ratio,
\t\t\t\t\t"window_values": lwv,
\t\t\t\t}, Source: src,
\t\t\t})
\t\t}
\t}
\treturn out
}'''

# Use a more robust approach: find function boundaries
lines = content.split('\n')

def find_func_range(lines, func_name):
    """Find the line range of a function."""
    start = None
    brace_count = 0
    for i, line in enumerate(lines):
        if start is None:
            if line.strip().startswith('func ' + func_name + '('):
                start = i
                brace_count = 0
                # Count braces on this line
                brace_count += line.count('{') - line.count('}')
                if brace_count == 0 and '{' in line:
                    # Single line function or opening brace
                    pass
                continue
        else:
            brace_count += line.count('{') - line.count('}')
            if brace_count <= 0:
                return start, i
    return start, len(lines) - 1

gs_start, gs_end = find_func_range(lines, 'gradientSpikes')
ld_start, ld_end = find_func_range(lines, 'lossDivergence')

# Replace in reverse order (higher line numbers first) to preserve indices
replacements = sorted([(gs_start, gs_end, new_gs), (ld_start, ld_end, new_ld)], key=lambda x: x[0], reverse=True)

for start, end, new_code in replacements:
    if start is not None:
        lines[start:end+1] = new_code.split('\n')

content = '\n'.join(lines)

with open("/app/internal/anomaly/detector.go", "w") as f:
    f.write(content)

print("detector.go patched successfully")
PYEOF

python3 /tmp/r8_detector_patch.py

###############################################################################
# Rebuild
###############################################################################
cd /app && go build -o mlforge ./cmd/mlforge
echo "Round 8: mlforge rebuilt successfully"
