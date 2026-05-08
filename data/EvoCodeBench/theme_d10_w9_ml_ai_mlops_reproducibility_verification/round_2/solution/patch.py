#!/usr/bin/env python3
"""Patch main.go for Round 2: fix TOML parsing and error handling consistency."""

def find_func_bounds(code, sig):
    """Find start and end of a Go function by its signature."""
    start = code.index(sig)
    brace = code.index('{', start)
    depth = 1
    i = brace + 1
    while depth > 0:
        ch = code[i]
        if ch == '{':
            depth += 1
        elif ch == '}':
            depth -= 1
        elif ch == '"':
            i += 1
            while code[i] != '"':
                if code[i] == '\\':
                    i += 1
                i += 1
        elif ch == '`':
            i += 1
            while code[i] != '`':
                i += 1
        elif ch == '/' and i + 1 < len(code) and code[i + 1] == '/':
            while i < len(code) and code[i] != '\n':
                i += 1
        i += 1
    return start, i


def main():
    with open('main.go', 'r') as f:
        code = f.read()

    # ===== 1. Add outputError helper before verifyCheckpoint =====
    marker = 'func verifyCheckpoint(filename string) {'
    insert = '''func outputError(msg string) {
\tout, _ := json.Marshal(map[string]string{"error": msg})
\tfmt.Println(string(out))
\tos.Exit(1)
}

'''
    code = code.replace(marker, insert + marker, 1)

    # ===== 2. Fix all stderr+Exit(1) patterns to use outputError =====
    replacements = [
        # main() no args
        (
            '\t\tfmt.Fprintf(os.Stderr, "Usage: repro-verify <subcommand> [args...]\\n")\n\t\tos.Exit(1)',
            '\t\toutputError("usage: repro-verify <subcommand> [args...]")'
        ),
        # main() unknown subcommand
        (
            '\t\tfmt.Fprintf(os.Stderr, "Unknown subcommand: %s\\n", os.Args[1])\n\t\tos.Exit(1)',
            '\t\toutputError(fmt.Sprintf("unknown subcommand: %s", os.Args[1]))'
        ),
        # verify-checkpoint no file arg
        (
            '\t\t\tfmt.Fprintf(os.Stderr, "Usage: repro-verify verify-checkpoint <file>\\n")\n\t\t\tos.Exit(1)',
            '\t\t\toutputError("usage: repro-verify verify-checkpoint <file>")'
        ),
        # validate-manifest no file arg
        (
            '\t\t\tfmt.Fprintf(os.Stderr, "Usage: repro-verify validate-manifest <file>\\n")\n\t\t\tos.Exit(1)',
            '\t\t\toutputError("usage: repro-verify validate-manifest <file>")'
        ),
        # audit-lineage no file arg
        (
            '\t\t\tfmt.Fprintf(os.Stderr, "Usage: repro-verify audit-lineage <file>\\n")\n\t\t\tos.Exit(1)',
            '\t\t\toutputError("usage: repro-verify audit-lineage <file>")'
        ),
        # compareOutputs usage
        (
            '\t\tfmt.Fprintf(os.Stderr, "Usage: repro-verify compare-outputs <file1> <file2> [--atol F] [--rtol F] [--mode strict|relaxed]\\n")\n\t\tos.Exit(1)',
            '\t\toutputError("usage: repro-verify compare-outputs <file1> <file2> [--atol F] [--rtol F] [--mode strict|relaxed]")'
        ),
        # compareOutputs file1 invalid
        (
            '\t\tfmt.Fprintf(os.Stderr, "File 1 invalid: %s\\n", res1.Error)\n\t\tos.Exit(1)',
            '\t\toutputError(fmt.Sprintf("file 1 invalid: %s", res1.Error))'
        ),
        # compareOutputs file2 invalid
        (
            '\t\tfmt.Fprintf(os.Stderr, "File 2 invalid: %s\\n", res2.Error)\n\t\tos.Exit(1)',
            '\t\toutputError(fmt.Sprintf("file 2 invalid: %s", res2.Error))'
        ),
        # generateReport usage
        (
            '\t\tfmt.Fprintf(os.Stderr, "Usage: repro-verify generate-report <manifest.toml> [flags]\\n")\n\t\tos.Exit(1)',
            '\t\toutputError("usage: repro-verify generate-report <manifest.toml> [flags]")'
        ),
        # mergeCheckpoints usage
        (
            '\t\tfmt.Fprintf(os.Stderr, "Usage: repro-verify merge-checkpoints <output> <file1> <file2> ... [--conflict first|last|average]\\n")\n\t\tos.Exit(1)',
            '\t\toutputError("usage: repro-verify merge-checkpoints <output> <file1> <file2> ... [--conflict first|last|average]")'
        ),
        # mergeCheckpoints not enough files
        (
            '\t\tfmt.Fprintf(os.Stderr, "Need at least 2 input files\\n")\n\t\tos.Exit(1)',
            '\t\toutputError("need at least 2 input files")'
        ),
        # mergeCheckpoints invalid input file
        (
            '\t\t\tfmt.Fprintf(os.Stderr, "Invalid input file %s: %s\\n", f, res.Error)\n\t\t\tos.Exit(1)',
            '\t\t\toutputError(fmt.Sprintf("invalid input file %s: %s", f, res.Error))'
        ),
        # mergeCheckpoints write error
        (
            '\t\tfmt.Fprintf(os.Stderr, "Failed to write output: %v\\n", err)\n\t\tos.Exit(1)',
            '\t\toutputError(fmt.Sprintf("failed to write output: %v", err))'
        ),
        # driftAnalysis usage
        (
            '\t\tfmt.Fprintf(os.Stderr, "Usage: repro-verify drift-analysis <file1> <file2> ... \\n")\n\t\tos.Exit(1)',
            '\t\toutputError("usage: repro-verify drift-analysis <file1> <file2> ...")'
        ),
        # driftAnalysis invalid file
        (
            '\t\t\tfmt.Fprintf(os.Stderr, "Invalid file %s: %s\\n", f, res.Error)\n\t\t\tos.Exit(1)',
            '\t\t\toutputError(fmt.Sprintf("invalid file %s: %s", f, res.Error))'
        ),
        # driftAnalysis not enough files
        (
            '\t\tfmt.Fprintf(os.Stderr, "Need at least 2 checkpoint files\\n")\n\t\tos.Exit(1)',
            '\t\toutputError("need at least 2 checkpoint files")'
        ),
    ]

    for old, new in replacements:
        if old in code:
            code = code.replace(old, new, 1)

    # Fix merge shape mismatch errors (may appear multiple times with varying indentation)
    # These are inside nested loops so have deeper indentation
    code = code.replace(
        'fmt.Fprintf(os.Stderr, "Shape mismatch for tensor %s during average\\n", se.name)\n\t\t\t\t\t\tos.Exit(1)',
        'outputError(fmt.Sprintf("shape mismatch for tensor %s during average", se.name))'
    )
    # Second occurrence might have different indentation
    code = code.replace(
        'fmt.Fprintf(os.Stderr, "Shape mismatch for tensor %s during average\\n", se.name)\n\t\t\t\t\t\t\tos.Exit(1)',
        'outputError(fmt.Sprintf("shape mismatch for tensor %s during average", se.name))'
    )

    # ===== 3. Replace parseTOML function + add helpers =====
    start, end = find_func_bounds(code, 'func parseTOML(content string)')

    new_toml = '''func stripInlineComment(val string) string {
\tif len(val) > 0 && val[0] == '"' {
\t\tescaped := false
\t\tfor i := 1; i < len(val); i++ {
\t\t\tif escaped {
\t\t\t\tescaped = false
\t\t\t\tcontinue
\t\t\t}
\t\t\tif val[i] == '\\\\' {
\t\t\t\tescaped = true
\t\t\t\tcontinue
\t\t\t}
\t\t\tif val[i] == '"' {
\t\t\t\treturn val[:i+1]
\t\t\t}
\t\t}
\t\treturn val
\t}
\tidx := strings.Index(val, "#")
\tif idx >= 0 {
\t\treturn strings.TrimSpace(val[:idx])
\t}
\treturn val
}

func unquoteTOMLValue(val string) string {
\tif len(val) >= 2 && val[0] == '"' && val[len(val)-1] == '"' {
\t\treturn val[1 : len(val)-1]
\t}
\treturn val
}

func parseTOML(content string) map[string]map[string]string {
\tresult := make(map[string]map[string]string)
\tcurrentSection := ""
\tdepCount := 0
\thasDeps := false
\thasMetricsField := false
\tfor _, line := range strings.Split(content, "\\n") {
\t\tline = strings.TrimSpace(line)
\t\tif line == "" || strings.HasPrefix(line, "#") {
\t\t\tcontinue
\t\t}
\t\tif strings.HasPrefix(line, "[[dependencies]]") {
\t\t\thasDeps = true
\t\t\tcurrentSection = fmt.Sprintf("dep_%d", depCount)
\t\t\tdepCount++
\t\t\tcontinue
\t\t}
\t\tif strings.HasPrefix(line, "[") && strings.HasSuffix(line, "]") && !strings.HasPrefix(line, "[[") {
\t\t\tcurrentSection = line[1 : len(line)-1]
\t\t\tif _, ok := result[currentSection]; !ok {
\t\t\t\tresult[currentSection] = make(map[string]string)
\t\t\t}
\t\t\tcontinue
\t\t}
\t\tparts := strings.SplitN(line, "=", 2)
\t\tif len(parts) == 2 {
\t\t\tkey := strings.TrimSpace(parts[0])
\t\t\tval := strings.TrimSpace(parts[1])
\t\t\tval = stripInlineComment(val)
\t\t\tval = unquoteTOMLValue(val)
\t\t\tsection := currentSection
\t\t\tif section == "" && strings.Contains(key, ".") {
\t\t\t\tlastDot := strings.LastIndex(key, ".")
\t\t\t\tsection = key[:lastDot]
\t\t\t\tkey = key[lastDot+1:]
\t\t\t}
\t\t\tif section == "" {
\t\t\t\tif _, ok := result["_root"]; !ok {
\t\t\t\t\tresult["_root"] = make(map[string]string)
\t\t\t\t}
\t\t\t\tresult["_root"][key] = val
\t\t\t} else {
\t\t\t\tif _, ok := result[section]; !ok {
\t\t\t\t\tresult[section] = make(map[string]string)
\t\t\t\t}
\t\t\t\tresult[section][key] = val
\t\t\t}
\t\t\tif section == "outputs.metrics" {
\t\t\t\thasMetricsField = true
\t\t\t}
\t\t}
\t}
\tif hasDeps {
\t\tif _, ok := result["_meta"]; !ok {
\t\t\tresult["_meta"] = make(map[string]string)
\t\t}
\t\tresult["_meta"]["has_dependencies"] = "true"
\t}
\tif hasMetricsField {
\t\tif _, ok := result["_meta"]; !ok {
\t\t\tresult["_meta"] = make(map[string]string)
\t\t}
\t\tresult["_meta"]["has_metrics"] = "true"
\t}
\treturn result
}'''

    code = code[:start] + new_toml + code[end:]

    with open('main.go', 'w') as f:
        f.write(code)

    print("Patched main.go successfully")


if __name__ == '__main__':
    main()
