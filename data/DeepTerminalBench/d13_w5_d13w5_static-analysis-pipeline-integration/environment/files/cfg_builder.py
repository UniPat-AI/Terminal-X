"""
CFG Builder Module (cfg_builder.py)
Builds Control Flow Graphs from AST for static analysis.

IMPORTANT: This module expects a dict-based AST with format:
  {"kind": str, ...}

Where kind is one of:
  "program", "func_def", "var_decl", "assignment", "if_block",
  "while_block", "return", "call", "binary_expr", "unary_expr",
  "identifier", "number_lit", "string_lit", "bool_lit", "expr_stmt"

And each node has:
  "line": int, "col": int  (source location)
  Plus kind-specific fields (see below)

Output: dict mapping function names to CFGNode objects.
Each CFGNode has:
  .block_id: int
  .stmts: list of dict statements
  .successors: list of CFGNode
  .predecessors: list of CFGNode
  .is_entry: bool
  .is_exit: bool
"""


class CFGError(Exception):
    """CFG construction error."""
    def __init__(self, message, line=None, col=None):
        self.message = message
        self.line = line
        self.col = col
        super().__init__(f"CFGError at {line}:{col}: {message}")

    def position(self):
        return (self.line, self.col)


class CFGNode:
    """A basic block in the control flow graph."""

    _next_id = 0

    def __init__(self, stmts=None, is_entry=False, is_exit=False):
        self.block_id = CFGNode._next_id
        CFGNode._next_id += 1
        self.stmts = stmts or []
        self.successors = []
        self.predecessors = []
        self.is_entry = is_entry
        self.is_exit = is_exit

    def add_successor(self, node):
        if node not in self.successors:
            self.successors.append(node)
        if self not in node.predecessors:
            node.predecessors.append(self)

    def __repr__(self):
        succ_ids = [n.block_id for n in self.successors]
        return f"CFGNode(id={self.block_id}, stmts={len(self.stmts)}, succ={succ_ids})"


def reset_block_ids():
    """Reset global block ID counter (for testing)."""
    CFGNode._next_id = 0


class CFGBuilder:
    """
    Builds a control flow graph from dict-based AST.

    Expected dict-based AST format:
      {"kind": "program", "functions": [...], "statements": [...]}
      {"kind": "func_def", "name": str, "params": [...], "ret_type": str, "body": [...]}
      {"kind": "var_decl", "name": str, "initializer": {...}}
      {"kind": "assignment", "target": str, "value": {...}}
      {"kind": "if_block", "condition": {...}, "then_body": [...], "elif_clauses": [...], "else_body": [...]}
      {"kind": "while_block", "condition": {...}, "body": [...]}
      {"kind": "return", "value": {...}}
      {"kind": "expr_stmt", "expr": {...}}
      {"kind": "call", "name": str, "args": [...]}
      {"kind": "binary_expr", "op": str, "left": {...}, "right": {...}}
      {"kind": "identifier", "name": str}
      {"kind": "number_lit", "value": int}
      {"kind": "bool_lit", "value": bool}
      {"kind": "string_lit", "value": str}
    """

    def __init__(self):
        self.cfgs = {}  # func_name -> (entry_node, exit_node)

    def build(self, ast_dict):
        """
        Build CFGs for all functions in the program.

        Returns: dict mapping function name to (entry_node, exit_node)
        """
        if ast_dict.get("kind") != "program":
            raise CFGError("Expected program node at top level")

        # Build CFG for each function
        for func in ast_dict.get("functions", []):
            if func.get("kind") != "func_def":
                raise CFGError(f"Expected func_def, got {func.get('kind')}")
            name = func["name"]
            entry, exit_node = self._build_function_cfg(func)
            self.cfgs[name] = (entry, exit_node)

        # Build CFG for top-level statements (as "__main__")
        stmts = ast_dict.get("statements", [])
        if stmts:
            entry, exit_node = self._build_block_cfg(stmts)
            self.cfgs["__main__"] = (entry, exit_node)

        return self.cfgs

    def _build_function_cfg(self, func_dict):
        """Build CFG for a single function."""
        entry = CFGNode(is_entry=True)
        exit_node = CFGNode(is_exit=True)

        # Add parameter assignments to entry block
        for param_name, param_type in func_dict.get("params", []):
            entry.stmts.append({
                "kind": "param_decl",
                "name": param_name,
                "param_type": param_type,
                "line": func_dict.get("line"),
                "col": func_dict.get("col"),
            })

        body = func_dict.get("body", [])
        if not body:
            entry.add_successor(exit_node)
            return entry, exit_node

        # Build CFG for function body
        last_nodes = self._build_stmts(body, entry, exit_node)
        for node in last_nodes:
            if not any(s.is_exit for s in node.successors):
                node.add_successor(exit_node)

        return entry, exit_node

    def _build_block_cfg(self, stmts):
        """Build CFG for a block of statements."""
        entry = CFGNode(is_entry=True)
        exit_node = CFGNode(is_exit=True)

        if not stmts:
            entry.add_successor(exit_node)
            return entry, exit_node

        last_nodes = self._build_stmts(stmts, entry, exit_node)
        for node in last_nodes:
            if not any(s.is_exit for s in node.successors):
                node.add_successor(exit_node)

        return entry, exit_node

    def _build_stmts(self, stmts, current_node, exit_node):
        """
        Build CFG nodes for a list of statements.
        Returns list of "tail" nodes (nodes that haven't been connected to a successor yet).
        """
        tails = [current_node]

        for stmt in stmts:
            kind = stmt.get("kind")

            if kind == "if_block":
                new_tails = []
                for tail in tails:
                    if_tails = self._build_if(stmt, tail, exit_node)
                    new_tails.extend(if_tails)
                tails = new_tails

            elif kind == "while_block":
                new_tails = []
                for tail in tails:
                    while_tails = self._build_while(stmt, tail, exit_node)
                    new_tails.extend(while_tails)
                tails = new_tails

            elif kind == "return":
                for tail in tails:
                    # Add return stmt to current block
                    tail.stmts.append(stmt)
                    tail.add_successor(exit_node)
                tails = []  # nothing follows a return

            else:
                # Simple statement - add to current block(s)
                for tail in tails:
                    tail.stmts.append(stmt)

        return tails

    def _build_if(self, if_dict, pred_node, exit_node):
        """Build CFG for if/elif/else. Returns tail nodes."""
        # Condition check node
        cond_node = CFGNode()
        cond_node.stmts.append({
            "kind": "branch_cond",
            "condition": if_dict["condition"],
            "line": if_dict.get("line"),
            "col": if_dict.get("col"),
        })
        pred_node.add_successor(cond_node)

        tails = []

        # Then branch
        then_node = CFGNode()
        cond_node.add_successor(then_node)
        then_tails = self._build_stmts(if_dict.get("then_body", []), then_node, exit_node)
        tails.extend(then_tails)

        # Elif branches
        current_false = cond_node
        for elif_clause in if_dict.get("elif_clauses", []):
            elif_cond, elif_body = elif_clause
            elif_cond_node = CFGNode()
            elif_cond_node.stmts.append({
                "kind": "branch_cond",
                "condition": elif_cond,
                "line": elif_cond.get("line") if isinstance(elif_cond, dict) else None,
                "col": elif_cond.get("col") if isinstance(elif_cond, dict) else None,
            })
            current_false.add_successor(elif_cond_node)

            elif_body_node = CFGNode()
            elif_cond_node.add_successor(elif_body_node)
            elif_tails = self._build_stmts(elif_body, elif_body_node, exit_node)
            tails.extend(elif_tails)

            current_false = elif_cond_node

        # Else branch
        if if_dict.get("else_body"):
            else_node = CFGNode()
            current_false.add_successor(else_node)
            else_tails = self._build_stmts(if_dict["else_body"], else_node, exit_node)
            tails.extend(else_tails)
        else:
            # No else: the false path falls through
            tails.append(current_false)

        return tails

    def _build_while(self, while_dict, pred_node, exit_node):
        """Build CFG for while loop. Returns tail nodes."""
        # Loop header (condition check)
        header = CFGNode()
        header.stmts.append({
            "kind": "branch_cond",
            "condition": while_dict["condition"],
            "line": while_dict.get("line"),
            "col": while_dict.get("col"),
        })
        pred_node.add_successor(header)

        # Loop body
        body_node = CFGNode()
        header.add_successor(body_node)
        body_tails = self._build_stmts(while_dict.get("body", []), body_node, exit_node)

        # Back edge
        for tail in body_tails:
            tail.add_successor(header)

        # Exit from loop (false branch of condition)
        return [header]


def build_cfg(ast_dict):
    """
    Build control flow graphs for all functions in the program AST.

    ast_dict: dict-based AST with {"kind": "program", ...}
    Returns: dict mapping function name to (entry_node, exit_node)
    """
    reset_block_ids()
    builder = CFGBuilder()
    return builder.build(ast_dict)


def collect_all_nodes(entry):
    """Collect all CFGNodes reachable from entry using BFS."""
    visited = set()
    queue = [entry]
    nodes = []
    while queue:
        node = queue.pop(0)
        if node.block_id in visited:
            continue
        visited.add(node.block_id)
        nodes.append(node)
        for succ in node.successors:
            if succ.block_id not in visited:
                queue.append(succ)
    return nodes


def cfg_to_dot(name, entry):
    """Generate DOT representation of a CFG."""
    nodes = collect_all_nodes(entry)
    lines = [f'digraph "{name}" {{']
    for node in nodes:
        label = f"B{node.block_id}"
        if node.is_entry:
            label += " [ENTRY]"
        if node.is_exit:
            label += " [EXIT]"
        label += f"\\n{len(node.stmts)} stmts"
        shape = "box" if node.is_entry or node.is_exit else "ellipse"
        lines.append(f'  n{node.block_id} [label="{label}", shape={shape}];')
        for succ in node.successors:
            lines.append(f'  n{node.block_id} -> n{succ.block_id};')
    lines.append('}')
    return '\n'.join(lines)
