"""
Analyzer Module (analyzer.py)
Runs dataflow analyses on control flow graphs.

IMPORTANT: This module expects CFG as a list of dicts:
  [
    {
      "block_id": int,
      "stmts": [stmt_dict, ...],
      "succ": [int, ...],     # successor block IDs
      "pred": [int, ...],     # predecessor block IDs
    },
    ...
  ]

Available analyses:
  - reaching_definitions: Which definitions reach each point
  - live_variables: Which variables are live at each point
  - available_expressions: Which expressions are available at each point
  - constant_propagation: Which variables have known constant values

Output: AnalysisResult namedtuple:
  AnalysisResult(analysis_name, block_results)
  where block_results is dict: block_id -> {
    "in_set": set or dict,
    "out_set": set or dict,
    "gen": set or dict,
    "kill": set or dict,
  }
"""

from collections import namedtuple

AnalysisResult = namedtuple('AnalysisResult', ['analysis_name', 'block_results'])


class AnalysisError(Exception):
    """Analysis error."""
    def __init__(self, message, analysis_name=None):
        self.message = message
        self.analysis_name = analysis_name
        super().__init__(f"AnalysisError [{analysis_name}]: {message}")


def _extract_vars_from_expr(expr):
    """Extract variable names referenced in an expression dict."""
    if not isinstance(expr, dict):
        return set()
    kind = expr.get("kind", "")
    result = set()

    if kind == "identifier":
        result.add(expr["name"])
    elif kind == "binary_expr":
        result |= _extract_vars_from_expr(expr.get("left"))
        result |= _extract_vars_from_expr(expr.get("right"))
    elif kind == "unary_expr":
        result |= _extract_vars_from_expr(expr.get("operand"))
    elif kind == "call":
        for arg in expr.get("args", []):
            result |= _extract_vars_from_expr(arg)

    return result


def _extract_expr_key(expr):
    """Create a hashable key for an expression (for available expressions analysis)."""
    if not isinstance(expr, dict):
        return None
    kind = expr.get("kind", "")
    if kind == "binary_expr":
        left = _extract_expr_key(expr.get("left"))
        right = _extract_expr_key(expr.get("right"))
        return (expr.get("op"), left, right)
    elif kind == "identifier":
        return ("var", expr["name"])
    elif kind == "number_lit":
        return ("num", expr["value"])
    elif kind == "bool_lit":
        return ("bool", expr["value"])
    elif kind == "string_lit":
        return ("str", expr["value"])
    elif kind == "call":
        args = tuple(_extract_expr_key(a) for a in expr.get("args", []))
        return ("call", expr.get("name"), args)
    elif kind == "unary_expr":
        operand = _extract_expr_key(expr.get("operand"))
        return ("unary", expr.get("op"), operand)
    return None


def _get_defined_var(stmt):
    """Get the variable defined by a statement, if any."""
    kind = stmt.get("kind", "")
    if kind == "var_decl":
        return stmt.get("name")
    elif kind == "assignment":
        return stmt.get("target")
    elif kind == "param_decl":
        return stmt.get("name")
    return None


def _get_used_vars(stmt):
    """Get variables used (read) by a statement."""
    kind = stmt.get("kind", "")
    used = set()

    if kind == "var_decl":
        used |= _extract_vars_from_expr(stmt.get("initializer"))
    elif kind == "assignment":
        used |= _extract_vars_from_expr(stmt.get("value"))
    elif kind == "return":
        used |= _extract_vars_from_expr(stmt.get("value"))
    elif kind == "expr_stmt":
        used |= _extract_vars_from_expr(stmt.get("expr"))
    elif kind == "branch_cond":
        used |= _extract_vars_from_expr(stmt.get("condition"))
    elif kind == "call":
        for arg in stmt.get("args", []):
            used |= _extract_vars_from_expr(arg)

    return used


# ============= Reaching Definitions =============

def reaching_definitions(cfg_blocks):
    """
    Compute reaching definitions for each block.

    A definition (var, block_id, stmt_idx) reaches a point if there
    is a path from the definition to that point without the variable
    being redefined.

    Returns: AnalysisResult
    """
    block_map = {b["block_id"]: b for b in cfg_blocks}

    # Compute gen and kill for each block
    gen = {}  # block_id -> set of (var, block_id, stmt_idx)
    kill = {}  # block_id -> set of (var, block_id, stmt_idx)

    # First pass: collect all definitions
    all_defs = {}  # var -> set of (var, block_id, stmt_idx)
    for block in cfg_blocks:
        bid = block["block_id"]
        for i, stmt in enumerate(block["stmts"]):
            var = _get_defined_var(stmt)
            if var:
                defn = (var, bid, i)
                if var not in all_defs:
                    all_defs[var] = set()
                all_defs[var].add(defn)

    # Compute gen/kill per block
    for block in cfg_blocks:
        bid = block["block_id"]
        gen[bid] = set()
        kill[bid] = set()

        # Process statements in order
        local_defs = {}  # var -> latest (var, bid, idx) in this block
        for i, stmt in enumerate(block["stmts"]):
            var = _get_defined_var(stmt)
            if var:
                defn = (var, bid, i)
                local_defs[var] = defn
                # Kill all other defs of this var
                for d in all_defs.get(var, set()):
                    if d != defn:
                        kill[bid].add(d)

        # Gen = last definition of each variable in the block
        gen[bid] = set(local_defs.values())

    # Fixed-point iteration (forward analysis)
    in_sets = {b["block_id"]: set() for b in cfg_blocks}
    out_sets = {b["block_id"]: set() for b in cfg_blocks}

    changed = True
    iterations = 0
    max_iter = 100

    while changed and iterations < max_iter:
        changed = False
        iterations += 1
        for block in cfg_blocks:
            bid = block["block_id"]
            # IN = union of OUT of predecessors
            new_in = set()
            for pred_id in block["pred"]:
                new_in |= out_sets[pred_id]

            # OUT = gen U (IN - kill)
            new_out = gen[bid] | (new_in - kill[bid])

            if new_in != in_sets[bid] or new_out != out_sets[bid]:
                changed = True
                in_sets[bid] = new_in
                out_sets[bid] = new_out

    # Build result
    block_results = {}
    for block in cfg_blocks:
        bid = block["block_id"]
        block_results[bid] = {
            "in_set": in_sets[bid],
            "out_set": out_sets[bid],
            "gen": gen[bid],
            "kill": kill[bid],
        }

    return AnalysisResult("reaching_definitions", block_results)


# ============= Live Variables =============

def live_variables(cfg_blocks):
    """
    Compute live variables for each block.

    A variable is live at a point if it may be used before being redefined.
    This is a backward analysis.

    Returns: AnalysisResult
    """
    block_map = {b["block_id"]: b for b in cfg_blocks}

    # Compute use and def for each block
    use_sets = {}   # block_id -> set of vars used before def in block
    def_sets = {}   # block_id -> set of vars defined in block

    for block in cfg_blocks:
        bid = block["block_id"]
        use_b = set()
        def_b = set()

        for stmt in block["stmts"]:
            # Variables used that haven't been defined yet in this block
            used = _get_used_vars(stmt)
            use_b |= (used - def_b)

            # Variable defined
            defined = _get_defined_var(stmt)
            if defined:
                def_b.add(defined)

        use_sets[bid] = use_b
        def_sets[bid] = def_b

    # Fixed-point iteration (backward analysis)
    in_sets = {b["block_id"]: set() for b in cfg_blocks}
    out_sets = {b["block_id"]: set() for b in cfg_blocks}

    changed = True
    iterations = 0
    max_iter = 100

    while changed and iterations < max_iter:
        changed = False
        iterations += 1
        # Process in reverse order for backward analysis
        for block in reversed(cfg_blocks):
            bid = block["block_id"]

            # OUT = union of IN of successors
            new_out = set()
            for succ_id in block["succ"]:
                new_out |= in_sets[succ_id]

            # IN = use U (OUT - def)
            new_in = use_sets[bid] | (new_out - def_sets[bid])

            if new_in != in_sets[bid] or new_out != out_sets[bid]:
                changed = True
                in_sets[bid] = new_in
                out_sets[bid] = new_out

    block_results = {}
    for block in cfg_blocks:
        bid = block["block_id"]
        block_results[bid] = {
            "in_set": in_sets[bid],
            "out_set": out_sets[bid],
            "gen": use_sets[bid],
            "kill": def_sets[bid],
        }

    return AnalysisResult("live_variables", block_results)


# ============= Available Expressions =============

def available_expressions(cfg_blocks):
    """
    Compute available expressions at each block.

    An expression is available at a point if it has been computed on every
    path to that point and none of its operands have been redefined.

    Returns: AnalysisResult
    """
    block_map = {b["block_id"]: b for b in cfg_blocks}

    # Collect all expressions in the program
    all_exprs = set()
    expr_vars = {}  # expr_key -> set of vars used

    for block in cfg_blocks:
        for stmt in block["stmts"]:
            kind = stmt.get("kind", "")
            if kind == "var_decl" and stmt.get("initializer"):
                ek = _extract_expr_key(stmt["initializer"])
                if ek and ek[0] in ("binary_expr", "+", "-", "*", "/", "%", "==", "!=", "<", ">", "<=", ">="):
                    pass  # only track binary expressions
                if ek:
                    all_exprs.add(ek)
                    expr_vars[ek] = _extract_vars_from_expr(stmt["initializer"])
            elif kind == "assignment" and stmt.get("value"):
                ek = _extract_expr_key(stmt["value"])
                if ek:
                    all_exprs.add(ek)
                    expr_vars[ek] = _extract_vars_from_expr(stmt["value"])

    # Compute e_gen and e_kill for each block
    gen_sets = {}
    kill_sets = {}

    for block in cfg_blocks:
        bid = block["block_id"]
        e_gen = set()
        e_kill = set()

        for stmt in block["stmts"]:
            defined = _get_defined_var(stmt)
            if defined:
                # Kill all expressions using this variable
                for ek, evars in expr_vars.items():
                    if defined in evars:
                        e_kill.add(ek)
                        e_gen.discard(ek)

            # Generate new expressions
            kind = stmt.get("kind", "")
            expr_node = None
            if kind == "var_decl":
                expr_node = stmt.get("initializer")
            elif kind == "assignment":
                expr_node = stmt.get("value")

            if expr_node:
                ek = _extract_expr_key(expr_node)
                if ek and ek in all_exprs:
                    e_gen.add(ek)

        gen_sets[bid] = e_gen
        kill_sets[bid] = e_kill

    # Fixed-point iteration (forward, intersection)
    # Initialize all blocks to all_exprs (except entry)
    in_sets = {}
    out_sets = {}

    entry_blocks = [b["block_id"] for b in cfg_blocks if len(b["pred"]) == 0]

    for block in cfg_blocks:
        bid = block["block_id"]
        if bid in entry_blocks:
            in_sets[bid] = set()
            out_sets[bid] = gen_sets[bid] - kill_sets[bid]
        else:
            in_sets[bid] = set(all_exprs)
            out_sets[bid] = set(all_exprs)

    changed = True
    iterations = 0
    max_iter = 100

    while changed and iterations < max_iter:
        changed = False
        iterations += 1
        for block in cfg_blocks:
            bid = block["block_id"]
            if bid in entry_blocks:
                continue

            # IN = intersection of OUT of predecessors
            preds = block["pred"]
            if preds:
                new_in = set(out_sets[preds[0]])
                for pred_id in preds[1:]:
                    new_in &= out_sets[pred_id]
            else:
                new_in = set()

            # OUT = gen U (IN - kill)
            new_out = gen_sets[bid] | (new_in - kill_sets[bid])

            if new_in != in_sets[bid] or new_out != out_sets[bid]:
                changed = True
                in_sets[bid] = new_in
                out_sets[bid] = new_out

    block_results = {}
    for block in cfg_blocks:
        bid = block["block_id"]
        block_results[bid] = {
            "in_set": in_sets[bid],
            "out_set": out_sets[bid],
            "gen": gen_sets[bid],
            "kill": kill_sets[bid],
        }

    return AnalysisResult("available_expressions", block_results)


# ============= Constant Propagation =============

def constant_propagation(cfg_blocks):
    """
    Compute constant propagation for each block.

    Determines which variables hold known constant values at each program point.
    Uses a lattice: TOP (unknown) -> constant -> BOTTOM (conflicting).

    Returns: AnalysisResult with block_results where in_set/out_set are
    dicts mapping variable name to value (int/bool/str) or None (non-constant).
    """
    TOP = "TOP"
    BOTTOM = "BOTTOM"

    block_map = {b["block_id"]: b for b in cfg_blocks}

    def meet(val1, val2):
        """Meet operation for constant propagation lattice."""
        if val1 == TOP:
            return val2
        if val2 == TOP:
            return val1
        if val1 == val2:
            return val1
        return BOTTOM

    def eval_const_expr(expr, constants):
        """Try to evaluate an expression to a constant."""
        if not isinstance(expr, dict):
            return BOTTOM
        kind = expr.get("kind", "")

        if kind == "number_lit":
            return expr["value"]
        elif kind == "bool_lit":
            return expr["value"]
        elif kind == "string_lit":
            return expr["value"]
        elif kind == "identifier":
            name = expr["name"]
            return constants.get(name, BOTTOM)
        elif kind == "binary_expr":
            left = eval_const_expr(expr.get("left"), constants)
            right = eval_const_expr(expr.get("right"), constants)
            if left == BOTTOM or left == TOP or right == BOTTOM or right == TOP:
                return BOTTOM
            op = expr.get("op")
            try:
                if op == '+':
                    return left + right
                elif op == '-':
                    return left - right
                elif op == '*':
                    return left * right
                elif op == '/':
                    if right == 0:
                        return BOTTOM
                    return left // right
                elif op == '%':
                    if right == 0:
                        return BOTTOM
                    return left % right
                elif op == '==':
                    return left == right
                elif op == '!=':
                    return left != right
                elif op == '<':
                    return left < right
                elif op == '>':
                    return left > right
                elif op == '<=':
                    return left <= right
                elif op == '>=':
                    return left >= right
            except (TypeError, ZeroDivisionError):
                return BOTTOM
            return BOTTOM
        elif kind == "unary_expr":
            operand = eval_const_expr(expr.get("operand"), constants)
            if operand == BOTTOM or operand == TOP:
                return BOTTOM
            op = expr.get("op")
            if op == '-':
                return -operand
            elif op == '!':
                return not operand
            return BOTTOM

        return BOTTOM

    # Initialize
    in_sets = {b["block_id"]: {} for b in cfg_blocks}
    out_sets = {b["block_id"]: {} for b in cfg_blocks}

    # All vars
    all_vars = set()
    for block in cfg_blocks:
        for stmt in block["stmts"]:
            v = _get_defined_var(stmt)
            if v:
                all_vars.add(v)
            all_vars |= _get_used_vars(stmt)

    # Initialize all to TOP
    for block in cfg_blocks:
        bid = block["block_id"]
        in_sets[bid] = {v: TOP for v in all_vars}
        out_sets[bid] = {v: TOP for v in all_vars}

    changed = True
    iterations = 0
    max_iter = 100

    while changed and iterations < max_iter:
        changed = False
        iterations += 1

        for block in cfg_blocks:
            bid = block["block_id"]

            # IN = meet of OUT of predecessors
            preds = block["pred"]
            if preds:
                new_in = dict(out_sets[preds[0]])
                for pred_id in preds[1:]:
                    pred_out = out_sets[pred_id]
                    for v in all_vars:
                        new_in[v] = meet(new_in.get(v, TOP), pred_out.get(v, TOP))
            else:
                new_in = {v: TOP for v in all_vars}

            # Transfer function: simulate statements
            current = dict(new_in)
            for stmt in block["stmts"]:
                kind = stmt.get("kind", "")
                if kind == "var_decl":
                    name = stmt["name"]
                    init = stmt.get("initializer")
                    if init:
                        current[name] = eval_const_expr(init, current)
                    else:
                        current[name] = BOTTOM
                elif kind == "assignment":
                    target = stmt["target"]
                    value = stmt.get("value")
                    current[target] = eval_const_expr(value, current)
                elif kind == "param_decl":
                    current[stmt["name"]] = BOTTOM  # params are unknown

            new_out = current

            if new_in != in_sets[bid] or new_out != out_sets[bid]:
                changed = True
                in_sets[bid] = new_in
                out_sets[bid] = new_out

    # Convert TOP/BOTTOM to None for reporting
    block_results = {}
    for block in cfg_blocks:
        bid = block["block_id"]
        clean_in = {}
        clean_out = {}
        for v in all_vars:
            val_in = in_sets[bid].get(v, TOP)
            val_out = out_sets[bid].get(v, TOP)
            clean_in[v] = val_in if val_in not in (TOP, BOTTOM) else None
            clean_out[v] = val_out if val_out not in (TOP, BOTTOM) else None
        block_results[bid] = {
            "in_set": clean_in,
            "out_set": clean_out,
        }

    return AnalysisResult("constant_propagation", block_results)


# ============= Analysis Runner =============

ANALYSES = {
    "reaching": reaching_definitions,
    "liveness": live_variables,
    "available": available_expressions,
    "constants": constant_propagation,
}


def run_analysis(cfg_blocks, analysis_name):
    """
    Run a single analysis on CFG blocks.

    cfg_blocks: list of {"block_id", "stmts", "succ", "pred"} dicts
    analysis_name: one of "reaching", "liveness", "available", "constants"

    Returns: AnalysisResult namedtuple
    """
    if analysis_name not in ANALYSES:
        raise AnalysisError(f"Unknown analysis: {analysis_name}", analysis_name)

    try:
        return ANALYSES[analysis_name](cfg_blocks)
    except AnalysisError:
        raise
    except Exception as e:
        raise AnalysisError(str(e), analysis_name) from e


def run_all_analyses(cfg_blocks):
    """Run all available analyses. Returns list of AnalysisResult."""
    results = []
    for name in ANALYSES:
        results.append(run_analysis(cfg_blocks, name))
    return results
