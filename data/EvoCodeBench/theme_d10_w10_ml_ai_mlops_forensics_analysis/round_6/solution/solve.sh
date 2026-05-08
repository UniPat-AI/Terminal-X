#!/bin/bash
set -e

###############################################################################
# Round 6: Evidence field, --format csv, --filter-severity
###############################################################################

# 1. Update docs/output_schema.md - add evidence field
python3 - << 'PYEOF'
with open('/app/docs/output_schema.md', 'r') as f:
    content = f.read()

# Add evidence field to the detect anomaly example
old = '      "source": "shard_002.jsonl"\n    },'
new = '      "source": "shard_002.jsonl",\n      "evidence": {\n        "window_values": [1.1, 1.2, 1.3, 1.15, 1.25]\n      }\n    },'
content = content.replace(old, new)

# Add evidence field rule
old_rule = '- `source`: the artifact file where the anomaly was detected.'
new_rule = '- `evidence`: object. For timeline-based anomalies (gradient_spike, loss_divergence), contains `"window_values"` (array of up to 5 preceding metric values). For checkpoint-based anomalies, an empty object `{}`.\n- `source`: the artifact file where the anomaly was detected.'
content = content.replace(old_rule, new_rule)

with open('/app/docs/output_schema.md', 'w') as f:
    f.write(content)
PYEOF

# 2. Update docs/spec.md - add --format csv and --filter-severity
python3 - << 'PYEOF'
with open('/app/docs/spec.md', 'r') as f:
    content = f.read()

content = content.replace(
    '| `--format` | string | `json` | Output format: `json` or `text` |',
    '| `--format` | string | `json` | Output format: `json`, `csv`, or `text`. CSV is supported for the `detect` command with columns: `id,type,severity,epoch,step,source,checkpoint`. |')

content = content.replace(
    '| `--verbose` | bool | false | Enable verbose diagnostic output to stderr |',
    '| `--verbose` | bool | false | Enable verbose diagnostic output to stderr |\n| `--filter-severity` | string | `""` | For `detect` only: filter anomalies to show only those at the specified severity level or above (e.g., `high` shows `critical` and `high`) |')

with open('/app/docs/spec.md', 'w') as f:
    f.write(content)
PYEOF

# 3. Patch internal/anomaly/detector.go to include window_values in Details
python3 - << 'PYEOF'
with open('/app/internal/anomaly/detector.go', 'r') as f:
    content = f.read()

# Add window_values to gradient spike anomaly details
old_gs = '''\t\t\tout = append(out, types.Anomaly{
\t\t\t\tType: "gradient_spike", Severity: sev, Epoch: &ep, Step: &st,
\t\t\t\tDetails: map[string]interface{}{
\t\t\t\t\t"observed": gs[i].v, "window_mean": mean,
\t\t\t\t\t"window_stddev": sd, "z_score": z,
\t\t\t\t}, Source: src,
\t\t\t})'''
new_gs = '''\t\t\twv := make([]interface{}, 0)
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
\t\t\t\t\t"observed": gs[i].v, "window_mean": mean,
\t\t\t\t\t"window_stddev": sd, "z_score": z,
\t\t\t\t\t"window_values": wv,
\t\t\t\t}, Source: src,
\t\t\t})'''
content = content.replace(old_gs, new_gs)

# Add window_values to loss divergence anomaly details
old_ld = '''\t\t\tout = append(out, types.Anomaly{
\t\t\t\tType: "loss_divergence", Severity: sev, Epoch: &ep, Step: &st,
\t\t\t\tDetails: map[string]interface{}{
\t\t\t\t\t"loss_start": start, "loss_end": end, "increase_ratio": inc,
\t\t\t\t\t"window_start_step": ls[i-w].e.Step, "window_end_step": ls[i].e.Step,
\t\t\t\t}, Source: src,
\t\t\t})'''
new_ld = '''\t\t\tlwv := make([]interface{}, 0)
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
\t\t\t\t\t"loss_start": start, "loss_end": end, "increase_ratio": inc,
\t\t\t\t\t"window_start_step": ls[i-w].e.Step, "window_end_step": ls[i].e.Step,
\t\t\t\t\t"window_values": lwv,
\t\t\t\t}, Source: src,
\t\t\t})'''
content = content.replace(old_ld, new_ld)

with open('/app/internal/anomaly/detector.go', 'w') as f:
    f.write(content)
PYEOF

# 4. Patch cmd/mlforge/main.go for evidence, --filter-severity, --format csv
python3 - << 'PYEOF'
with open('/app/cmd/mlforge/main.go', 'r') as f:
    content = f.read()

# Add filterSeverity to cliFlags
content = content.replace(
    'type cliFlags struct {\n\tformat  string\n\tverbose bool\n}',
    'type cliFlags struct {\n\tformat         string\n\tverbose        bool\n\tfilterSeverity string\n}')

# Add --filter-severity flag parsing
content = content.replace(
    '\t\tcase "--verbose":\n\t\t\tf.verbose = true',
    '\t\tcase "--verbose":\n\t\t\tf.verbose = true\n\t\tcase "--filter-severity":\n\t\t\tif i+1 < len(os.Args) {\n\t\t\t\tf.filterSeverity = os.Args[i+1]\n\t\t\t\ti++\n\t\t\t}')

# Make flags accessible
content = content.replace('args, _ := parseArgs()', 'args, flags := parseArgs()')

# Add evidence field and update detect handling
# Replace the checkpoint block to also add evidence
old_cp = '\t\tif cpTypes[a.Type] && a.Source != "" {\n\t\t\tm["checkpoint"] = a.Source\n\t\t}\n\t\taList = append(aList, m)'
new_cp = '\t\tif cpTypes[a.Type] && a.Source != "" {\n\t\t\tm["checkpoint"] = a.Source\n\t\t}\n\t\tisTimeline := a.Type == "gradient_spike" || a.Type == "loss_divergence" || a.Type == "lr_anomaly" || a.Type == "metric_regression" || a.Type == "training_gap"\n\t\tevidence := map[string]interface{}{}\n\t\tif isTimeline {\n\t\t\tif wv, ok := a.Details["window_values"]; ok {\n\t\t\t\tevidence["window_values"] = wv\n\t\t\t} else {\n\t\t\t\tevidence["window_values"] = []interface{}{}\n\t\t\t}\n\t\t}\n\t\tm["evidence"] = evidence\n\t\taList = append(aList, m)'
content = content.replace(old_cp, new_cp)

# Replace detect case
content = content.replace(
    '\tcase "detect":\n\t\tresult, err = buildDetect(dir)',
    '\tcase "detect":\n\t\tresult, err = buildDetect(dir)\n\t\tif err == nil && flags.filterSeverity != "" {\n\t\t\tresult = filterBySeverity(result, flags.filterSeverity)\n\t\t}\n\t\tif err == nil && flags.format == "csv" {\n\t\t\tprintDetectCSV(result)\n\t\t\treturn\n\t\t}')

with open('/app/cmd/mlforge/main.go', 'w') as f:
    f.write(content)
PYEOF

# 5. Append the new Go functions to main.go using heredoc (preserves \n literally)
cat >> /app/cmd/mlforge/main.go << 'GOEOF'

var sevRank = map[string]int{"critical": 0, "high": 1, "medium": 2, "low": 3}

func filterBySeverity(result interface{}, level string) interface{} {
	m := result.(map[string]interface{})
	threshold, ok := sevRank[level]
	if !ok {
		return result
	}
	anomalies := m["anomalies"].([]interface{})
	filtered := make([]interface{}, 0)
	bySev := map[string]int{}
	byType := map[string]int{}
	for _, a := range anomalies {
		am := a.(map[string]interface{})
		sev := am["severity"].(string)
		if r, exists := sevRank[sev]; exists && r <= threshold {
			filtered = append(filtered, a)
			bySev[sev]++
			byType[am["type"].(string)]++
		}
	}
	return map[string]interface{}{
		"status": "ok", "anomalies": filtered,
		"summary": map[string]interface{}{
			"total": len(filtered), "by_severity": bySev, "by_type": byType,
		},
	}
}

func printDetectCSV(result interface{}) {
	m := result.(map[string]interface{})
	anomalies := m["anomalies"].([]interface{})
	fmt.Println("id,type,severity,epoch,step,source,checkpoint")
	for _, a := range anomalies {
		am := a.(map[string]interface{})
		id := am["id"].(string)
		atype := am["type"].(string)
		sev := am["severity"].(string)
		ep := ""
		if v, ok := am["epoch"]; ok {
			ep = fmt.Sprintf("%v", v)
		}
		st := ""
		if v, ok := am["step"]; ok {
			st = fmt.Sprintf("%v", v)
		}
		src := ""
		if v, ok := am["source"]; ok && v != nil {
			src = fmt.Sprintf("%v", v)
		}
		cp := ""
		if v, ok := am["checkpoint"]; ok && v != nil {
			cp = fmt.Sprintf("%v", v)
		}
		fmt.Printf("%s,%s,%s,%s,%s,%s,%s\n", id, atype, sev, ep, st, src, cp)
	}
}
GOEOF

# 6. Rebuild
cd /app && go build -o mlforge ./cmd/mlforge
echo "Round 6 build successful"
