#!/bin/bash
set -e

########################################
# Round 5: Enhanced condition evaluation
# (&&, ||, contains, unresolved → false)
########################################

#---------------------------------------
# 1. Patch pipeline_executor.go
#---------------------------------------
python3 << 'PYEOF'
content = open('/app/pipeline_executor.go').read()

# Replace evaluateCondition with enhanced version + new evaluateSingle helper
old = '''func evaluateCondition(condition string, params map[string]string) bool {
\tresolved := substituteParams(condition, params)
\tif parts := strings.SplitN(resolved, "!=", 2); len(parts) == 2 {
\t\treturn strings.TrimSpace(parts[0]) != strings.TrimSpace(parts[1])
\t}
\tif parts := strings.SplitN(resolved, "==", 2); len(parts) == 2 {
\t\treturn strings.TrimSpace(parts[0]) == strings.TrimSpace(parts[1])
\t}
\treturn true
}'''

new = '''func evaluateSingle(expr string) bool {
\texpr = strings.TrimSpace(expr)
\tif expr == "" {
\t\treturn true
\t}
\tif parts := strings.SplitN(expr, " contains ", 2); len(parts) == 2 {
\t\treturn strings.Contains(strings.TrimSpace(parts[0]), strings.TrimSpace(parts[1]))
\t}
\tif parts := strings.SplitN(expr, "!=", 2); len(parts) == 2 {
\t\treturn strings.TrimSpace(parts[0]) != strings.TrimSpace(parts[1])
\t}
\tif parts := strings.SplitN(expr, "==", 2); len(parts) == 2 {
\t\treturn strings.TrimSpace(parts[0]) == strings.TrimSpace(parts[1])
\t}
\treturn true
}

func evaluateCondition(condition string, params map[string]string) bool {
\tresolved := substituteParams(condition, params)
\tif ok, _ := hasUnresolvedVars(resolved); ok {
\t\treturn false
\t}
\torParts := strings.Split(resolved, "||")
\tfor _, orPart := range orParts {
\t\torPart = strings.TrimSpace(orPart)
\t\tandParts := strings.Split(orPart, "&&")
\t\tallTrue := true
\t\tfor _, andPart := range andParts {
\t\t\tif !evaluateSingle(strings.TrimSpace(andPart)) {
\t\t\t\tallTrue = false
\t\t\t\tbreak
\t\t\t}
\t\t}
\t\tif allTrue {
\t\t\treturn true
\t\t}
\t}
\treturn false
}'''

assert content.count(old) == 1, f"EP1 fail: {content.count(old)}"
content = content.replace(old, new)

open('/app/pipeline_executor.go', 'w').write(content)
print("pipeline_executor.go patched OK")
PYEOF

#---------------------------------------
# 2. Rebuild
#---------------------------------------
cd /app && go build -o /usr/local/bin/nexus .
echo "Round 5 solution applied successfully"
