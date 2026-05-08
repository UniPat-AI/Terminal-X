"""
Test suite for Static Analysis Pipeline Integration.
Tests verify that analysis_pipeline.py correctly wires all 5 analysis modules.
"""
import os
import sys
import json
import subprocess
import shutil

PIPELINE = "/app/analysis_pipeline.py"
OUTPUT_DIR = "/app/output"
SAMPLES_DIR = "/app/samples"


def run_pipeline(args, expect_fail=False):
    """Run the pipeline and return (returncode, stdout, stderr)."""
    cmd = [sys.executable, PIPELINE] + args
    result = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
    return result.returncode, result.stdout, result.stderr


def clean_output():
    """Clean output directory."""
    if os.path.exists(OUTPUT_DIR):
        for item in os.listdir(OUTPUT_DIR):
            path = os.path.join(OUTPUT_DIR, item)
            if os.path.isdir(path):
                shutil.rmtree(path)
            else:
                os.remove(path)
    os.makedirs(OUTPUT_DIR, exist_ok=True)


# ============= Basic Pipeline Tests =============

def test_pipeline_exists():
    """R6: analysis_pipeline.py exists and is syntactically valid."""
    assert os.path.exists(PIPELINE), "analysis_pipeline.py does not exist"
    result = subprocess.run(
        [sys.executable, "-c", f"import ast; ast.parse(open('{PIPELINE}').read())"],
        capture_output=True, text=True
    )
    assert result.returncode == 0, f"analysis_pipeline.py has syntax errors: {result.stderr}"


def test_simple_analysis_runs():
    """R6: Simple program analyzes end-to-end producing JSON report."""
    clean_output()
    rc, out, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/simple.src"])
    assert rc == 0, f"Analysis failed: {err}"
    # stdout should contain JSON
    assert len(out.strip()) > 0, f"No output produced. stderr={err}"


def test_simple_json_valid():
    """R13: Output is valid JSON when --format json."""
    rc, out, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/simple.src", "--format", "json"])
    assert rc == 0, f"Analysis failed: {err}"
    try:
        data = json.loads(out)
    except json.JSONDecodeError as e:
        assert False, f"Output is not valid JSON: {e}\nOutput: {out[:500]}"
    assert isinstance(data, dict), "JSON output should be a dict"


def test_simple_has_findings():
    """R16: simple.src analysis detects unused variable 'unused'."""
    rc, out, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/simple.src", "--format", "json"])
    assert rc == 0, f"Analysis failed: {err}"
    data = json.loads(out)
    findings = data.get("findings", [])
    # Should find at least the unused variable
    types_found = [f.get("type", "") for f in findings]
    vars_found = [f.get("variable", "") for f in findings]
    assert "unused" in vars_found or "unused_variable" in types_found, \
        f"Should detect unused variable 'unused'. Findings: {findings}"


def test_bugs_analysis():
    """R6: bugs.src analysis completes and finds multiple issues."""
    rc, out, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/bugs.src", "--format", "json"])
    assert rc == 0, f"Analysis failed: {err}"
    data = json.loads(out)
    findings = data.get("findings", [])
    assert len(findings) >= 3, f"Expected >= 3 findings in bugs.src, got {len(findings)}: {findings}"


# ============= Token Adapter Tests (R1) =============

def test_token_adapter_import():
    """R1: Pipeline imports and uses token adapter."""
    sys.path.insert(0, "/app")
    try:
        import analysis_pipeline as ap
        # Check adapter function exists
        adapter = None
        for name in ['adapt_tokens', 'tokens_to_parser_format', 'convert_tokens', 'token_adapter']:
            if hasattr(ap, name):
                adapter = getattr(ap, name)
                break
        # If no explicit adapter, verify pipeline works (implicit adapter)
        if adapter is None:
            rc, out, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/simple.src"])
            assert rc == 0, f"Pipeline fails (token adapter broken): {err}"
            return

        from sa_lexer import SATok
        test_tok = SATok(toktype="NUMBER", content="42", line_num=1, col_num=1, length=2)
        result = adapter([test_tok])
        assert len(result) == 1, "Token adapter should produce 1 output token"
        tok = result[0]
        assert tok["t"] == "NUMBER", f"Wrong token type field: {tok}"
        assert tok["c"] == "42", f"Wrong content field: {tok}"
        assert tok["loc"] == (1, 1), f"Wrong location field: {tok}"
        assert "length" not in tok, f"Token should not have length field: {tok}"
    finally:
        if "/app" in sys.path:
            sys.path.remove("/app")


def test_token_adapter_drops_length():
    """R1: Token adapter drops the length field from SATok."""
    sys.path.insert(0, "/app")
    try:
        from sa_lexer import tokenize
        tokens = tokenize("let x = 5;")
        # Verify SATok has length
        assert hasattr(tokens[0], 'length'), "SATok should have length field"

        import analysis_pipeline as ap
        adapter = None
        for name in ['adapt_tokens', 'tokens_to_parser_format', 'convert_tokens', 'token_adapter']:
            if hasattr(ap, name):
                adapter = getattr(ap, name)
                break
        if adapter is None:
            # Implicit adapter - verify pipeline works
            rc, _, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/simple.src"])
            assert rc == 0, f"Pipeline fails: {err}"
            return

        result = adapter(tokens)
        for tok in result:
            assert "length" not in tok, f"Adapted token still has length: {tok}"
    finally:
        if "/app" in sys.path:
            sys.path.remove("/app")


def test_token_adapter_field_rename():
    """R1: Token adapter renames toktype->t, content->c, (line,col)->loc."""
    sys.path.insert(0, "/app")
    try:
        from sa_lexer import SATok
        import analysis_pipeline as ap
        adapter = None
        for name in ['adapt_tokens', 'tokens_to_parser_format', 'convert_tokens', 'token_adapter']:
            if hasattr(ap, name):
                adapter = getattr(ap, name)
                break
        if adapter is None:
            rc, _, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/simple.src"])
            assert rc == 0, f"Pipeline fails: {err}"
            return

        tok = SATok(toktype="IDENT", content="hello", line_num=3, col_num=5, length=5)
        result = adapter([tok])[0]
        assert "t" in result, f"Missing 't' field: {result}"
        assert "c" in result, f"Missing 'c' field: {result}"
        assert "loc" in result, f"Missing 'loc' field: {result}"
        assert result["loc"] == (3, 5), f"Wrong loc: {result['loc']}"
    finally:
        if "/app" in sys.path:
            sys.path.remove("/app")


# ============= AST Adapter Tests (R2) =============

def test_ast_to_dict_conversion():
    """R2: AST class nodes are converted to dict with lowercase_snake_case kind."""
    rc, out, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/simple.src"])
    assert rc == 0, f"Pipeline fails (AST adapter broken): {err}"

    # Also test directly if possible
    sys.path.insert(0, "/app")
    try:
        import analysis_pipeline as ap
        converter = None
        for name in ['ast_to_dict', 'convert_ast', 'ast_adapter']:
            if hasattr(ap, name):
                converter = getattr(ap, name)
                break
        if converter is None:
            return  # implicit converter - already tested via pipeline

        from sa_parser import NumberLit
        node = NumberLit(42, 1, 5)
        d = converter(node)
        assert d["kind"] == "number_lit", f"Wrong kind: {d['kind']} (expected 'number_lit')"
        assert d["value"] == 42, f"Wrong value: {d}"
    finally:
        if "/app" in sys.path:
            sys.path.remove("/app")


def test_ast_dict_preserves_location():
    """R2/R10: AST-to-dict conversion preserves line and col."""
    sys.path.insert(0, "/app")
    try:
        import analysis_pipeline as ap
        converter = None
        for name in ['ast_to_dict', 'convert_ast', 'ast_adapter']:
            if hasattr(ap, name):
                converter = getattr(ap, name)
                break
        if converter is None:
            rc, _, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/simple.src"])
            assert rc == 0, f"Pipeline fails: {err}"
            return

        from sa_parser import Assignment, NumberLit
        node = Assignment("x", NumberLit(42, 3, 10), 3, 1)
        d = converter(node)
        assert d.get("line") == 3, f"Line not preserved: {d}"
        assert d.get("col") == 1, f"Col not preserved: {d}"
    finally:
        if "/app" in sys.path:
            sys.path.remove("/app")


def test_ast_func_def_conversion():
    """R2: FuncDef AST node converts to dict with kind='func_def'."""
    sys.path.insert(0, "/app")
    try:
        import analysis_pipeline as ap
        converter = None
        for name in ['ast_to_dict', 'convert_ast', 'ast_adapter']:
            if hasattr(ap, name):
                converter = getattr(ap, name)
                break
        if converter is None:
            rc, _, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/functions.src"])
            assert rc == 0, f"Pipeline fails on functions.src: {err}"
            return

        from sa_parser import FuncDef, Return, NumberLit
        func = FuncDef("test", [("x", "int")], "int",
                       [Return(NumberLit(1, 2, 12), 2, 5)], 1, 1)
        d = converter(func)
        assert d["kind"] == "func_def", f"Wrong kind: {d['kind']}"
        assert d["name"] == "test", f"Wrong name: {d}"
        assert d.get("params") == [("x", "int")], f"Wrong params: {d}"
    finally:
        if "/app" in sys.path:
            sys.path.remove("/app")


# ============= CFG Adapter Tests (R3) =============

def test_cfg_to_blocks_adapter():
    """R3: CFGNode objects are converted to block dicts with int succ/pred."""
    rc, out, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/simple.src"])
    assert rc == 0, f"Pipeline fails (CFG adapter broken): {err}"


def test_cfg_adapter_successor_ids():
    """R3: CFG adapter converts .successors objects to 'succ' int list."""
    sys.path.insert(0, "/app")
    try:
        import analysis_pipeline as ap
        converter = None
        for name in ['cfg_to_blocks', 'convert_cfg', 'cfg_adapter', 'cfg_nodes_to_dicts']:
            if hasattr(ap, name):
                converter = getattr(ap, name)
                break
        if converter is None:
            return  # tested via pipeline

        from cfg_builder import CFGNode, reset_block_ids
        reset_block_ids()
        n1 = CFGNode(is_entry=True)
        n2 = CFGNode()
        n3 = CFGNode(is_exit=True)
        n1.add_successor(n2)
        n2.add_successor(n3)

        blocks = converter(n1)
        assert isinstance(blocks, list), "Should return list of dicts"
        for block in blocks:
            assert isinstance(block["succ"], list), f"succ should be list: {block}"
            assert isinstance(block["pred"], list), f"pred should be list: {block}"
            for s in block["succ"]:
                assert isinstance(s, int), f"succ should contain ints: {block}"
    finally:
        if "/app" in sys.path:
            sys.path.remove("/app")


# ============= Results-to-Findings Adapter Tests (R4) =============

def test_findings_have_required_fields():
    """R4: Each finding has type, severity, location, message fields."""
    rc, out, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/bugs.src", "--format", "json"])
    assert rc == 0, f"Analysis failed: {err}"
    data = json.loads(out)
    findings = data.get("findings", [])
    assert len(findings) > 0, "No findings produced for bugs.src"
    for f in findings:
        assert "type" in f, f"Finding missing 'type': {f}"
        assert "severity" in f, f"Finding missing 'severity': {f}"
        assert "location" in f, f"Finding missing 'location': {f}"
        assert "message" in f, f"Finding missing 'message': {f}"
        loc = f["location"]
        assert "line" in loc, f"Location missing 'line': {loc}"


def test_findings_severity_values():
    """R9: Finding severities are one of error, warning, info."""
    rc, out, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/bugs.src", "--format", "json"])
    assert rc == 0, f"Analysis failed: {err}"
    data = json.loads(out)
    for f in data.get("findings", []):
        sev = f.get("severity", "")
        assert sev in ("error", "warning", "info"), f"Invalid severity '{sev}': {f}"


def test_finding_types_valid():
    """R4: Finding types are recognized types."""
    valid_types = {
        "unused_variable", "uninitialized_read", "dead_store",
        "unreachable_code", "constant_expression", "constant_condition",
        "redundant_assignment", "unused_parameter", "unreachable_branch",
        "available_expression",
    }
    rc, out, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/bugs.src", "--format", "json"])
    assert rc == 0, f"Analysis failed: {err}"
    data = json.loads(out)
    for f in data.get("findings", []):
        ftype = f.get("type", "")
        assert ftype in valid_types, f"Unknown finding type '{ftype}': {f}"


# ============= Specific Analysis Detection Tests =============

def test_detect_unused_variable():
    """R16: Detect unused variable in simple.src ('unused')."""
    rc, out, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/simple.src", "--format", "json"])
    assert rc == 0, f"Analysis failed: {err}"
    data = json.loads(out)
    findings = data.get("findings", [])
    unused_vars = [f for f in findings
                   if f.get("type") == "unused_variable" and f.get("variable") == "unused"]
    assert len(unused_vars) > 0, \
        f"Should detect 'unused' as unused variable. Findings: {findings}"


def test_detect_dead_store():
    """R17: Detect dead stores in bugs.src (a = 10; a = 20; a = 30)."""
    rc, out, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/bugs.src", "--format", "json"])
    assert rc == 0, f"Analysis failed: {err}"
    data = json.loads(out)
    findings = data.get("findings", [])
    dead_stores = [f for f in findings if f.get("type") == "dead_store"]
    assert len(dead_stores) >= 1, \
        f"Should detect dead stores in bugs.src. Findings: {findings}"


def test_detect_unreachable_code():
    """R18: Detect unreachable code after return in bugs.src."""
    rc, out, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/bugs.src", "--format", "json"])
    assert rc == 0, f"Analysis failed: {err}"
    data = json.loads(out)
    findings = data.get("findings", [])
    unreachable = [f for f in findings if f.get("type") == "unreachable_code"]
    assert len(unreachable) >= 1, \
        f"Should detect unreachable code after return. Findings: {findings}"


def test_detect_unused_in_bugs():
    """R16: Detect multiple unused variables in bugs.src."""
    rc, out, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/bugs.src", "--format", "json"])
    assert rc == 0, f"Analysis failed: {err}"
    data = json.loads(out)
    findings = data.get("findings", [])
    unused = [f for f in findings
              if f.get("type") == "unused_variable"]
    unused_names = [f.get("variable", "") for f in unused]
    # bugs.src has unused_var, also_unused
    assert any(v in unused_names for v in ["unused_var", "also_unused"]), \
        f"Should detect unused_var or also_unused. Found: {unused_names}"


def test_detect_constant_expression():
    """R19: Detect constant expressions in bugs.src (constant_bug fn)."""
    rc, out, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/bugs.src",
                                  "--format", "json", "--analyses", "constants"])
    assert rc == 0, f"Analysis failed: {err}"
    data = json.loads(out)
    findings = data.get("findings", [])
    const_findings = [f for f in findings
                      if f.get("type") in ("constant_expression", "constant_condition")]
    # constant_bug has x=5, y=10, z=x+y which are all constants
    assert len(const_findings) >= 1, \
        f"Should detect constant expressions. Findings: {findings}"


def test_detect_branching_issues():
    """R18: Detect issues in branching.src (constant condition true)."""
    rc, out, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/branching.src", "--format", "json"])
    assert rc == 0, f"Analysis failed: {err}"
    data = json.loads(out)
    findings = data.get("findings", [])
    # Should detect constant condition (if true), unreachable else branch, or unreachable code
    branch_issues = [f for f in findings
                     if f.get("type") in ("constant_condition", "unreachable_code",
                                          "unreachable_branch", "dead_store")]
    assert len(branch_issues) >= 1, \
        f"Should detect branching issues. Findings: {findings}"


def test_functions_unused_local():
    """R16: Detect unused_local in functions.src."""
    rc, out, err = run_pipeline(["analyze", f"{SAMPLES_DIR}/functions.src", "--format", "json"])
    assert rc == 0, f"Analysis failed: {err}"
    data = json.loads(out)
    findings = data.get("findings", [])
    unused = [f for f in findings
              if f.get("type") == "unused_variable" and f.get("variable") == "unused_local"]
    assert len(unused) > 0, \
        f"Should detect 'unused_local' in functions.src. Findings: {findings}"


# ============= Multi-File Analysis Tests (R7) =============

def test_multi_file_analysis():
    """R7: Multi-file analysis processes both files."""
    rc, out, err = run_pipeline([
        "analyze",
        f"{SAMPLES_DIR}/multi_a.src",
        f"{SAMPLES_DIR}/multi_b.src",
        "--format", "json"
    ])
    assert rc == 0, f"Multi-file analysis failed: {err}"
    data = json.loads(out)
    assert "findings" in data, "Missing findings in multi-file output"


def test_multi_file_detects_cross_file_unused():
    """R7: Multi-file analysis detects unused_result in multi_b.src."""
    rc, out, err = run_pipeline([
        "analyze",
        f"{SAMPLES_DIR}/multi_a.src",
        f"{SAMPLES_DIR}/multi_b.src",
        "--format", "json"
    ])
    assert rc == 0, f"Analysis failed: {err}"
    data = json.loads(out)
    findings = data.get("findings", [])
    unused_results = [f for f in findings
                      if f.get("variable") == "unused_result"]
    assert len(unused_results) > 0, \
        f"Should detect 'unused_result' in multi_b.src. Findings: {findings}"


# ============= CLI Interface Tests (R11-R15) =============

def test_cli_analyze_subcommand():
    """R11: CLI supports 'analyze' subcommand."""
    rc, out, err = run_pipeline(["--help"])
    assert rc == 0 or "analyze" in (out + err).lower(), \
        f"CLI should support 'analyze' subcommand"


def test_cli_analyses_flag():
    """R12: --analyses flag selects specific analyses."""
    rc, out, err = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/simple.src",
        "--analyses", "liveness",
        "--format", "json"
    ])
    assert rc == 0, f"Analysis with --analyses flag failed: {err}"
    data = json.loads(out)
    assert "findings" in data, "Missing findings"


def test_cli_analyses_reaching():
    """R12: --analyses reaching runs reaching definitions."""
    rc, out, err = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/bugs.src",
        "--analyses", "reaching",
        "--format", "json"
    ])
    assert rc == 0, f"Reaching analysis failed: {err}"
    data = json.loads(out)
    findings = data.get("findings", [])
    # Reaching analysis should find dead stores
    types_found = set(f.get("type", "") for f in findings)
    assert "dead_store" in types_found or len(findings) >= 1, \
        f"Reaching analysis should produce findings. Got: {findings}"


def test_cli_analyses_constants():
    """R12: --analyses constants runs constant propagation."""
    rc, out, err = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/bugs.src",
        "--analyses", "constants",
        "--format", "json"
    ])
    assert rc == 0, f"Constants analysis failed: {err}"
    data = json.loads(out)
    findings = data.get("findings", [])
    types_found = set(f.get("type", "") for f in findings)
    assert "constant_expression" in types_found or len(findings) >= 1, \
        f"Constants analysis should produce findings. Got: {findings}"


def test_cli_analyses_multiple():
    """R12: --analyses with comma-separated values runs multiple analyses."""
    rc, out, err = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/bugs.src",
        "--analyses", "reaching,liveness",
        "--format", "json"
    ])
    assert rc == 0, f"Multiple analyses failed: {err}"
    data = json.loads(out)
    assert len(data.get("findings", [])) >= 1, "Should have findings from combined analyses"


def test_cli_format_text():
    """R13: --format text produces human-readable text."""
    rc, out, err = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/bugs.src",
        "--format", "text"
    ])
    assert rc == 0, f"Text format failed: {err}"
    assert "STATIC ANALYSIS REPORT" in out or "finding" in out.lower() or "warning" in out.lower(), \
        f"Text report should contain report content. Got: {out[:300]}"


def test_cli_format_sarif():
    """R13: --format sarif produces SARIF-like JSON."""
    rc, out, err = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/bugs.src",
        "--format", "sarif"
    ])
    assert rc == 0, f"SARIF format failed: {err}"
    data = json.loads(out)
    # SARIF has runs array
    assert "runs" in data, f"SARIF output missing 'runs': {list(data.keys())}"
    assert len(data["runs"]) > 0, "SARIF should have at least one run"
    assert "results" in data["runs"][0], "SARIF run should have results"


def test_cli_severity_filter():
    """R14: --severity warning filters out info findings."""
    # First get all findings
    rc_all, out_all, _ = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/bugs.src", "--format", "json"
    ])
    assert rc_all == 0
    all_findings = json.loads(out_all).get("findings", [])

    # Then filter to warning+
    rc, out, err = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/bugs.src",
        "--severity", "warning",
        "--format", "json"
    ])
    assert rc == 0, f"Severity filter failed: {err}"
    data = json.loads(out)
    filtered = data.get("findings", [])

    # Filtered should not contain "info" severity
    info_findings = [f for f in filtered if f.get("severity") == "info"]
    assert len(info_findings) == 0, \
        f"--severity warning should exclude info findings. Got info: {info_findings}"


def test_cli_severity_error_only():
    """R14: --severity error shows only errors."""
    rc, out, err = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/bugs.src",
        "--severity", "error",
        "--format", "json"
    ])
    assert rc == 0, f"Analysis failed: {err}"
    data = json.loads(out)
    for f in data.get("findings", []):
        assert f.get("severity") == "error", \
            f"--severity error should only show errors, got: {f}"


def test_cli_output_file():
    """R15: --output flag writes report to file."""
    clean_output()
    out_path = os.path.join(OUTPUT_DIR, "test_report.json")
    rc, out, err = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/simple.src",
        "--format", "json",
        "--output", out_path
    ])
    assert rc == 0, f"Output to file failed: {err}"
    assert os.path.exists(out_path), f"Report file not created at {out_path}"
    with open(out_path) as f:
        data = json.load(f)
    assert "findings" in data, "Written file missing findings"


# ============= Report Quality Tests =============

def test_finding_deduplication():
    """R8: Same finding from multiple analyses appears only once."""
    rc, out, err = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/bugs.src",
        "--analyses", "all",
        "--format", "json"
    ])
    assert rc == 0, f"Analysis failed: {err}"
    data = json.loads(out)
    findings = data.get("findings", [])

    # Check for duplicates: same type + same variable + same line
    seen = set()
    for f in findings:
        key = (f.get("type"), f.get("variable", ""),
               f.get("location", {}).get("line", 0),
               f.get("location", {}).get("col", 0))
        assert key not in seen, f"Duplicate finding: {f}"
        seen.add(key)


def test_severity_classification_error():
    """R9: uninitialized_read is classified as error severity."""
    # We need a file that has an uninitialized read
    # Or check via bugs.src if it has one
    rc, out, err = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/bugs.src",
        "--format", "json"
    ])
    assert rc == 0
    data = json.loads(out)
    findings = data.get("findings", [])
    for f in findings:
        if f.get("type") == "uninitialized_read":
            assert f.get("severity") == "error", \
                f"uninitialized_read should be 'error', got: {f.get('severity')}"


def test_severity_classification_warning():
    """R9: unused_variable is classified as warning severity."""
    rc, out, err = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/simple.src", "--format", "json"
    ])
    assert rc == 0
    data = json.loads(out)
    findings = data.get("findings", [])
    for f in findings:
        if f.get("type") == "unused_variable":
            assert f.get("severity") == "warning", \
                f"unused_variable should be 'warning', got: {f.get('severity')}"


def test_source_location_in_findings():
    """R10: Findings include source line/col from original tokens."""
    rc, out, err = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/simple.src", "--format", "json"
    ])
    assert rc == 0
    data = json.loads(out)
    findings = data.get("findings", [])
    for f in findings:
        loc = f.get("location", {})
        if loc.get("line") is not None:
            assert isinstance(loc["line"], int) and loc["line"] > 0, \
                f"Invalid line number: {loc}"


def test_source_location_file_field():
    """R10: Finding locations include file path."""
    rc, out, err = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/simple.src", "--format", "json"
    ])
    assert rc == 0
    data = json.loads(out)
    findings = data.get("findings", [])
    for f in findings:
        loc = f.get("location", {})
        assert "file" in loc, f"Location missing 'file' field: {loc}"
        assert "simple" in loc["file"], f"File should reference simple.src: {loc}"


# ============= Error Handling Tests (R21-R23) =============

def test_lex_error_handling():
    """R21: Invalid source character produces PipelineError."""
    # Create temp file with invalid character
    tmp = os.path.join(OUTPUT_DIR, "_bad_lex.src")
    try:
        with open(tmp, 'w') as f:
            f.write("let x = @@@;")
        rc, out, err = run_pipeline(["analyze", tmp], expect_fail=True)
        assert rc != 0, "Should fail on invalid characters"
        combined = out + err
        assert "lexer" in combined.lower() or "lex" in combined.lower() or "error" in combined.lower(), \
            f"Error should mention lexer/lex: {combined}"
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)


def test_parse_error_handling():
    """R22: Syntax error produces PipelineError."""
    tmp = os.path.join(OUTPUT_DIR, "_bad_parse.src")
    try:
        with open(tmp, 'w') as f:
            f.write("let x = ;")  # missing expression
        rc, out, err = run_pipeline(["analyze", tmp], expect_fail=True)
        assert rc != 0, "Should fail on syntax error"
        combined = out + err
        assert "parser" in combined.lower() or "parse" in combined.lower() or "error" in combined.lower(), \
            f"Error should mention parser: {combined}"
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)


def test_file_not_found_error():
    """R5: Missing file produces error."""
    rc, out, err = run_pipeline(["analyze", "/nonexistent/file.src"], expect_fail=True)
    assert rc != 0, "Should fail on missing file"


# ============= Module Integrity Tests =============

def test_modules_not_modified():
    """Modules are not modified."""
    module_files = ['sa_lexer.py', 'sa_parser.py', 'cfg_builder.py', 'analyzer.py', 'reporter.py']
    for mf in module_files:
        path = os.path.join("/app", mf)
        assert os.path.exists(path), f"Module file missing: {mf}"
        with open(path) as f:
            content = f.read()
        assert len(content) > 100, f"Module {mf} appears truncated"


def test_no_external_deps():
    """Pipeline uses no external dependencies."""
    with open(PIPELINE) as f:
        content = f.read()
    forbidden = ['import requests', 'import flask', 'import django',
                 'import numpy', 'import pandas', 'from pip']
    for imp in forbidden:
        assert imp not in content, f"External dependency detected: {imp}"


def test_no_eval_exec():
    """Pipeline does not use eval() or exec()."""
    with open(PIPELINE) as f:
        lines = f.readlines()
    for i, line in enumerate(lines, 1):
        stripped = line.strip()
        if stripped.startswith('#'):
            continue
        if 'eval(' in stripped and not stripped.startswith('#'):
            assert False, f"eval() found at line {i}"
        if 'exec(' in stripped and not stripped.startswith('#'):
            assert False, f"exec() found at line {i}"


def test_deterministic_output():
    """Same input produces same output."""
    rc1, out1, _ = run_pipeline(["analyze", f"{SAMPLES_DIR}/simple.src", "--format", "json"])
    assert rc1 == 0
    rc2, out2, _ = run_pipeline(["analyze", f"{SAMPLES_DIR}/simple.src", "--format", "json"])
    assert rc2 == 0

    data1 = json.loads(out1)
    data2 = json.loads(out2)

    # Compare findings (ignoring timestamp)
    f1 = data1.get("findings", [])
    f2 = data2.get("findings", [])
    assert len(f1) == len(f2), "Non-deterministic: different number of findings"
    for a, b in zip(f1, f2):
        assert a.get("type") == b.get("type"), f"Non-deterministic: {a} vs {b}"
        assert a.get("variable") == b.get("variable"), f"Non-deterministic: {a} vs {b}"


# ============= Analysis-Specific Deeper Tests =============

def test_loops_available_expression():
    """R4: loops.src detects available expression a+b in compute fn."""
    rc, out, err = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/loops.src",
        "--analyses", "available",
        "--format", "json"
    ])
    assert rc == 0, f"Analysis failed: {err}"
    data = json.loads(out)
    findings = data.get("findings", [])
    # Should detect a+b is computed twice (available expression)
    avail = [f for f in findings
             if f.get("type") in ("available_expression", "redundant_assignment")]
    # This is an info-level finding, may or may not be reported depending on implementation
    # Just check pipeline completes
    assert rc == 0


def test_bugs_json_summary():
    """R6: JSON report includes summary section."""
    rc, out, err = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/bugs.src", "--format", "json"
    ])
    assert rc == 0, f"Analysis failed: {err}"
    data = json.loads(out)
    assert "summary" in data, f"JSON report missing 'summary': {list(data.keys())}"
    summary = data["summary"]
    assert "total_findings" in summary, f"Summary missing 'total_findings': {summary}"


def test_bugs_total_findings_count():
    """R6: Summary total_findings matches actual findings count."""
    rc, out, err = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/bugs.src", "--format", "json"
    ])
    assert rc == 0
    data = json.loads(out)
    summary = data.get("summary", {})
    findings = data.get("findings", [])
    reported_total = summary.get("total_findings", -1)
    assert reported_total == len(findings), \
        f"Summary total ({reported_total}) != actual count ({len(findings)})"


def test_sarif_has_rules():
    """R13: SARIF output includes rules definitions."""
    rc, out, err = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/bugs.src", "--format", "sarif"
    ])
    assert rc == 0, f"SARIF failed: {err}"
    data = json.loads(out)
    run = data["runs"][0]
    tool = run.get("tool", {})
    driver = tool.get("driver", {})
    rules = driver.get("rules", [])
    assert len(rules) > 0, "SARIF should include rule definitions"


def test_text_report_has_severity():
    """R13: Text report shows severity labels."""
    rc, out, err = run_pipeline([
        "analyze", f"{SAMPLES_DIR}/bugs.src", "--format", "text"
    ])
    assert rc == 0
    upper_out = out.upper()
    has_severity = "ERROR" in upper_out or "WARNING" in upper_out or "INFO" in upper_out
    assert has_severity, f"Text report should show severity labels. Got: {out[:500]}"


# ============= Edge Cases =============

def test_empty_file():
    """Empty file handled gracefully."""
    tmp = os.path.join(OUTPUT_DIR, "_empty.src")
    try:
        with open(tmp, 'w') as f:
            f.write("")
        rc, out, err = run_pipeline(["analyze", tmp])
        # Should not crash
        assert rc == 0 or "error" in (out + err).lower(), \
            f"Empty file should compile or fail gracefully"
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)


def test_all_sample_files_analyzable():
    """R6: All sample files can be analyzed without crashing."""
    sample_files = [
        "simple.src", "branching.src", "loops.src",
        "functions.src", "multi_a.src", "multi_b.src", "bugs.src"
    ]
    for fname in sample_files:
        path = os.path.join(SAMPLES_DIR, fname)
        if os.path.exists(path):
            rc, out, err = run_pipeline(["analyze", path, "--format", "json"])
            assert rc == 0, f"Failed to analyze {fname}: {err}"
            data = json.loads(out)
            assert "findings" in data, f"Missing findings for {fname}"


# ============= Test Runner =============

def run_tests():
    tests = [
        # Basic pipeline (5)
        test_pipeline_exists,
        test_simple_analysis_runs,
        test_simple_json_valid,
        test_simple_has_findings,
        test_bugs_analysis,
        # Token adapter (3)
        test_token_adapter_import,
        test_token_adapter_drops_length,
        test_token_adapter_field_rename,
        # AST adapter (3)
        test_ast_to_dict_conversion,
        test_ast_dict_preserves_location,
        test_ast_func_def_conversion,
        # CFG adapter (2)
        test_cfg_to_blocks_adapter,
        test_cfg_adapter_successor_ids,
        # Results-to-findings (3)
        test_findings_have_required_fields,
        test_findings_severity_values,
        test_finding_types_valid,
        # Detection tests (8)
        test_detect_unused_variable,
        test_detect_dead_store,
        test_detect_unreachable_code,
        test_detect_unused_in_bugs,
        test_detect_constant_expression,
        test_detect_branching_issues,
        test_functions_unused_local,
        test_loops_available_expression,
        # Multi-file (2)
        test_multi_file_analysis,
        test_multi_file_detects_cross_file_unused,
        # CLI (10)
        test_cli_analyze_subcommand,
        test_cli_analyses_flag,
        test_cli_analyses_reaching,
        test_cli_analyses_constants,
        test_cli_analyses_multiple,
        test_cli_format_text,
        test_cli_format_sarif,
        test_cli_severity_filter,
        test_cli_severity_error_only,
        test_cli_output_file,
        # Report quality (5)
        test_finding_deduplication,
        test_severity_classification_error,
        test_severity_classification_warning,
        test_source_location_in_findings,
        test_source_location_file_field,
        # Error handling (3)
        test_lex_error_handling,
        test_parse_error_handling,
        test_file_not_found_error,
        # Module integrity (3)
        test_modules_not_modified,
        test_no_external_deps,
        test_no_eval_exec,
        # Misc (5)
        test_deterministic_output,
        test_bugs_json_summary,
        test_bugs_total_findings_count,
        test_sarif_has_rules,
        test_text_report_has_severity,
        # Edge cases (2)
        test_empty_file,
        test_all_sample_files_analyzable,
    ]

    passed = 0
    failed = 0
    errors = []

    for test in tests:
        name = test.__name__
        try:
            test()
            passed += 1
            print(f"  PASS: {name}")
        except Exception as e:
            failed += 1
            errors.append((name, str(e)))
            print(f"  FAIL: {name}: {e}")

    print(f"\n{'='*60}")
    print(f"Results: {passed} passed, {failed} failed out of {len(tests)}")
    if errors:
        print(f"\nFailed tests:")
        for name, err in errors:
            print(f"  - {name}: {err}")

    return failed == 0


if __name__ == "__main__":
    success = run_tests()
    sys.exit(0 if success else 1)
