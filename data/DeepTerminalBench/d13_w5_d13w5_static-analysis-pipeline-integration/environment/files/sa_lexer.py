"""
Static Analysis Lexer Module (sa_lexer.py)
Tokenizes source code for a simple language with:
  let x = 5;
  fn foo(x: int) -> int { ... }
  if cond { ... } else { ... }
  while cond { ... }
  return expr;
  print(expr);

Output: list of SATok namedtuples with 5 fields:
  SATok(toktype, content, line_num, col_num, length)
"""

import re
from collections import namedtuple

# Token output format: 5 fields
SATok = namedtuple('SATok', ['toktype', 'content', 'line_num', 'col_num', 'length'])


class SALexError(Exception):
    """Lexer error with position info."""
    def __init__(self, message, line=None, col=None):
        self.message = message
        self.line = line
        self.col = col
        super().__init__(f"SALexError at {line}:{col}: {message}")

    def position(self):
        return (self.line, self.col)


# Keyword set
KEYWORDS = {
    'let', 'fn', 'if', 'else', 'elif', 'while', 'return', 'true', 'false',
    'int', 'bool', 'str', 'void', 'print', 'and', 'or', 'not',
}

# Token specification as (name, pattern) pairs
TOKEN_SPEC = [
    ('COMMENT',     r'//[^\n]*'),
    ('NEWLINE',     r'\n'),
    ('WHITESPACE',  r'[ \t\r]+'),
    ('ARROW',       r'->'),
    ('LE',          r'<='),
    ('GE',          r'>='),
    ('EQ',          r'=='),
    ('NE',          r'!='),
    ('AND',         r'&&'),
    ('OR',          r'\|\|'),
    ('ASSIGN',      r'='),
    ('PLUS',        r'\+'),
    ('MINUS',       r'-'),
    ('STAR',        r'\*'),
    ('SLASH',       r'/'),
    ('PERCENT',     r'%'),
    ('LT',          r'<'),
    ('GT',          r'>'),
    ('NOT',         r'!'),
    ('LPAREN',      r'\('),
    ('RPAREN',      r'\)'),
    ('LBRACE',      r'\{'),
    ('RBRACE',      r'\}'),
    ('LBRACKET',    r'\['),
    ('RBRACKET',    r'\]'),
    ('SEMICOLON',   r';'),
    ('COLON',       r':'),
    ('COMMA',       r','),
    ('STRING',      r'"(?:[^"\\]|\\.)*"'),
    ('NUMBER',      r'\d+'),
    ('IDENT',       r'[a-zA-Z_][a-zA-Z0-9_]*'),
]

_master_pattern = '|'.join(f'(?P<{name}>{pat})' for name, pat in TOKEN_SPEC)
_master_regex = re.compile(_master_pattern)


def tokenize(source):
    """
    Tokenize source code string.

    Returns: list of SATok(toktype, content, line_num, col_num, length)

    Raises SALexError on invalid characters.
    """
    tokens = []
    line_num = 1
    line_start = 0

    for match in _master_regex.finditer(source):
        kind = match.lastgroup
        value = match.group()
        col_num = match.start() - line_start + 1
        length = len(value)

        if kind == 'NEWLINE':
            line_num += 1
            line_start = match.end()
            continue
        elif kind == 'WHITESPACE' or kind == 'COMMENT':
            continue
        elif kind == 'IDENT' and value in KEYWORDS:
            kind = value.upper()  # e.g. 'let' -> 'LET', 'fn' -> 'FN'
        elif kind == 'IDENT':
            kind = 'IDENT'
        elif kind == 'NUMBER':
            kind = 'NUMBER'
        elif kind == 'STRING':
            kind = 'STRING'

        tokens.append(SATok(
            toktype=kind,
            content=value,
            line_num=line_num,
            col_num=col_num,
            length=length,
        ))

    # Check for unmatched characters
    pos = 0
    cur_line = 1
    cur_line_start = 0
    for match in _master_regex.finditer(source):
        if match.start() > pos:
            # There's unmatched content between pos and match.start()
            bad_char = source[pos]
            bad_col = pos - cur_line_start + 1
            raise SALexError(f"Unexpected character '{bad_char}'", cur_line, bad_col)
        pos = match.end()
        # Track lines
        text = match.group()
        newlines = text.count('\n')
        if newlines:
            cur_line += newlines
            cur_line_start = match.end() - len(text.split('\n')[-1])

    if pos < len(source):
        remaining = source[pos:].strip()
        if remaining:
            bad_col = pos - cur_line_start + 1
            raise SALexError(f"Unexpected character '{source[pos]}'", cur_line, bad_col)

    # Add EOF token
    eof_line = line_num
    eof_col = (len(source) - line_start + 1) if source else 1
    tokens.append(SATok(
        toktype='EOF',
        content='',
        line_num=eof_line,
        col_num=eof_col,
        length=0,
    ))

    return tokens


def get_token_types():
    """Return the set of all possible token type strings."""
    types = set()
    for name, _ in TOKEN_SPEC:
        if name not in ('COMMENT', 'NEWLINE', 'WHITESPACE'):
            types.add(name)
    types.update(kw.upper() for kw in KEYWORDS)
    types.add('EOF')
    return types


def format_token(tok):
    """Format a SATok for debugging."""
    return f"{tok.toktype}({tok.content!r}) @ {tok.line_num}:{tok.col_num} len={tok.length}"


def dump_tokens(tokens):
    """Return formatted string of all tokens."""
    lines = []
    for tok in tokens:
        lines.append(format_token(tok))
    return '\n'.join(lines)
