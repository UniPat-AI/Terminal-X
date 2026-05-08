"""
Static Analysis Parser Module (sa_parser.py)
Parses tokens into AST nodes for a simple language.

IMPORTANT: This parser expects tokens as dicts with this format:
  {"t": str, "c": str, "loc": (line, col)}
  - "t" is token type string
  - "c" is content/value string
  - "loc" is a (line, col) tuple

This is a 3-field dict format (no length field).

AST nodes are class-based:
  FuncDef, IfBlock, WhileBlock, Assignment, VarDecl,
  Return, Call, BinaryExpr, UnaryExpr, Identifier, NumberLit,
  StringLit, BoolLit, Block, Program
"""


class SAParseError(Exception):
    """Parser error with position info."""
    def __init__(self, message, line=None, col=None):
        self.message = message
        self.line = line
        self.col = col
        super().__init__(f"SAParseError at {line}:{col}: {message}")

    def position(self):
        return (self.line, self.col)


# ============= AST Node Classes =============

class ASTNode:
    """Base AST node."""
    def __init__(self, line=None, col=None):
        self.line = line
        self.col = col

    def children(self):
        return []


class Program(ASTNode):
    """Top-level program: list of functions and statements."""
    def __init__(self, functions, statements, line=None, col=None):
        super().__init__(line, col)
        self.functions = functions  # list of FuncDef
        self.statements = statements  # list of statements

    def children(self):
        return self.functions + self.statements


class FuncDef(ASTNode):
    """Function definition: fn name(params) -> ret_type { body }"""
    def __init__(self, name, params, ret_type, body, line=None, col=None):
        super().__init__(line, col)
        self.name = name  # str
        self.params = params  # list of (name, type_str)
        self.ret_type = ret_type  # str or None
        self.body = body  # list of statements

    def children(self):
        return self.body


class VarDecl(ASTNode):
    """Variable declaration: let x = expr;"""
    def __init__(self, name, initializer, line=None, col=None):
        super().__init__(line, col)
        self.name = name
        self.initializer = initializer  # expression node

    def children(self):
        return [self.initializer] if self.initializer else []


class Assignment(ASTNode):
    """Assignment: x = expr;"""
    def __init__(self, target, value, line=None, col=None):
        super().__init__(line, col)
        self.target = target  # str (variable name)
        self.value = value  # expression node

    def children(self):
        return [self.value]


class IfBlock(ASTNode):
    """If statement: if cond { body } elif cond { body } else { body }"""
    def __init__(self, condition, then_body, elif_clauses, else_body, line=None, col=None):
        super().__init__(line, col)
        self.condition = condition  # expression
        self.then_body = then_body  # list of statements
        self.elif_clauses = elif_clauses or []  # list of (cond, body)
        self.else_body = else_body  # list of statements or None

    def children(self):
        kids = [self.condition] + self.then_body
        for cond, body in self.elif_clauses:
            kids.append(cond)
            kids.extend(body)
        if self.else_body:
            kids.extend(self.else_body)
        return kids


class WhileBlock(ASTNode):
    """While loop: while cond { body }"""
    def __init__(self, condition, body, line=None, col=None):
        super().__init__(line, col)
        self.condition = condition
        self.body = body

    def children(self):
        return [self.condition] + self.body


class Return(ASTNode):
    """Return statement: return expr;"""
    def __init__(self, value, line=None, col=None):
        super().__init__(line, col)
        self.value = value  # expression or None

    def children(self):
        return [self.value] if self.value else []


class Call(ASTNode):
    """Function call: name(args)"""
    def __init__(self, name, args, line=None, col=None):
        super().__init__(line, col)
        self.name = name
        self.args = args  # list of expressions

    def children(self):
        return self.args


class BinaryExpr(ASTNode):
    """Binary expression: left op right"""
    def __init__(self, op, left, right, line=None, col=None):
        super().__init__(line, col)
        self.op = op
        self.left = left
        self.right = right

    def children(self):
        return [self.left, self.right]


class UnaryExpr(ASTNode):
    """Unary expression: op operand"""
    def __init__(self, op, operand, line=None, col=None):
        super().__init__(line, col)
        self.op = op
        self.operand = operand

    def children(self):
        return [self.operand]


class Identifier(ASTNode):
    """Variable reference."""
    def __init__(self, name, line=None, col=None):
        super().__init__(line, col)
        self.name = name

    def children(self):
        return []


class NumberLit(ASTNode):
    """Integer literal."""
    def __init__(self, value, line=None, col=None):
        super().__init__(line, col)
        self.value = value  # int

    def children(self):
        return []


class StringLit(ASTNode):
    """String literal."""
    def __init__(self, value, line=None, col=None):
        super().__init__(line, col)
        self.value = value

    def children(self):
        return []


class BoolLit(ASTNode):
    """Boolean literal."""
    def __init__(self, value, line=None, col=None):
        super().__init__(line, col)
        self.value = value  # True or False

    def children(self):
        return []


class ExprStmt(ASTNode):
    """Expression used as statement (e.g., function call)."""
    def __init__(self, expr, line=None, col=None):
        super().__init__(line, col)
        self.expr = expr

    def children(self):
        return [self.expr]


# ============= Parser =============

class Parser:
    """
    Recursive descent parser for the simple analysis language.

    Expects tokens as dicts: {"t": str, "c": str, "loc": (line, col)}
    """

    def __init__(self, tokens):
        self.tokens = tokens
        self.pos = 0

    def _peek(self):
        if self.pos < len(self.tokens):
            return self.tokens[self.pos]
        return {"t": "EOF", "c": "", "loc": (0, 0)}

    def _advance(self):
        tok = self._peek()
        self.pos += 1
        return tok

    def _expect(self, toktype):
        tok = self._peek()
        if tok["t"] != toktype:
            line, col = tok["loc"]
            raise SAParseError(
                f"Expected {toktype}, got {tok['t']}('{tok['c']}')",
                line, col
            )
        return self._advance()

    def _match(self, toktype):
        if self._peek()["t"] == toktype:
            return self._advance()
        return None

    def _loc(self):
        tok = self._peek()
        return tok["loc"]

    def parse(self):
        """Parse a complete program."""
        functions = []
        statements = []
        line, col = self._loc()

        while self._peek()["t"] != "EOF":
            if self._peek()["t"] == "FN":
                functions.append(self._parse_funcdef())
            else:
                statements.append(self._parse_statement())

        return Program(functions, statements, line, col)

    def _parse_funcdef(self):
        """Parse: fn name(params) -> ret_type { body }"""
        line, col = self._loc()
        self._expect("FN")
        name_tok = self._expect("IDENT")
        name = name_tok["c"]

        self._expect("LPAREN")
        params = []
        if self._peek()["t"] != "RPAREN":
            params.append(self._parse_param())
            while self._match("COMMA"):
                params.append(self._parse_param())
        self._expect("RPAREN")

        ret_type = None
        if self._match("ARROW"):
            ret_tok = self._expect("IDENT") if self._peek()["t"] == "IDENT" else self._advance()
            ret_type = ret_tok["c"]

        self._expect("LBRACE")
        body = []
        while self._peek()["t"] != "RBRACE" and self._peek()["t"] != "EOF":
            body.append(self._parse_statement())
        self._expect("RBRACE")

        return FuncDef(name, params, ret_type, body, line, col)

    def _parse_param(self):
        """Parse parameter: name: type"""
        name_tok = self._expect("IDENT")
        self._expect("COLON")
        type_tok = self._advance()
        return (name_tok["c"], type_tok["c"])

    def _parse_statement(self):
        """Parse a single statement."""
        tok = self._peek()

        if tok["t"] == "LET":
            return self._parse_vardecl()
        elif tok["t"] == "IF":
            return self._parse_if()
        elif tok["t"] == "WHILE":
            return self._parse_while()
        elif tok["t"] == "RETURN":
            return self._parse_return()
        elif tok["t"] == "PRINT":
            return self._parse_print_stmt()
        elif tok["t"] == "IDENT":
            # Could be assignment or expression statement
            return self._parse_assign_or_expr()
        else:
            # Expression statement
            line, col = self._loc()
            expr = self._parse_expr()
            self._match("SEMICOLON")
            return ExprStmt(expr, line, col)

    def _parse_vardecl(self):
        """Parse: let name = expr;"""
        line, col = self._loc()
        self._expect("LET")
        name_tok = self._expect("IDENT")
        self._expect("ASSIGN")
        init = self._parse_expr()
        self._expect("SEMICOLON")
        return VarDecl(name_tok["c"], init, line, col)

    def _parse_assign_or_expr(self):
        """Parse assignment (x = expr;) or expression statement."""
        line, col = self._loc()
        name_tok = self._advance()  # IDENT

        if self._peek()["t"] == "ASSIGN":
            self._advance()  # consume =
            value = self._parse_expr()
            self._expect("SEMICOLON")
            return Assignment(name_tok["c"], value, line, col)
        elif self._peek()["t"] == "LPAREN":
            # Function call
            self._advance()  # consume (
            args = []
            if self._peek()["t"] != "RPAREN":
                args.append(self._parse_expr())
                while self._match("COMMA"):
                    args.append(self._parse_expr())
            self._expect("RPAREN")
            self._expect("SEMICOLON")
            return ExprStmt(Call(name_tok["c"], args, line, col), line, col)
        else:
            # Bare identifier expression (shouldn't happen often)
            self._expect("SEMICOLON")
            return ExprStmt(Identifier(name_tok["c"], line, col), line, col)

    def _parse_if(self):
        """Parse: if cond { body } elif cond { body } else { body }"""
        line, col = self._loc()
        self._expect("IF")
        condition = self._parse_expr()
        self._expect("LBRACE")
        then_body = []
        while self._peek()["t"] != "RBRACE" and self._peek()["t"] != "EOF":
            then_body.append(self._parse_statement())
        self._expect("RBRACE")

        elif_clauses = []
        while self._peek()["t"] == "ELIF":
            self._advance()
            econd = self._parse_expr()
            self._expect("LBRACE")
            ebody = []
            while self._peek()["t"] != "RBRACE" and self._peek()["t"] != "EOF":
                ebody.append(self._parse_statement())
            self._expect("RBRACE")
            elif_clauses.append((econd, ebody))

        else_body = None
        if self._peek()["t"] == "ELSE":
            self._advance()
            self._expect("LBRACE")
            else_body = []
            while self._peek()["t"] != "RBRACE" and self._peek()["t"] != "EOF":
                else_body.append(self._parse_statement())
            self._expect("RBRACE")

        return IfBlock(condition, then_body, elif_clauses, else_body, line, col)

    def _parse_while(self):
        """Parse: while cond { body }"""
        line, col = self._loc()
        self._expect("WHILE")
        condition = self._parse_expr()
        self._expect("LBRACE")
        body = []
        while self._peek()["t"] != "RBRACE" and self._peek()["t"] != "EOF":
            body.append(self._parse_statement())
        self._expect("RBRACE")
        return WhileBlock(condition, body, line, col)

    def _parse_return(self):
        """Parse: return expr;"""
        line, col = self._loc()
        self._expect("RETURN")
        value = None
        if self._peek()["t"] != "SEMICOLON":
            value = self._parse_expr()
        self._expect("SEMICOLON")
        return Return(value, line, col)

    def _parse_print_stmt(self):
        """Parse: print(expr);"""
        line, col = self._loc()
        self._expect("PRINT")
        self._expect("LPAREN")
        arg = self._parse_expr()
        self._expect("RPAREN")
        self._expect("SEMICOLON")
        return ExprStmt(Call("print", [arg], line, col), line, col)

    # ============= Expression Parsing (precedence climbing) =============

    def _parse_expr(self):
        return self._parse_or()

    def _parse_or(self):
        left = self._parse_and()
        while self._peek()["t"] in ("OR",):
            line, col = self._loc()
            op_tok = self._advance()
            right = self._parse_and()
            left = BinaryExpr(op_tok["c"], left, right, line, col)
        return left

    def _parse_and(self):
        left = self._parse_equality()
        while self._peek()["t"] in ("AND",):
            line, col = self._loc()
            op_tok = self._advance()
            right = self._parse_equality()
            left = BinaryExpr(op_tok["c"], left, right, line, col)
        return left

    def _parse_equality(self):
        left = self._parse_comparison()
        while self._peek()["t"] in ("EQ", "NE"):
            line, col = self._loc()
            op_tok = self._advance()
            right = self._parse_comparison()
            left = BinaryExpr(op_tok["c"], left, right, line, col)
        return left

    def _parse_comparison(self):
        left = self._parse_additive()
        while self._peek()["t"] in ("LT", "GT", "LE", "GE"):
            line, col = self._loc()
            op_tok = self._advance()
            right = self._parse_additive()
            left = BinaryExpr(op_tok["c"], left, right, line, col)
        return left

    def _parse_additive(self):
        left = self._parse_multiplicative()
        while self._peek()["t"] in ("PLUS", "MINUS"):
            line, col = self._loc()
            op_tok = self._advance()
            right = self._parse_multiplicative()
            left = BinaryExpr(op_tok["c"], left, right, line, col)
        return left

    def _parse_multiplicative(self):
        left = self._parse_unary()
        while self._peek()["t"] in ("STAR", "SLASH", "PERCENT"):
            line, col = self._loc()
            op_tok = self._advance()
            right = self._parse_unary()
            left = BinaryExpr(op_tok["c"], left, right, line, col)
        return left

    def _parse_unary(self):
        if self._peek()["t"] in ("MINUS", "NOT"):
            line, col = self._loc()
            op_tok = self._advance()
            operand = self._parse_unary()
            return UnaryExpr(op_tok["c"], operand, line, col)
        return self._parse_primary()

    def _parse_primary(self):
        tok = self._peek()
        line, col = tok["loc"]

        if tok["t"] == "NUMBER":
            self._advance()
            return NumberLit(int(tok["c"]), line, col)

        elif tok["t"] == "STRING":
            self._advance()
            # Strip quotes
            return StringLit(tok["c"][1:-1], line, col)

        elif tok["t"] == "TRUE":
            self._advance()
            return BoolLit(True, line, col)

        elif tok["t"] == "FALSE":
            self._advance()
            return BoolLit(False, line, col)

        elif tok["t"] == "IDENT":
            self._advance()
            # Check for function call
            if self._peek()["t"] == "LPAREN":
                self._advance()
                args = []
                if self._peek()["t"] != "RPAREN":
                    args.append(self._parse_expr())
                    while self._match("COMMA"):
                        args.append(self._parse_expr())
                self._expect("RPAREN")
                return Call(tok["c"], args, line, col)
            return Identifier(tok["c"], line, col)

        elif tok["t"] == "LPAREN":
            self._advance()
            expr = self._parse_expr()
            self._expect("RPAREN")
            return expr

        elif tok["t"] == "PRINT":
            self._advance()
            self._expect("LPAREN")
            arg = self._parse_expr()
            self._expect("RPAREN")
            return Call("print", [arg], line, col)

        else:
            raise SAParseError(f"Unexpected token {tok['t']}('{tok['c']}')", line, col)


def parse_tokens(tokens):
    """
    Parse a list of token dicts into an AST Program node.

    tokens: list of {"t": str, "c": str, "loc": (line, col)}
    Returns: Program AST node (class-based)
    """
    parser = Parser(tokens)
    return parser.parse()


def ast_to_string(node, indent=0):
    """Pretty-print an AST node."""
    prefix = "  " * indent
    name = type(node).__name__
    parts = [f"{prefix}{name}"]

    if isinstance(node, Program):
        for f in node.functions:
            parts.append(ast_to_string(f, indent + 1))
        for s in node.statements:
            parts.append(ast_to_string(s, indent + 1))
    elif isinstance(node, FuncDef):
        parts[0] += f" {node.name}({', '.join(n+':'+t for n,t in node.params)}) -> {node.ret_type}"
        for s in node.body:
            parts.append(ast_to_string(s, indent + 1))
    elif isinstance(node, VarDecl):
        parts[0] += f" {node.name}"
        if node.initializer:
            parts.append(ast_to_string(node.initializer, indent + 1))
    elif isinstance(node, Assignment):
        parts[0] += f" {node.target}"
        parts.append(ast_to_string(node.value, indent + 1))
    elif isinstance(node, IfBlock):
        parts.append(f"{prefix}  condition:")
        parts.append(ast_to_string(node.condition, indent + 2))
        parts.append(f"{prefix}  then:")
        for s in node.then_body:
            parts.append(ast_to_string(s, indent + 2))
        if node.else_body:
            parts.append(f"{prefix}  else:")
            for s in node.else_body:
                parts.append(ast_to_string(s, indent + 2))
    elif isinstance(node, WhileBlock):
        parts.append(ast_to_string(node.condition, indent + 1))
        for s in node.body:
            parts.append(ast_to_string(s, indent + 1))
    elif isinstance(node, Return):
        if node.value:
            parts.append(ast_to_string(node.value, indent + 1))
    elif isinstance(node, Call):
        parts[0] += f" {node.name}"
        for a in node.args:
            parts.append(ast_to_string(a, indent + 1))
    elif isinstance(node, BinaryExpr):
        parts[0] += f" {node.op}"
        parts.append(ast_to_string(node.left, indent + 1))
        parts.append(ast_to_string(node.right, indent + 1))
    elif isinstance(node, UnaryExpr):
        parts[0] += f" {node.op}"
        parts.append(ast_to_string(node.operand, indent + 1))
    elif isinstance(node, Identifier):
        parts[0] += f" {node.name}"
    elif isinstance(node, NumberLit):
        parts[0] += f" {node.value}"
    elif isinstance(node, StringLit):
        parts[0] += f" {node.value!r}"
    elif isinstance(node, BoolLit):
        parts[0] += f" {node.value}"
    elif isinstance(node, ExprStmt):
        parts.append(ast_to_string(node.expr, indent + 1))

    return '\n'.join(parts)
