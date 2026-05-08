#!/bin/bash
set -e

########################################
# Round 8: Pipeline delete command
########################################

#---------------------------------------
# 1. Patch pipeline_store.go - add DeleteRun
#---------------------------------------
python3 << 'PYEOF'
content = open('/app/pipeline_store.go').read()

# SP1: Add DeleteRun method after ListRuns
old = 'func (ps *PipelineStore) ListRuns() []*PipelineRun {\n\tps.mu.RLock()\n\tdefer ps.mu.RUnlock()\n\tvar result []*PipelineRun\n\tfor _, run := range ps.runs {\n\t\tresult = append(result, run)\n\t}\n\treturn result\n}'
new = old + '\n\nfunc (ps *PipelineStore) DeleteRun(id string) error {\n\tps.mu.Lock()\n\tdefer ps.mu.Unlock()\n\tif _, ok := ps.runs[id]; !ok {\n\t\treturn fmt.Errorf("pipeline run not found: %s", id)\n\t}\n\tdelete(ps.runs, id)\n\treturn ps.save()\n}'
assert content.count(old) == 1, f"SP1 fail: {content.count(old)}"
content = content.replace(old, new)

open('/app/pipeline_store.go', 'w').write(content)
print("pipeline_store.go patched OK")
PYEOF

#---------------------------------------
# 2. Patch cli_pipeline.go - add delete subcommand
#---------------------------------------
python3 << 'PYEOF'
content = open('/app/cli_pipeline.go').read()

# CP1: Add delete case before default
old = '\tdefault:\n\t\tfmt.Fprintf(os.Stderr, "Unknown pipeline subcommand: %s\\n", args[0])\n\t\tos.Exit(1)\n\t}'
new = '\tcase "delete":\n\t\tif len(args) < 2 {\n\t\t\tfmt.Fprintln(os.Stderr, "run ID required")\n\t\t\tos.Exit(1)\n\t\t}\n\t\terr := ps.DeleteRun(args[1])\n\t\tif err != nil {\n\t\t\tfmt.Fprintf(os.Stderr, "Error: %v\\n", err)\n\t\t\tos.Exit(1)\n\t\t}\n\t\tresult := map[string]string{"deleted": args[1]}\n\t\tprintJSON(result)\n\n\tdefault:\n\t\tfmt.Fprintf(os.Stderr, "Unknown pipeline subcommand: %s\\n", args[0])\n\t\tos.Exit(1)\n\t}'
assert content.count(old) == 1, f"CP1 fail: {content.count(old)}"
content = content.replace(old, new)

open('/app/cli_pipeline.go', 'w').write(content)
print("cli_pipeline.go patched OK")
PYEOF

#---------------------------------------
# 3. Rebuild
#---------------------------------------
cd /app && go build -o /usr/local/bin/nexus .
echo "Round 8 solution applied successfully"
