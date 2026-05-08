Under /app/schema/ you'll find the spec for a custom schema definition language called MicroSchema:

* /app/schema/grammar.txt — PEG grammar for the schema language
* /app/schema/types.json — primitive type definitions (string, int, float, bool) with their validation rules and available constraints
* /app/schema/examples/ — example .mschema files showing the syntax in action

JSON data files that need validation are in /app/test_data/.

Build a schema validator compiler in Go. The tool needs to do three things: parse MicroSchema definition files into an internal representation, resolve cross-references between named types (one type can reference another as a field type), and validate JSON data against the compiled schema.

Three subcommands:

```
/app/schemaval compile /app/schema/examples/user.mschema -o /app/output/user.compiled.json
```
Parses the schema, resolves references, outputs a normalized JSON representation with structure:
`{"name": "TypeName", "fields": [{"name": "field_name", "type": "string", "required": true, "constraints": {...}}, ...]}`

```
/app/schemaval validate /app/output/user.compiled.json /app/test_data/users.json -o /app/output/user_validation.json
```
Takes a compiled schema and data file, produces a validation report.

```
/app/schemaval check /app/schema/examples/user.mschema /app/test_data/users.json -o /app/output/user_check.json
```
Compile + validate in one step.

Validation report format:
```json
{"valid": true/false, "errors": [{"path": "$.users[0].email", "message": "field is required", "rule": "required"}, ...], "records_checked": 5, "records_valid": 3, "records_invalid": 2}
```

Things to handle:
- Circular type references must be detected during compilation and reported as an error (exit code 1)
- Missing required fields produce errors with JSONPath-style paths (e.g. `$[0].email`)
- Type mismatches (expected int, got string) are reported
- Constraint violations (min/max value, minlen/maxlen, pattern regex) are reported
- If the data file contains a JSON array, validate each element independently and track per-record validity counts
- Schema files with syntax errors produce meaningful messages on stderr with exit code 1
