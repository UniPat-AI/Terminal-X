#!/bin/bash
set -e

###############################################################################
# Round 9: Add metadata envelope to all command outputs
###############################################################################

# Update docs if they exist
if [ -f /app/docs/output_schema.md ]; then
  cat >> /app/docs/output_schema.md << 'DOCEOF'

## Metadata Envelope

Every command's JSON output must include a top-level `"metadata"` object:

```json
{
  "metadata": {
    "tool": "mlforge",
    "version": "1.0",
    "command": "<command-name>",
    "evidence_dir": "<absolute-path>",
    "timestamp": "<ISO8601>"
  },
  ... rest of command output ...
}
```

This applies to all commands: ingest, timeline, verify, detect, lineage, query, diff, and report.
DOCEOF
fi

if [ -f /app/docs/spec.md ]; then
  cat >> /app/docs/spec.md << 'DOCEOF'

## Output Metadata

All commands include a `metadata` object in their JSON output with execution context:
- `tool`: always "mlforge"
- `version`: always "1.0"
- `command`: the subcommand name
- `evidence_dir`: the evidence directory path
- `timestamp`: ISO 8601 execution time
DOCEOF
fi

###############################################################################
# Patch main.go to add metadata to all command outputs
###############################################################################

cat > /tmp/r9_main_patch.py << 'PYEOF'
import re

with open("/app/cmd/mlforge/main.go", "r") as f:
    content = f.read()

# Step 1: Add the addMetadata helper function if not already present
if 'func addMetadata(' not in content:
    # Insert before scanConfigs or at the end of the file before the last function
    insert_marker = 'func scanConfigs('
    metadata_func = 'func addMetadata(result map[string]interface{}, cmd, dir string) map[string]interface{} {\n\tresult["metadata"] = map[string]interface{}{\n\t\t"tool":         "mlforge",\n\t\t"version":      "1.0",\n\t\t"command":      cmd,\n\t\t"evidence_dir": dir,\n\t\t"timestamp":    time.Now().UTC().Format(time.RFC3339),\n\t}\n\treturn result\n}\n\n'
    if insert_marker in content:
        content = content.replace(insert_marker, metadata_func + insert_marker)
    else:
        # Append before the very end
        content += '\n' + metadata_func

# Step 2: Add metadata wrapping in the main function.
# We need to add the metadata call after result is obtained but before output.
# The most reliable approach: find the error check after the switch and add
# the metadata call right before JSON output.

# Look for the pattern: error check followed by JSON marshaling
# In the main function, after the switch, there should be:
#   if err != nil { ... }
#   data, _ := json.MarshalIndent(result, ...)
#   fmt.Println(...)

# Find and wrap the JSON output section
lines = content.split('\n')
new_lines = []
inserted = False
i = 0
while i < len(lines):
    line = lines[i]
    # Look for the json.MarshalIndent line in the main function
    stripped = line.strip()
    if not inserted and 'json.MarshalIndent(result' in stripped:
        # Insert metadata wrapping before this line
        indent = line[:len(line) - len(line.lstrip())]
        new_lines.append(indent + 'if m, ok := result.(map[string]interface{}); ok {')
        new_lines.append(indent + '\taddMetadata(m, cmd, dir)')
        new_lines.append(indent + '}')
        new_lines.append(line)
        inserted = True
    else:
        new_lines.append(line)
    i += 1

if inserted:
    content = '\n'.join(new_lines)
else:
    print("WARNING: Could not find json.MarshalIndent line to patch")

with open("/app/cmd/mlforge/main.go", "w") as f:
    f.write(content)

print("main.go patched successfully for metadata")
PYEOF

python3 /tmp/r9_main_patch.py

###############################################################################
# Rebuild
###############################################################################
cd /app && go build -o mlforge ./cmd/mlforge
echo "Round 9: mlforge rebuilt successfully"
