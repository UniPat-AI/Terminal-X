#!/bin/bash
set -e

###############################################################################
# Round 3: Correct output schemas for verify and detect commands
# - verify: issues become [{type, detail}] instead of strings
# - detect: checkpoint-related anomalies include "checkpoint" field
###############################################################################

#######################################
# 1. Update docs/output_schema.md
#######################################
# Update verify section: issues are now objects
python3 - << 'PYEOF'
import re

with open('/app/docs/output_schema.md', 'r') as f:
    content = f.read()

# Update the verify issues example and field rules
old_issues = '''      "issues": [
        "tensor_checksum_mismatch:encoder.layer2.weight"
      ]'''
new_issues = '''      "issues": [
        {"type": "tensor_checksum_mismatch", "detail": "encoder.layer2.weight"}
      ]'''
content = content.replace(old_issues, new_issues)

# Update the field rules for issues
old_rule = '`issues`: list of human-readable issue descriptions. Format for tensor checksum mismatch: `"tensor_checksum_mismatch:<tensor_name>"`.'
new_rule = '`issues`: array of objects with `"type"` (string) and `"detail"` (string) fields. For tensor checksum mismatch: `{"type": "tensor_checksum_mismatch", "detail": "<tensor_name>"}`.'
content = content.replace(old_rule, new_rule)

# Add checkpoint field to detect anomaly example for checkpoint-related anomalies
old_detect_anom = '''      "type": "tensor_checksum_mismatch",
      "severity": "critical",
      "details": {'''
new_detect_anom = '''      "type": "tensor_checksum_mismatch",
      "severity": "critical",
      "checkpoint": "model_epoch3.mlck",
      "details": {'''
content = content.replace(old_detect_anom, new_detect_anom)

# Add field rule for checkpoint
old_field_rule = '- `source`: the artifact file where the anomaly was detected.'
new_field_rule = '- `checkpoint`: present only for checkpoint-related anomalies (tensor_checksum_mismatch, header_checksum_mismatch, signature_invalid). Value is the checkpoint filename.\n- `source`: the artifact file where the anomaly was detected.'
content = content.replace(old_field_rule, new_field_rule)

with open('/app/docs/output_schema.md', 'w') as f:
    f.write(content)
PYEOF

#######################################
# 2. Patch cmd/mlforge/main.go
#######################################
# We need to:
# a) Change buildVerify to output issues as [{type, detail}] objects
# b) Change buildDetect to add "checkpoint" field for checkpoint-related anomalies

python3 - << 'PYEOF'
with open('/app/cmd/mlforge/main.go', 'r') as f:
    content = f.read()

# Fix buildVerify: convert string issues to structured objects
old_verify_issues = '''	iss := cp.Issues
		if iss == nil {
			iss = []string{}
		}
		cpList = append(cpList, map[string]interface{}{
			"file": cp.FileName, "valid": isValid,
			"header_checksum_valid": cp.HeaderChecksumValid,
			"tensor_checksums_valid": cp.TensorChecksumsValid,
			"signature_valid": sv, "provenance_valid": true,
			"issues": iss,
		})'''

new_verify_issues = '''	issueObjs := make([]map[string]string, 0)
		for _, iss := range cp.Issues {
			if strings.Contains(iss, ":") {
				parts := strings.SplitN(iss, ":", 2)
				issueObjs = append(issueObjs, map[string]string{"type": parts[0], "detail": parts[1]})
			} else {
				issueObjs = append(issueObjs, map[string]string{"type": iss, "detail": ""})
			}
		}
		cpList = append(cpList, map[string]interface{}{
			"file": cp.FileName, "valid": isValid,
			"header_checksum_valid": cp.HeaderChecksumValid,
			"tensor_checksums_valid": cp.TensorChecksumsValid,
			"signature_valid": sv, "provenance_valid": true,
			"issues": issueObjs,
		})'''

content = content.replace(old_verify_issues, new_verify_issues)

# Fix buildDetect: add "checkpoint" field for checkpoint-related anomalies
old_detect_anom = '''	for _, a := range anoms {
		m := map[string]interface{}{
			"id": a.ID, "type": a.Type, "severity": a.Severity,
			"details": a.Details, "source": a.Source,
		}
		if a.Epoch != nil { m["epoch"] = *a.Epoch }
		if a.Step != nil { m["step"] = *a.Step }
		aList = append(aList, m)'''

new_detect_anom = '''	cpTypes := map[string]bool{
		"tensor_checksum_mismatch": true,
		"header_checksum_mismatch": true,
		"signature_invalid":       true,
	}
	for _, a := range anoms {
		m := map[string]interface{}{
			"id": a.ID, "type": a.Type, "severity": a.Severity,
			"details": a.Details, "source": a.Source,
		}
		if a.Epoch != nil { m["epoch"] = *a.Epoch }
		if a.Step != nil { m["step"] = *a.Step }
		if cpTypes[a.Type] && a.Source != "" {
			m["checkpoint"] = a.Source
		}
		aList = append(aList, m)'''

content = content.replace(old_detect_anom, new_detect_anom)

with open('/app/cmd/mlforge/main.go', 'w') as f:
    f.write(content)
PYEOF

#######################################
# 3. Rebuild
#######################################
cd /app && go build -o mlforge ./cmd/mlforge
echo "Round 3: output schemas corrected and rebuilt successfully"
