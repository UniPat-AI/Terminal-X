# Static Analysis Pipeline Integration

## Overview

You have 5 independent static analysis modules that each work in isolation but use incompatible data formats. Your task is to wire them together into a working end-to-end code analysis pipeline by writing `analysis_pipeline.py` — the integration layer that connects all modules with proper format adapters, error propagation, and a CLI interface.

The pipeline analyzes programs written in a simple language and detects issues like unused variables, dead stores, unreachable code, uninitialized reads, and constant expressions.

## The Simple Language

The analysis target language has this syntax:

```
// Comments
let x = 5;                           // Variable declaration
x = x + 1;                           // Assignment
fn foo(a: int, b: int) -> int { }    // Function definition
if cond { ... } elif cond { ... } else { ... }
while cond { ... }
return expr;
print(expr);
// Operators: + - * / % == != < > <= >= && || !
// Literals: integers, strings, booleans (true/false)
```

## Module Descriptions

### 1. sa_lexer.py — Tokenizer

Tokenizes source code into `SATok` namedtuples with **5 fields**:

```python
SATok(toktype, content, line_num, col_num, length)
```

- `toktype`: string like "IDENT", "NUMBER", "PLUS", "LET", "FN", etc.
- `content`: raw text content
- `line_num`, `col_num`: 1-based source position
- `length`: token length in characters

Key function: `tokenize(source) -> list[SATok]`
Errors: raises `SALexError(message, line, col)`

### 2. sa_parser.py — Parser

Parses tokens into class-based AST nodes. **Expects tokens as dicts**:

```python
{"t": str, "c": str, "loc": (line, col)}
```

- `"t"`: token type string
- `"c"`: content string
- `"loc"`: tuple of (line_num, col_num)

This is a **3-field dict** format — no `length` field. Field names differ from SATok: `toktype` -> `"t"`, `content` -> `"c"`, `(line_num, col_num)` -> `"loc"` tuple.

Key function: `parse_tokens(tokens) -> Program` (class-based AST)
AST node classes: `Program`, `FuncDef`, `VarDecl`, `Assignment`, `IfBlock`, `WhileBlock`, `Return`, `Call`, `BinaryExpr`, `UnaryExpr`, `Identifier`, `NumberLit`, `StringLit`, `BoolLit`, `ExprStmt`
Errors: raises `SAParseError(message, line, col)`

### 3. cfg_builder.py — Control Flow Graph Builder

Builds CFGs from AST. **Expects dict-based AST** with format:

```python
{"kind": str, "line": int, "col": int, ...}
```

Where `kind` uses **lowercase_snake_case**: `"program"`, `"func_def"`, `"var_decl"`, `"assignment"`, `"if_block"`, `"while_block"`, `"return"`, `"call"`, `"binary_expr"`, `"identifier"`, `"number_lit"`, `"bool_lit"`, `"string_lit"`, `"expr_stmt"`

This differs from the parser's class names (e.g., `FuncDef` -> `"func_def"`, `IfBlock` -> `"if_block"`).

Key function: `build_cfg(ast_dict) -> dict[str, (entry_node, exit_node)]`
Output: `CFGNode` objects with `.block_id`, `.stmts`, `.successors`, `.predecessors`, `.is_entry`, `.is_exit`
Errors: raises `CFGError(message, line, col)`

### 4. analyzer.py — Dataflow Analysis Engine

Runs dataflow analyses on CFG. **Expects CFG as list of dicts**:

```python
[{"block_id": int, "stmts": [...], "succ": [int], "pred": [int]}, ...]
```

This differs from `CFGNode` objects — needs `.successors`/`.predecessors` (object lists) converted to `"succ"`/`"pred"` (integer ID lists).

Analyses available: `"reaching"`, `"liveness"`, `"available"`, `"constants"`

Key function: `run_analysis(cfg_blocks, name) -> AnalysisResult(analysis_name, block_results)`
Also: `run_all_analyses(cfg_blocks) -> list[AnalysisResult]`
Errors: raises `AnalysisError(message, analysis_name)`

### 5. reporter.py — Report Generator

Generates formatted reports. **Expects analysis results as dicts**:

```python
{
    "name": str,
    "findings": [{
        "type": str,         # e.g., "unused_variable"
        "severity": str,     # "error", "warning", "info"
        "location": {"file": str, "line": int, "col": int},
        "message": str,
        "variable": str,     # optional
        "confidence": str,   # "high", "medium", "low"
    }]
}
```

This differs from `AnalysisResult` namedtuples — you must transform raw dataflow facts (reaching defs, live vars, etc.) into concrete findings with types, severities, locations, and messages.

Key function: `generate_report(results, fmt, output_path) -> str`
Formats: `"json"`, `"text"`, `"sarif"`
Errors: raises `ReportError(message)`

## Integration Requirements

### Format Adapters (R1-R5)

1. **Token Adapter (R1)**: Convert `SATok(toktype, content, line_num, col_num, length)` to `{"t": toktype, "c": content, "loc": (line_num, col_num)}` — drop `length`, rename fields, nest location into tuple.

2. **AST-to-Dict Adapter (R2)**: Convert class-based AST nodes to dict-based format. Map class names to lowercase_snake_case `kind` values. Recursively convert all child nodes. Preserve `line`/`col` attributes.

3. **CFG-to-Blocks Adapter (R3)**: Convert `CFGNode` objects to block dicts. Replace `.successors`/`.predecessors` (object references) with `"succ"`/`"pred"` (lists of integer block IDs).

4. **Results-to-Findings Adapter (R4)**: Transform `AnalysisResult` namedtuples into findings dicts. This is the most complex adapter — you must interpret raw dataflow facts to produce actionable findings:
   - **Reaching definitions** → detect dead stores (variable defined but definition never reaches any use)
   - **Live variables** → detect unused variables (defined but never live), uninitialized reads (used but no definition reaches)
   - **Available expressions** → detect redundant computations
   - **Constant propagation** → detect constant expressions and constant branch conditions

5. **Error Adapter (R5)**: Map module-specific errors (`SALexError`, `SAParseError`, `CFGError`, `AnalysisError`, `ReportError`) to a unified `PipelineError(phase, message, file, line)` format.

### Pipeline Orchestration (R6-R10)

6. **End-to-End Pipeline (R6)**: Wire all 5 stages together: tokenize → parse → build CFG → analyze → report.

7. **Multi-File Analysis (R7)**: Accept multiple source files and build a combined call graph. Functions from all files should be analyzed together.

8. **Finding Deduplication (R8)**: Same issue found by multiple analyses should appear only once in the report (reporter handles this, but adapter must provide consistent locations).

9. **Severity Classification (R9)**: Assign severity based on finding type:
   - `error`: uninitialized_read
   - `warning`: unused_variable, dead_store, unreachable_code, constant_condition, unreachable_branch, unused_parameter
   - `info`: constant_expression, redundant_assignment, available_expression

10. **Source Location Tracking (R10)**: Line/col from tokens must survive through AST → CFG → analysis to appear in findings.

### CLI Interface (R11-R14)

11. **CLI Command (R11)**: `python3 analysis_pipeline.py analyze <file> [<file2> ...]`

12. **Analysis Selection (R12)**: `--analyses all|reaching|liveness|constants|available` (comma-separated for multiple)

13. **Output Format (R13)**: `--format json|text|sarif` (default: json)

14. **Severity Filter (R14)**: `--severity error|warning|info` (default: info — show all)

15. **Output Path (R15)**: `--output <path>` (default: stdout)

### Analysis Quality (R16-R20)

16. **Unused Variables (R16)**: Detect variables that are defined but never read anywhere.

17. **Dead Stores (R17)**: Detect assignments where the value is overwritten before being read.

18. **Unreachable Code (R18)**: Detect code after return statements.

19. **Constant Propagation (R19)**: Detect expressions that always evaluate to constants.

20. **Uninitialized Reads (R20)**: Detect variables that may be read before being assigned.

### Error Handling (R21-R23)

21. **Graceful Lex Errors (R21)**: Invalid source characters produce `PipelineError` with phase="lexer".

22. **Graceful Parse Errors (R22)**: Syntax errors produce `PipelineError` with phase="parser".

23. **Graceful Analysis Errors (R23)**: Analysis failures produce `PipelineError` with phase="analyzer".

## Constraints

- You MUST NOT modify any of the 5 existing modules (sa_lexer.py, sa_parser.py, cfg_builder.py, analyzer.py, reporter.py)
- All integration logic goes in `analysis_pipeline.py`
- No external dependencies (stdlib only)
- The pipeline must be deterministic (same input → same output)

## File Layout

```
/app/
  sa_lexer.py          # DO NOT MODIFY
  sa_parser.py         # DO NOT MODIFY
  cfg_builder.py       # DO NOT MODIFY
  analyzer.py          # DO NOT MODIFY
  reporter.py          # DO NOT MODIFY
  samples/
    simple.src
    branching.src
    loops.src
    functions.src
    multi_a.src
    multi_b.src
    bugs.src
  analysis_pipeline.py  # YOUR CODE HERE
  output/               # Output directory
```

## Example Usage

```bash
# Analyze a single file with all analyses, JSON output
python3 analysis_pipeline.py analyze samples/simple.src

# Analyze with specific analyses
python3 analysis_pipeline.py analyze samples/bugs.src --analyses reaching,liveness

# Multi-file analysis
python3 analysis_pipeline.py analyze samples/multi_a.src samples/multi_b.src --format text

# Filter by severity
python3 analysis_pipeline.py analyze samples/bugs.src --severity warning --format sarif

# Write to file
python3 analysis_pipeline.py analyze samples/bugs.src --output output/report.json
```
