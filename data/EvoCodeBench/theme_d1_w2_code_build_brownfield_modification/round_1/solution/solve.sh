#!/bin/bash
set -e
cd /app

###############################################################################
# common.h
###############################################################################
cat > src/common.h << 'COMMON_EOF'
#ifndef MINICC_COMMON_H
#define MINICC_COMMON_H

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <ctype.h>

#define MAX_IDENT_LEN 64
#define MAX_STRING_LEN 1024
#define MAX_TOKENS 4096
#define MAX_LOCALS 256
#define MAX_FUNCTIONS 128
#define MAX_BYTECODE 16384
#define MAX_STACK 1024
#define MAX_CALL_FRAMES 64
#define MAX_GLOBALS 256
#define MAX_AST_NODES 8192
#define MAX_PARAMS 16

typedef enum {
    TOK_NUM, TOK_STRING, TOK_IDENT,
    TOK_PLUS, TOK_MINUS, TOK_STAR, TOK_SLASH, TOK_PERCENT,
    TOK_EQ, TOK_NEQ, TOK_LT, TOK_GT, TOK_LEQ, TOK_GEQ,
    TOK_ASSIGN, TOK_AND, TOK_OR, TOK_NOT,
    TOK_LPAREN, TOK_RPAREN, TOK_LBRACE, TOK_RBRACE,
    TOK_LBRACKET, TOK_RBRACKET,
    TOK_SEMICOLON, TOK_COMMA,
    TOK_IF, TOK_ELSE, TOK_WHILE, TOK_RETURN,
    TOK_FN, TOK_LET, TOK_PRINT, TOK_TRUE, TOK_FALSE,
    TOK_FOR, TOK_IN, TOK_BREAK, TOK_CONTINUE,
    TOK_PLUS_ASSIGN, TOK_MINUS_ASSIGN, TOK_STAR_ASSIGN,
    TOK_SLASH_ASSIGN, TOK_PERCENT_ASSIGN,
    TOK_EOF, TOK_ERROR
} TokenType;

typedef struct {
    TokenType type;
    char text[MAX_STRING_LEN];
    int line;
    int col;
    union {
        int64_t ival;
        double fval;
    } literal;
} Token;

typedef enum {
    NODE_NUM_LIT, NODE_STR_LIT, NODE_BOOL_LIT,
    NODE_IDENT, NODE_BINOP, NODE_UNARY,
    NODE_CALL, NODE_INDEX,
    NODE_ASSIGN, NODE_LET,
    NODE_IF, NODE_WHILE, NODE_RETURN,
    NODE_PRINT, NODE_BLOCK, NODE_FUNC,
    NODE_ARRAY_LIT, NODE_EXPR_STMT,
    NODE_FOR, NODE_FOR_IN, NODE_BREAK, NODE_CONTINUE,
    NODE_COMPOUND_ASSIGN
} NodeType;

typedef enum {
    OP_ADD, OP_SUB, OP_MUL, OP_DIV, OP_MOD,
    OP_EQ, OP_NEQ, OP_LT, OP_GT, OP_LEQ, OP_GEQ,
    OP_AND, OP_OR
} BinOp;

typedef enum {
    UNOP_NEG, UNOP_NOT
} UnaryOp;

struct ASTNode;

typedef struct {
    struct ASTNode **items;
    int count;
    int cap;
} NodeList;

typedef struct ASTNode {
    NodeType type;
    int line;
    union {
        int64_t num_val;
        char str_val[MAX_STRING_LEN];
        int bool_val;
        char ident[MAX_IDENT_LEN];
        struct { BinOp op; struct ASTNode *left, *right; } binop;
        struct { UnaryOp op; struct ASTNode *operand; } unary;
        struct { char name[MAX_IDENT_LEN]; NodeList args; } call;
        struct { struct ASTNode *obj; struct ASTNode *index; } index_access;
        struct { char name[MAX_IDENT_LEN]; struct ASTNode *value; } assign;
        struct { char name[MAX_IDENT_LEN]; struct ASTNode *init; } let;
        struct { struct ASTNode *cond, *then_b, *else_b; } if_stmt;
        struct { struct ASTNode *cond, *body; } while_stmt;
        struct { struct ASTNode *value; } ret;
        struct { struct ASTNode *value; } print;
        struct { NodeList stmts; } block;
        struct { char name[MAX_IDENT_LEN]; char params[MAX_PARAMS][MAX_IDENT_LEN]; int param_count; struct ASTNode *body; } func;
        struct { NodeList elems; } array_lit;
        struct { struct ASTNode *expr; } expr_stmt;
        struct { struct ASTNode *init; struct ASTNode *cond; struct ASTNode *step; struct ASTNode *body; } for_stmt;
        struct { char var_name[MAX_IDENT_LEN]; struct ASTNode *iterable; struct ASTNode *body; } for_in;
        struct { char name[MAX_IDENT_LEN]; BinOp op; struct ASTNode *value; } compound_assign;
    } data;
} ASTNode;

typedef enum {
    BC_PUSH_INT, BC_PUSH_STR, BC_PUSH_BOOL,
    BC_LOAD_LOCAL, BC_STORE_LOCAL,
    BC_LOAD_GLOBAL, BC_STORE_GLOBAL,
    BC_ADD, BC_SUB, BC_MUL, BC_DIV, BC_MOD,
    BC_EQ, BC_NEQ, BC_LT, BC_GT, BC_LEQ, BC_GEQ,
    BC_AND, BC_OR, BC_NOT, BC_NEG,
    BC_JUMP, BC_JUMP_FALSE,
    BC_CALL, BC_RET,
    BC_PRINT, BC_POP,
    BC_PUSH_ARRAY, BC_INDEX,
    BC_HALT,
    BC_ARRAY_LEN, BC_ARRAY_GET
} Opcode;

typedef enum {
    VAL_INT, VAL_STR, VAL_BOOL, VAL_ARRAY, VAL_NULL
} ValueType;

typedef struct Value {
    ValueType type;
    union {
        int64_t ival;
        char *sval;
        int bval;
        struct { struct Value *items; int len; } array;
    } data;
} Value;

typedef struct {
    Opcode op;
    int64_t operand;
    char *str_operand;
} Instruction;

typedef struct {
    int ip;
    int bp;
    int local_start;
} CallFrame;

void error_at(int line, const char *fmt, ...);

#endif
COMMON_EOF

###############################################################################
# lexer.h
###############################################################################
cat > src/lexer.h << 'LEXERH_EOF'
#ifndef MINICC_LEXER_H
#define MINICC_LEXER_H

#include "common.h"

typedef struct {
    const char *source;
    int pos;
    int line;
    int col;
    Token tokens[MAX_TOKENS];
    int token_count;
} Lexer;

void lexer_init(Lexer *lex, const char *source);
int lexer_tokenize(Lexer *lex);
const char *token_type_name(TokenType t);

#endif
LEXERH_EOF

###############################################################################
# lexer.c - Fix escape sequences + add new keyword/operator tokens
###############################################################################
cat > src/lexer.c << 'LEXERC_EOF'
#include "lexer.h"
#include <stdarg.h>

void error_at(int line, const char *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    fprintf(stderr, "error at line %d: ", line);
    vfprintf(stderr, fmt, args);
    fprintf(stderr, "\n");
    va_end(args);
}

static char peek(Lexer *lex) { return lex->source[lex->pos]; }

static char advance(Lexer *lex) {
    char c = lex->source[lex->pos++];
    if (c == '\n') { lex->line++; lex->col = 1; } else { lex->col++; }
    return c;
}

static int is_at_end(Lexer *lex) { return lex->source[lex->pos] == '\0'; }

static void skip_whitespace(Lexer *lex) {
    while (!is_at_end(lex)) {
        char c = peek(lex);
        if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
            advance(lex);
        } else if (c == '/' && lex->source[lex->pos + 1] == '/') {
            while (!is_at_end(lex) && peek(lex) != '\n') advance(lex);
        } else {
            break;
        }
    }
}

static Token make_token(Lexer *lex, TokenType type, const char *text) {
    Token t;
    t.type = type;
    strncpy(t.text, text, MAX_STRING_LEN - 1);
    t.text[MAX_STRING_LEN - 1] = '\0';
    t.line = lex->line;
    t.col = lex->col;
    t.literal.ival = 0;
    return t;
}

static int add_token(Lexer *lex, Token t) {
    if (lex->token_count >= MAX_TOKENS) { error_at(lex->line, "too many tokens"); return -1; }
    lex->tokens[lex->token_count++] = t;
    return 0;
}

static int lex_number(Lexer *lex) {
    char buf[64]; int i = 0;
    while (!is_at_end(lex) && isdigit(peek(lex))) {
        if (i < 63) buf[i++] = advance(lex); else advance(lex);
    }
    buf[i] = '\0';
    Token t = make_token(lex, TOK_NUM, buf);
    t.literal.ival = strtoll(buf, NULL, 10);
    return add_token(lex, t);
}

static int lex_string(Lexer *lex) {
    advance(lex);
    char buf[MAX_STRING_LEN]; int i = 0;
    while (!is_at_end(lex) && peek(lex) != '"') {
        char c = advance(lex);
        if (c == '\\' && !is_at_end(lex)) {
            char esc = advance(lex);
            switch (esc) {
                case 'n':  c = '\n'; break;
                case 't':  c = '\t'; break;
                case '\\': c = '\\'; break;
                case '"':  c = '"';  break;
                default:   if (i < MAX_STRING_LEN - 1) buf[i++] = '\\'; c = esc; break;
            }
        }
        if (i < MAX_STRING_LEN - 1) buf[i++] = c;
    }
    if (is_at_end(lex)) { error_at(lex->line, "unterminated string"); return -1; }
    advance(lex);
    buf[i] = '\0';
    Token t = make_token(lex, TOK_STRING, buf);
    return add_token(lex, t);
}

static int lex_ident(Lexer *lex) {
    char buf[MAX_IDENT_LEN]; int i = 0;
    while (!is_at_end(lex) && (isalnum(peek(lex)) || peek(lex) == '_')) {
        if (i < MAX_IDENT_LEN - 1) buf[i++] = advance(lex); else advance(lex);
    }
    buf[i] = '\0';
    TokenType type = TOK_IDENT;
    if      (strcmp(buf, "if") == 0)       type = TOK_IF;
    else if (strcmp(buf, "else") == 0)     type = TOK_ELSE;
    else if (strcmp(buf, "while") == 0)    type = TOK_WHILE;
    else if (strcmp(buf, "return") == 0)   type = TOK_RETURN;
    else if (strcmp(buf, "fn") == 0)       type = TOK_FN;
    else if (strcmp(buf, "let") == 0)      type = TOK_LET;
    else if (strcmp(buf, "print") == 0)    type = TOK_PRINT;
    else if (strcmp(buf, "true") == 0)     type = TOK_TRUE;
    else if (strcmp(buf, "false") == 0)    type = TOK_FALSE;
    else if (strcmp(buf, "for") == 0)      type = TOK_FOR;
    else if (strcmp(buf, "in") == 0)       type = TOK_IN;
    else if (strcmp(buf, "break") == 0)    type = TOK_BREAK;
    else if (strcmp(buf, "continue") == 0) type = TOK_CONTINUE;
    Token t = make_token(lex, type, buf);
    return add_token(lex, t);
}

void lexer_init(Lexer *lex, const char *source) {
    lex->source = source; lex->pos = 0; lex->line = 1; lex->col = 1; lex->token_count = 0;
}

int lexer_tokenize(Lexer *lex) {
    while (!is_at_end(lex)) {
        skip_whitespace(lex);
        if (is_at_end(lex)) break;
        char c = peek(lex);
        if (isdigit(c)) { if (lex_number(lex) < 0) return -1; }
        else if (c == '"') { if (lex_string(lex) < 0) return -1; }
        else if (isalpha(c) || c == '_') { if (lex_ident(lex) < 0) return -1; }
        else {
            advance(lex);
            char buf[4] = {c, '\0', '\0', '\0'};
            TokenType type = TOK_ERROR;
            switch (c) {
                case '+': if (peek(lex)=='='){advance(lex);type=TOK_PLUS_ASSIGN;strcpy(buf,"+=");}else{type=TOK_PLUS;} break;
                case '-': if (peek(lex)=='='){advance(lex);type=TOK_MINUS_ASSIGN;strcpy(buf,"-=");}else{type=TOK_MINUS;} break;
                case '*': if (peek(lex)=='='){advance(lex);type=TOK_STAR_ASSIGN;strcpy(buf,"*=");}else{type=TOK_STAR;} break;
                case '/': if (peek(lex)=='='){advance(lex);type=TOK_SLASH_ASSIGN;strcpy(buf,"/=");}else{type=TOK_SLASH;} break;
                case '%': if (peek(lex)=='='){advance(lex);type=TOK_PERCENT_ASSIGN;strcpy(buf,"%=");}else{type=TOK_PERCENT;} break;
                case '(': type = TOK_LPAREN; break;
                case ')': type = TOK_RPAREN; break;
                case '{': type = TOK_LBRACE; break;
                case '}': type = TOK_RBRACE; break;
                case '[': type = TOK_LBRACKET; break;
                case ']': type = TOK_RBRACKET; break;
                case ';': type = TOK_SEMICOLON; break;
                case ',': type = TOK_COMMA; break;
                case '!': if (peek(lex)=='='){advance(lex);type=TOK_NEQ;strcpy(buf,"!=");}else{type=TOK_NOT;} break;
                case '=': if (peek(lex)=='='){advance(lex);type=TOK_EQ;strcpy(buf,"==");}else{type=TOK_ASSIGN;} break;
                case '<': if (peek(lex)=='='){advance(lex);type=TOK_LEQ;strcpy(buf,"<=");}else{type=TOK_LT;} break;
                case '>': if (peek(lex)=='='){advance(lex);type=TOK_GEQ;strcpy(buf,">=");}else{type=TOK_GT;} break;
                case '&': if (peek(lex)=='&'){advance(lex);type=TOK_AND;strcpy(buf,"&&");}
                          else{error_at(lex->line,"unexpected character '&'");return -1;} break;
                case '|': if (peek(lex)=='|'){advance(lex);type=TOK_OR;strcpy(buf,"||");}
                          else{error_at(lex->line,"unexpected character '|'");return -1;} break;
                default: error_at(lex->line, "unexpected character '%c'", c); return -1;
            }
            Token t = make_token(lex, type, buf);
            if (add_token(lex, t) < 0) return -1;
        }
    }
    Token eof = make_token(lex, TOK_EOF, "");
    return add_token(lex, eof);
}

const char *token_type_name(TokenType t) {
    switch (t) {
        case TOK_NUM: return "NUM"; case TOK_STRING: return "STRING"; case TOK_IDENT: return "IDENT";
        case TOK_PLUS: return "+"; case TOK_MINUS: return "-"; case TOK_STAR: return "*";
        case TOK_SLASH: return "/"; case TOK_PERCENT: return "%";
        case TOK_EQ: return "=="; case TOK_NEQ: return "!=";
        case TOK_LT: return "<"; case TOK_GT: return ">"; case TOK_LEQ: return "<="; case TOK_GEQ: return ">=";
        case TOK_ASSIGN: return "="; case TOK_AND: return "&&"; case TOK_OR: return "||"; case TOK_NOT: return "!";
        case TOK_LPAREN: return "("; case TOK_RPAREN: return ")";
        case TOK_LBRACE: return "{"; case TOK_RBRACE: return "}";
        case TOK_LBRACKET: return "["; case TOK_RBRACKET: return "]";
        case TOK_SEMICOLON: return ";"; case TOK_COMMA: return ",";
        case TOK_IF: return "if"; case TOK_ELSE: return "else"; case TOK_WHILE: return "while";
        case TOK_RETURN: return "return"; case TOK_FN: return "fn"; case TOK_LET: return "let";
        case TOK_PRINT: return "print"; case TOK_TRUE: return "true"; case TOK_FALSE: return "false";
        case TOK_FOR: return "for"; case TOK_IN: return "in";
        case TOK_BREAK: return "break"; case TOK_CONTINUE: return "continue";
        case TOK_PLUS_ASSIGN: return "+="; case TOK_MINUS_ASSIGN: return "-=";
        case TOK_STAR_ASSIGN: return "*="; case TOK_SLASH_ASSIGN: return "/=";
        case TOK_PERCENT_ASSIGN: return "%=";
        case TOK_EOF: return "EOF"; case TOK_ERROR: return "ERROR";
        default: return "UNKNOWN";
    }
}
LEXERC_EOF

###############################################################################
# ast.h
###############################################################################
cat > src/ast.h << 'ASTH_EOF'
#ifndef MINICC_AST_H
#define MINICC_AST_H

#include "common.h"

ASTNode *ast_alloc(void);
void ast_free_all(void);
void nodelist_init(NodeList *list);
void nodelist_push(NodeList *list, ASTNode *node);

#endif
ASTH_EOF

###############################################################################
# ast.c
###############################################################################
cat > src/ast.c << 'ASTC_EOF'
#include "ast.h"

static ASTNode node_pool[MAX_AST_NODES];
static int node_pool_count = 0;

ASTNode *ast_alloc(void) {
    if (node_pool_count >= MAX_AST_NODES) { fprintf(stderr, "AST node pool exhausted\n"); exit(1); }
    ASTNode *n = &node_pool[node_pool_count++];
    memset(n, 0, sizeof(ASTNode));
    return n;
}

void ast_free_all(void) { node_pool_count = 0; }

void nodelist_init(NodeList *list) { list->items = NULL; list->count = 0; list->cap = 0; }

void nodelist_push(NodeList *list, ASTNode *node) {
    if (list->count >= list->cap) {
        int new_cap = list->cap == 0 ? 8 : list->cap * 2;
        list->items = realloc(list->items, new_cap * sizeof(ASTNode *));
        list->cap = new_cap;
    }
    list->items[list->count++] = node;
}
ASTC_EOF

###############################################################################
# parser.h
###############################################################################
cat > src/parser.h << 'PARSERH_EOF'
#ifndef MINICC_PARSER_H
#define MINICC_PARSER_H

#include "common.h"
#include "lexer.h"
#include "ast.h"

typedef struct {
    Token *tokens;
    int count;
    int pos;
    int had_error;
} Parser;

void parser_init(Parser *p, Token *tokens, int count);
ASTNode *parse_program(Parser *p);

#endif
PARSERH_EOF

###############################################################################
# parser.c - Fix precedence + add for/for..in/break/continue/compound assign
###############################################################################
cat > src/parser.c << 'PARSERC_EOF'
#include "parser.h"

static Token *current(Parser *p) { return &p->tokens[p->pos]; }
static Token *prev(Parser *p) { return &p->tokens[p->pos - 1]; }
static int check(Parser *p, TokenType t) { return current(p)->type == t; }

static int match(Parser *p, TokenType t) {
    if (check(p, t)) { p->pos++; return 1; }
    return 0;
}

static void expect(Parser *p, TokenType t, const char *msg) {
    if (!match(p, t)) {
        error_at(current(p)->line, "expected %s, got '%s'", msg, current(p)->text);
        p->had_error = 1;
    }
}

static ASTNode *parse_expr(Parser *p);
static ASTNode *parse_stmt(Parser *p);
static ASTNode *parse_block(Parser *p);

static ASTNode *parse_primary(Parser *p) {
    if (match(p, TOK_NUM)) {
        ASTNode *n = ast_alloc(); n->type = NODE_NUM_LIT; n->line = prev(p)->line;
        n->data.num_val = prev(p)->literal.ival; return n;
    }
    if (match(p, TOK_STRING)) {
        ASTNode *n = ast_alloc(); n->type = NODE_STR_LIT; n->line = prev(p)->line;
        strncpy(n->data.str_val, prev(p)->text, MAX_STRING_LEN - 1); return n;
    }
    if (match(p, TOK_TRUE) || match(p, TOK_FALSE)) {
        ASTNode *n = ast_alloc(); n->type = NODE_BOOL_LIT; n->line = prev(p)->line;
        n->data.bool_val = (prev(p)->type == TOK_TRUE) ? 1 : 0; return n;
    }
    if (match(p, TOK_IDENT)) {
        char name[MAX_IDENT_LEN];
        strncpy(name, prev(p)->text, MAX_IDENT_LEN - 1); name[MAX_IDENT_LEN - 1] = '\0';
        int line = prev(p)->line;
        if (match(p, TOK_LPAREN)) {
            ASTNode *n = ast_alloc(); n->type = NODE_CALL; n->line = line;
            strncpy(n->data.call.name, name, MAX_IDENT_LEN - 1);
            nodelist_init(&n->data.call.args);
            if (!check(p, TOK_RPAREN)) {
                do { nodelist_push(&n->data.call.args, parse_expr(p)); } while (match(p, TOK_COMMA));
            }
            expect(p, TOK_RPAREN, "')'"); return n;
        }
        if (match(p, TOK_LBRACKET)) {
            ASTNode *idx = parse_expr(p); expect(p, TOK_RBRACKET, "']'");
            ASTNode *n = ast_alloc(); n->type = NODE_INDEX; n->line = line;
            ASTNode *obj = ast_alloc(); obj->type = NODE_IDENT; obj->line = line;
            strncpy(obj->data.ident, name, MAX_IDENT_LEN - 1);
            n->data.index_access.obj = obj; n->data.index_access.index = idx; return n;
        }
        ASTNode *n = ast_alloc(); n->type = NODE_IDENT; n->line = line;
        strncpy(n->data.ident, name, MAX_IDENT_LEN - 1); return n;
    }
    if (match(p, TOK_LBRACKET)) {
        ASTNode *n = ast_alloc(); n->type = NODE_ARRAY_LIT; n->line = prev(p)->line;
        nodelist_init(&n->data.array_lit.elems);
        if (!check(p, TOK_RBRACKET)) {
            do { nodelist_push(&n->data.array_lit.elems, parse_expr(p)); } while (match(p, TOK_COMMA));
        }
        expect(p, TOK_RBRACKET, "']'"); return n;
    }
    if (match(p, TOK_LPAREN)) {
        ASTNode *expr = parse_expr(p); expect(p, TOK_RPAREN, "')'"); return expr;
    }
    error_at(current(p)->line, "unexpected token '%s'", current(p)->text);
    p->had_error = 1; p->pos++; return ast_alloc();
}

static ASTNode *parse_unary(Parser *p) {
    if (match(p, TOK_MINUS)) {
        int line = prev(p)->line; ASTNode *operand = parse_unary(p);
        ASTNode *n = ast_alloc(); n->type = NODE_UNARY; n->line = line;
        n->data.unary.op = UNOP_NEG; n->data.unary.operand = operand; return n;
    }
    if (match(p, TOK_NOT)) {
        int line = prev(p)->line; ASTNode *operand = parse_unary(p);
        ASTNode *n = ast_alloc(); n->type = NODE_UNARY; n->line = line;
        n->data.unary.op = UNOP_NOT; n->data.unary.operand = operand; return n;
    }
    return parse_primary(p);
}

static ASTNode *parse_factor(Parser *p) {
    ASTNode *left = parse_unary(p);
    while (match(p, TOK_STAR) || match(p, TOK_SLASH) || match(p, TOK_PERCENT)) {
        int line = prev(p)->line; BinOp op;
        if (prev(p)->type == TOK_STAR) op = OP_MUL;
        else if (prev(p)->type == TOK_SLASH) op = OP_DIV;
        else op = OP_MOD;
        ASTNode *right = parse_unary(p);
        ASTNode *n = ast_alloc(); n->type = NODE_BINOP; n->line = line;
        n->data.binop.op = op; n->data.binop.left = left; n->data.binop.right = right;
        left = n;
    }
    return left;
}

static ASTNode *parse_term(Parser *p) {
    ASTNode *left = parse_factor(p);
    while (match(p, TOK_PLUS) || match(p, TOK_MINUS)) {
        int line = prev(p)->line;
        BinOp op = (prev(p)->type == TOK_PLUS) ? OP_ADD : OP_SUB;
        ASTNode *right = parse_factor(p);
        ASTNode *n = ast_alloc(); n->type = NODE_BINOP; n->line = line;
        n->data.binop.op = op; n->data.binop.left = left; n->data.binop.right = right;
        left = n;
    }
    return left;
}

static ASTNode *parse_comparison(Parser *p) {
    ASTNode *left = parse_term(p);
    while (match(p, TOK_EQ) || match(p, TOK_NEQ) || match(p, TOK_LT) ||
           match(p, TOK_GT) || match(p, TOK_LEQ) || match(p, TOK_GEQ)) {
        int line = prev(p)->line; BinOp op;
        switch (prev(p)->type) {
            case TOK_EQ:  op = OP_EQ; break;  case TOK_NEQ: op = OP_NEQ; break;
            case TOK_LT:  op = OP_LT; break;  case TOK_GT:  op = OP_GT; break;
            case TOK_LEQ: op = OP_LEQ; break;  case TOK_GEQ: op = OP_GEQ; break;
            default: op = OP_EQ; break;
        }
        ASTNode *right = parse_term(p);
        ASTNode *n = ast_alloc(); n->type = NODE_BINOP; n->line = line;
        n->data.binop.op = op; n->data.binop.left = left; n->data.binop.right = right;
        left = n;
    }
    return left;
}

static ASTNode *parse_logic_and(Parser *p) {
    ASTNode *left = parse_comparison(p);
    while (match(p, TOK_AND)) {
        int line = prev(p)->line; ASTNode *right = parse_comparison(p);
        ASTNode *n = ast_alloc(); n->type = NODE_BINOP; n->line = line;
        n->data.binop.op = OP_AND; n->data.binop.left = left; n->data.binop.right = right;
        left = n;
    }
    return left;
}

static ASTNode *parse_expr(Parser *p) {
    ASTNode *left = parse_logic_and(p);
    while (match(p, TOK_OR)) {
        int line = prev(p)->line; ASTNode *right = parse_logic_and(p);
        ASTNode *n = ast_alloc(); n->type = NODE_BINOP; n->line = line;
        n->data.binop.op = OP_OR; n->data.binop.left = left; n->data.binop.right = right;
        left = n;
    }
    return left;
}

static int is_compound_assign(TokenType t) {
    return t == TOK_PLUS_ASSIGN || t == TOK_MINUS_ASSIGN ||
           t == TOK_STAR_ASSIGN || t == TOK_SLASH_ASSIGN || t == TOK_PERCENT_ASSIGN;
}

static BinOp compound_to_binop(TokenType t) {
    switch (t) {
        case TOK_PLUS_ASSIGN:    return OP_ADD;
        case TOK_MINUS_ASSIGN:   return OP_SUB;
        case TOK_STAR_ASSIGN:    return OP_MUL;
        case TOK_SLASH_ASSIGN:   return OP_DIV;
        case TOK_PERCENT_ASSIGN: return OP_MOD;
        default: return OP_ADD;
    }
}

static ASTNode *try_parse_assign_or_compound(Parser *p) {
    if (!check(p, TOK_IDENT)) return NULL;
    int saved = p->pos;
    p->pos++;
    if (check(p, TOK_ASSIGN)) {
        p->pos = saved; match(p, TOK_IDENT);
        char name[MAX_IDENT_LEN];
        strncpy(name, prev(p)->text, MAX_IDENT_LEN - 1); name[MAX_IDENT_LEN-1] = '\0';
        int line = prev(p)->line;
        expect(p, TOK_ASSIGN, "'='");
        ASTNode *val = parse_expr(p);
        ASTNode *n = ast_alloc(); n->type = NODE_ASSIGN; n->line = line;
        strncpy(n->data.assign.name, name, MAX_IDENT_LEN - 1);
        n->data.assign.value = val; return n;
    }
    if (is_compound_assign(current(p)->type)) {
        p->pos = saved; match(p, TOK_IDENT);
        char name[MAX_IDENT_LEN];
        strncpy(name, prev(p)->text, MAX_IDENT_LEN - 1); name[MAX_IDENT_LEN-1] = '\0';
        int line = prev(p)->line;
        BinOp op = compound_to_binop(current(p)->type);
        p->pos++;
        ASTNode *val = parse_expr(p);
        ASTNode *n = ast_alloc(); n->type = NODE_COMPOUND_ASSIGN; n->line = line;
        strncpy(n->data.compound_assign.name, name, MAX_IDENT_LEN - 1);
        n->data.compound_assign.op = op;
        n->data.compound_assign.value = val; return n;
    }
    p->pos = saved; return NULL;
}

static ASTNode *parse_block(Parser *p) {
    expect(p, TOK_LBRACE, "'{'");
    ASTNode *block = ast_alloc(); block->type = NODE_BLOCK; block->line = prev(p)->line;
    nodelist_init(&block->data.block.stmts);
    while (!check(p, TOK_RBRACE) && !check(p, TOK_EOF)) {
        ASTNode *stmt = parse_stmt(p);
        if (stmt) nodelist_push(&block->data.block.stmts, stmt);
        if (p->had_error) break;
    }
    expect(p, TOK_RBRACE, "'}'");
    return block;
}

static ASTNode *parse_for(Parser *p) {
    int line = prev(p)->line;
    expect(p, TOK_LPAREN, "'('");
    if (check(p, TOK_IDENT)) {
        int saved = p->pos;
        p->pos++;
        if (check(p, TOK_IN)) {
            p->pos = saved; match(p, TOK_IDENT);
            char vname[MAX_IDENT_LEN];
            strncpy(vname, prev(p)->text, MAX_IDENT_LEN - 1); vname[MAX_IDENT_LEN-1] = '\0';
            expect(p, TOK_IN, "'in'");
            ASTNode *iterable = parse_expr(p);
            expect(p, TOK_RPAREN, "')'");
            ASTNode *body = parse_block(p);
            ASTNode *n = ast_alloc(); n->type = NODE_FOR_IN; n->line = line;
            strncpy(n->data.for_in.var_name, vname, MAX_IDENT_LEN - 1);
            n->data.for_in.iterable = iterable;
            n->data.for_in.body = body; return n;
        }
        p->pos = saved;
    }
    ASTNode *init = NULL;
    if (match(p, TOK_LET)) {
        int ll = prev(p)->line;
        expect(p, TOK_IDENT, "identifier");
        char name[MAX_IDENT_LEN];
        strncpy(name, prev(p)->text, MAX_IDENT_LEN - 1); name[MAX_IDENT_LEN-1] = '\0';
        expect(p, TOK_ASSIGN, "'='");
        ASTNode *iv = parse_expr(p);
        init = ast_alloc(); init->type = NODE_LET; init->line = ll;
        strncpy(init->data.let.name, name, MAX_IDENT_LEN - 1);
        init->data.let.init = iv;
    } else if (!check(p, TOK_SEMICOLON)) {
        ASTNode *a = try_parse_assign_or_compound(p);
        if (a) { init = a; }
        else {
            ASTNode *e = parse_expr(p);
            init = ast_alloc(); init->type = NODE_EXPR_STMT; init->line = e->line;
            init->data.expr_stmt.expr = e;
        }
    }
    expect(p, TOK_SEMICOLON, "';'");
    ASTNode *cond = NULL;
    if (!check(p, TOK_SEMICOLON)) cond = parse_expr(p);
    expect(p, TOK_SEMICOLON, "';'");
    ASTNode *step = NULL;
    if (!check(p, TOK_RPAREN)) {
        ASTNode *a = try_parse_assign_or_compound(p);
        if (a) { step = a; }
        else {
            ASTNode *e = parse_expr(p);
            step = ast_alloc(); step->type = NODE_EXPR_STMT; step->line = e->line;
            step->data.expr_stmt.expr = e;
        }
    }
    expect(p, TOK_RPAREN, "')'");
    ASTNode *body = parse_block(p);
    ASTNode *n = ast_alloc(); n->type = NODE_FOR; n->line = line;
    n->data.for_stmt.init = init; n->data.for_stmt.cond = cond;
    n->data.for_stmt.step = step; n->data.for_stmt.body = body;
    return n;
}

static ASTNode *parse_stmt(Parser *p) {
    if (match(p, TOK_LET)) {
        int line = prev(p)->line;
        expect(p, TOK_IDENT, "identifier");
        char name[MAX_IDENT_LEN];
        strncpy(name, prev(p)->text, MAX_IDENT_LEN - 1); name[MAX_IDENT_LEN-1] = '\0';
        expect(p, TOK_ASSIGN, "'='");
        ASTNode *init = parse_expr(p);
        expect(p, TOK_SEMICOLON, "';'");
        ASTNode *n = ast_alloc(); n->type = NODE_LET; n->line = line;
        strncpy(n->data.let.name, name, MAX_IDENT_LEN - 1);
        n->data.let.init = init; return n;
    }
    if (match(p, TOK_IF)) {
        int line = prev(p)->line;
        expect(p, TOK_LPAREN, "'('");
        ASTNode *cond = parse_expr(p);
        expect(p, TOK_RPAREN, "')'");
        ASTNode *then_b = parse_block(p);
        ASTNode *else_b = NULL;
        if (match(p, TOK_ELSE)) {
            if (check(p, TOK_IF)) {
                ASTNode *elif = parse_stmt(p);
                else_b = ast_alloc(); else_b->type = NODE_BLOCK; else_b->line = elif->line;
                nodelist_init(&else_b->data.block.stmts);
                nodelist_push(&else_b->data.block.stmts, elif);
            } else {
                else_b = parse_block(p);
            }
        }
        ASTNode *n = ast_alloc(); n->type = NODE_IF; n->line = line;
        n->data.if_stmt.cond = cond; n->data.if_stmt.then_b = then_b; n->data.if_stmt.else_b = else_b;
        return n;
    }
    if (match(p, TOK_WHILE)) {
        int line = prev(p)->line;
        expect(p, TOK_LPAREN, "'('");
        ASTNode *cond = parse_expr(p);
        expect(p, TOK_RPAREN, "')'");
        ASTNode *body = parse_block(p);
        ASTNode *n = ast_alloc(); n->type = NODE_WHILE; n->line = line;
        n->data.while_stmt.cond = cond; n->data.while_stmt.body = body; return n;
    }
    if (match(p, TOK_FOR)) { return parse_for(p); }
    if (match(p, TOK_BREAK)) {
        int line = prev(p)->line;
        expect(p, TOK_SEMICOLON, "';'");
        ASTNode *n = ast_alloc(); n->type = NODE_BREAK; n->line = line; return n;
    }
    if (match(p, TOK_CONTINUE)) {
        int line = prev(p)->line;
        expect(p, TOK_SEMICOLON, "';'");
        ASTNode *n = ast_alloc(); n->type = NODE_CONTINUE; n->line = line; return n;
    }
    if (match(p, TOK_RETURN)) {
        int line = prev(p)->line;
        ASTNode *value = NULL;
        if (!check(p, TOK_SEMICOLON)) value = parse_expr(p);
        expect(p, TOK_SEMICOLON, "';'");
        ASTNode *n = ast_alloc(); n->type = NODE_RETURN; n->line = line;
        n->data.ret.value = value; return n;
    }
    if (match(p, TOK_PRINT)) {
        int line = prev(p)->line;
        ASTNode *value = parse_expr(p);
        expect(p, TOK_SEMICOLON, "';'");
        ASTNode *n = ast_alloc(); n->type = NODE_PRINT; n->line = line;
        n->data.print.value = value; return n;
    }
    if (match(p, TOK_FN)) {
        int line = prev(p)->line;
        expect(p, TOK_IDENT, "function name");
        char name[MAX_IDENT_LEN];
        strncpy(name, prev(p)->text, MAX_IDENT_LEN - 1); name[MAX_IDENT_LEN-1] = '\0';
        expect(p, TOK_LPAREN, "'('");
        ASTNode *n = ast_alloc(); n->type = NODE_FUNC; n->line = line;
        strncpy(n->data.func.name, name, MAX_IDENT_LEN - 1);
        n->data.func.param_count = 0;
        if (!check(p, TOK_RPAREN)) {
            do {
                expect(p, TOK_IDENT, "parameter name");
                strncpy(n->data.func.params[n->data.func.param_count],
                        prev(p)->text, MAX_IDENT_LEN - 1);
                n->data.func.param_count++;
            } while (match(p, TOK_COMMA));
        }
        expect(p, TOK_RPAREN, "')'");
        n->data.func.body = parse_block(p); return n;
    }
    if (check(p, TOK_IDENT)) {
        ASTNode *a = try_parse_assign_or_compound(p);
        if (a) { expect(p, TOK_SEMICOLON, "';'"); return a; }
    }
    ASTNode *expr = parse_expr(p);
    expect(p, TOK_SEMICOLON, "';'");
    ASTNode *n = ast_alloc(); n->type = NODE_EXPR_STMT; n->line = expr->line;
    n->data.expr_stmt.expr = expr; return n;
}

void parser_init(Parser *p, Token *tokens, int count) {
    p->tokens = tokens; p->count = count; p->pos = 0; p->had_error = 0;
}

ASTNode *parse_program(Parser *p) {
    ASTNode *program = ast_alloc(); program->type = NODE_BLOCK; program->line = 1;
    nodelist_init(&program->data.block.stmts);
    while (!check(p, TOK_EOF)) {
        ASTNode *stmt = parse_stmt(p);
        if (stmt) nodelist_push(&program->data.block.stmts, stmt);
        if (p->had_error) break;
    }
    return program;
}
PARSERC_EOF

###############################################################################
# codegen.h
###############################################################################
cat > src/codegen.h << 'CODEGENH_EOF'
#ifndef MINICC_CODEGEN_H
#define MINICC_CODEGEN_H

#include "common.h"
#include "ast.h"

typedef struct {
    char name[MAX_IDENT_LEN];
    int scope_depth;
} Local;

typedef struct {
    char name[MAX_IDENT_LEN];
    int addr;
    int param_count;
} FuncInfo;

typedef struct {
    Instruction code[MAX_BYTECODE];
    int code_count;
    Local locals[MAX_LOCALS];
    int local_count;
    int scope_depth;
    FuncInfo functions[MAX_FUNCTIONS];
    int func_count;
    int in_function;
} Compiler;

void compiler_init(Compiler *c);
int compile(Compiler *c, ASTNode *program);

#endif
CODEGENH_EOF

###############################################################################
# codegen.c - Locals-on-stack approach, fixes all bugs, adds new features
###############################################################################
cat > src/codegen.c << 'CODEGENC_EOF'
#include "codegen.h"

#define MAX_LOOP_NESTING 64
static int loop_id_counter = 0;
static int loop_id_stack[MAX_LOOP_NESTING];
static int loop_body_lc_stack[MAX_LOOP_NESTING];
static int loop_sp = 0;

static void push_loop(int body_lc) {
    if (loop_sp < MAX_LOOP_NESTING) {
        loop_id_stack[loop_sp] = loop_id_counter++;
        loop_body_lc_stack[loop_sp] = body_lc;
        loop_sp++;
    }
}
static void pop_loop(void) { if (loop_sp > 0) loop_sp--; }
static int current_loop_id(void) { return (loop_sp > 0) ? loop_id_stack[loop_sp - 1] : -1; }
static int current_loop_body_lc(void) { return (loop_sp > 0) ? loop_body_lc_stack[loop_sp - 1] : 0; }

static int emit(Compiler *c, Opcode op, int64_t operand, char *str_op) {
    if (c->code_count >= MAX_BYTECODE) { fprintf(stderr, "bytecode overflow\n"); return -1; }
    Instruction *ins = &c->code[c->code_count];
    ins->op = op; ins->operand = operand; ins->str_operand = str_op;
    return c->code_count++;
}

static int resolve_local(Compiler *c, const char *name) {
    for (int i = c->local_count - 1; i >= 0; i--) {
        if (strcmp(c->locals[i].name, name) == 0) return i;
    }
    return -1;
}

static int add_local(Compiler *c, const char *name) {
    if (c->local_count >= MAX_LOCALS) { fprintf(stderr, "too many local variables\n"); return -1; }
    Local *local = &c->locals[c->local_count];
    strncpy(local->name, name, MAX_IDENT_LEN - 1); local->name[MAX_IDENT_LEN - 1] = '\0';
    local->scope_depth = c->scope_depth;
    return c->local_count++;
}

static int find_function(Compiler *c, const char *name) {
    for (int i = 0; i < c->func_count; i++) {
        if (strcmp(c->functions[i].name, name) == 0) return i;
    }
    return -1;
}

static void compile_load(Compiler *c, const char *name) {
    int slot = resolve_local(c, name);
    if (slot >= 0) emit(c, BC_LOAD_LOCAL, slot, NULL);
    else emit(c, BC_LOAD_GLOBAL, 0, strdup(name));
}

static void compile_store(Compiler *c, const char *name) {
    int slot = resolve_local(c, name);
    if (slot >= 0) emit(c, BC_STORE_LOCAL, slot, NULL);
    else emit(c, BC_STORE_GLOBAL, 0, strdup(name));
}

static int compile_node(Compiler *c, ASTNode *node);

static int compile_expr(Compiler *c, ASTNode *node) {
    switch (node->type) {
        case NODE_NUM_LIT:
            emit(c, BC_PUSH_INT, node->data.num_val, NULL); break;
        case NODE_STR_LIT: {
            char *s = strdup(node->data.str_val);
            emit(c, BC_PUSH_STR, 0, s); break;
        }
        case NODE_BOOL_LIT:
            emit(c, BC_PUSH_BOOL, node->data.bool_val, NULL); break;
        case NODE_IDENT: {
            int slot = resolve_local(c, node->data.ident);
            if (slot >= 0) emit(c, BC_LOAD_LOCAL, slot, NULL);
            else emit(c, BC_LOAD_GLOBAL, 0, strdup(node->data.ident));
            break;
        }
        case NODE_BINOP:
            compile_expr(c, node->data.binop.left);
            compile_expr(c, node->data.binop.right);
            switch (node->data.binop.op) {
                case OP_ADD: emit(c, BC_ADD, 0, NULL); break;
                case OP_SUB: emit(c, BC_SUB, 0, NULL); break;
                case OP_MUL: emit(c, BC_MUL, 0, NULL); break;
                case OP_DIV: emit(c, BC_DIV, 0, NULL); break;
                case OP_MOD: emit(c, BC_MOD, 0, NULL); break;
                case OP_EQ:  emit(c, BC_EQ, 0, NULL); break;
                case OP_NEQ: emit(c, BC_NEQ, 0, NULL); break;
                case OP_LT:  emit(c, BC_LT, 0, NULL); break;
                case OP_GT:  emit(c, BC_GT, 0, NULL); break;
                case OP_LEQ: emit(c, BC_LEQ, 0, NULL); break;
                case OP_GEQ: emit(c, BC_GEQ, 0, NULL); break;
                case OP_AND: emit(c, BC_AND, 0, NULL); break;
                case OP_OR:  emit(c, BC_OR, 0, NULL); break;
            }
            break;
        case NODE_UNARY:
            compile_expr(c, node->data.unary.operand);
            if (node->data.unary.op == UNOP_NEG) emit(c, BC_NEG, 0, NULL);
            else emit(c, BC_NOT, 0, NULL);
            break;
        case NODE_CALL: {
            int fi = find_function(c, node->data.call.name);
            if (fi < 0) { error_at(node->line, "undefined function '%s'", node->data.call.name); return -1; }
            for (int i = 0; i < node->data.call.args.count; i++)
                compile_expr(c, node->data.call.args.items[i]);
            emit(c, BC_CALL, fi, NULL);
            break;
        }
        case NODE_INDEX:
            compile_expr(c, node->data.index_access.obj);
            compile_expr(c, node->data.index_access.index);
            emit(c, BC_INDEX, 0, NULL); break;
        case NODE_ARRAY_LIT:
            for (int i = 0; i < node->data.array_lit.elems.count; i++)
                compile_expr(c, node->data.array_lit.elems.items[i]);
            emit(c, BC_PUSH_ARRAY, node->data.array_lit.elems.count, NULL); break;
        default:
            error_at(node->line, "cannot compile expression of type %d", node->type); return -1;
    }
    return 0;
}

static void patch_sentinel(Compiler *c, int from, int to_code, int64_t sentinel, int target) {
    for (int i = from; i < to_code; i++) {
        if (c->code[i].op == BC_JUMP && c->code[i].operand == sentinel)
            c->code[i].operand = target;
    }
}

static int compile_node(Compiler *c, ASTNode *node) {
    switch (node->type) {
        case NODE_LET: {
            int slot = add_local(c, node->data.let.name);
            if (slot < 0) return -1;
            compile_expr(c, node->data.let.init);
            break;
        }
        case NODE_ASSIGN: {
            compile_expr(c, node->data.assign.value);
            compile_store(c, node->data.assign.name);
            break;
        }
        case NODE_COMPOUND_ASSIGN: {
            compile_load(c, node->data.compound_assign.name);
            compile_expr(c, node->data.compound_assign.value);
            switch (node->data.compound_assign.op) {
                case OP_ADD: emit(c, BC_ADD, 0, NULL); break;
                case OP_SUB: emit(c, BC_SUB, 0, NULL); break;
                case OP_MUL: emit(c, BC_MUL, 0, NULL); break;
                case OP_DIV: emit(c, BC_DIV, 0, NULL); break;
                case OP_MOD: emit(c, BC_MOD, 0, NULL); break;
                default: break;
            }
            compile_store(c, node->data.compound_assign.name);
            break;
        }
        case NODE_IF: {
            compile_expr(c, node->data.if_stmt.cond);
            int jf = emit(c, BC_JUMP_FALSE, 0, NULL);
            compile_node(c, node->data.if_stmt.then_b);
            if (node->data.if_stmt.else_b) {
                int je = emit(c, BC_JUMP, 0, NULL);
                c->code[jf].operand = c->code_count;
                compile_node(c, node->data.if_stmt.else_b);
                c->code[je].operand = c->code_count;
            } else {
                c->code[jf].operand = c->code_count;
            }
            break;
        }
        case NODE_WHILE: {
            int loop_start = c->code_count;
            compile_expr(c, node->data.while_stmt.cond);
            int jf = emit(c, BC_JUMP_FALSE, 0, NULL);

            push_loop(c->local_count);
            int lid = current_loop_id();
            int64_t break_sent = -(10000 + lid);
            int64_t cont_sent  = -(20000 + lid);

            int body_start = c->code_count;
            compile_node(c, node->data.while_stmt.body);
            emit(c, BC_JUMP, loop_start, NULL);

            int loop_end = c->code_count;
            c->code[jf].operand = loop_end;

            patch_sentinel(c, body_start, loop_end, cont_sent, loop_start);
            patch_sentinel(c, body_start, loop_end, break_sent, loop_end);
            pop_loop();
            break;
        }
        case NODE_FOR: {
            int old_lc = c->local_count;
            c->scope_depth++;

            if (node->data.for_stmt.init)
                compile_node(c, node->data.for_stmt.init);

            push_loop(c->local_count);
            int lid = current_loop_id();
            int64_t break_sent = -(10000 + lid);
            int64_t cont_sent  = -(20000 + lid);

            int cond_addr = c->code_count;
            int jf = -1;
            if (node->data.for_stmt.cond) {
                compile_expr(c, node->data.for_stmt.cond);
                jf = emit(c, BC_JUMP_FALSE, 0, NULL);
            }

            int body_start = c->code_count;
            compile_node(c, node->data.for_stmt.body);

            int step_addr = c->code_count;
            if (node->data.for_stmt.step)
                compile_node(c, node->data.for_stmt.step);

            emit(c, BC_JUMP, cond_addr, NULL);

            int loop_end = c->code_count;
            if (jf >= 0) c->code[jf].operand = loop_end;

            patch_sentinel(c, body_start, loop_end, cont_sent, step_addr);
            patch_sentinel(c, body_start, loop_end, break_sent, loop_end);

            pop_loop();
            c->scope_depth--;
            {
                int n = c->local_count - old_lc;
                for (int i = 0; i < n; i++) emit(c, BC_POP, 0, NULL);
            }
            c->local_count = old_lc;
            break;
        }
        case NODE_FOR_IN: {
            int old_lc = c->local_count;
            c->scope_depth++;

            int arr_slot = add_local(c, "__forin_arr");
            compile_expr(c, node->data.for_in.iterable);

            int idx_slot = add_local(c, "__forin_idx");
            emit(c, BC_PUSH_INT, 0, NULL);

            int var_slot = add_local(c, node->data.for_in.var_name);
            emit(c, BC_PUSH_INT, 0, NULL);

            push_loop(c->local_count);
            int lid = current_loop_id();
            int64_t break_sent = -(10000 + lid);
            int64_t cont_sent  = -(20000 + lid);

            int cond_addr = c->code_count;
            emit(c, BC_LOAD_LOCAL, idx_slot, NULL);
            emit(c, BC_LOAD_LOCAL, arr_slot, NULL);
            emit(c, BC_ARRAY_LEN, 0, NULL);
            emit(c, BC_LT, 0, NULL);
            int jf = emit(c, BC_JUMP_FALSE, 0, NULL);

            emit(c, BC_LOAD_LOCAL, arr_slot, NULL);
            emit(c, BC_LOAD_LOCAL, idx_slot, NULL);
            emit(c, BC_ARRAY_GET, 0, NULL);
            emit(c, BC_STORE_LOCAL, var_slot, NULL);

            int body_start = c->code_count;
            compile_node(c, node->data.for_in.body);

            int step_addr = c->code_count;
            emit(c, BC_LOAD_LOCAL, idx_slot, NULL);
            emit(c, BC_PUSH_INT, 1, NULL);
            emit(c, BC_ADD, 0, NULL);
            emit(c, BC_STORE_LOCAL, idx_slot, NULL);

            emit(c, BC_JUMP, cond_addr, NULL);

            int loop_end = c->code_count;
            c->code[jf].operand = loop_end;

            patch_sentinel(c, body_start, loop_end, cont_sent, step_addr);
            patch_sentinel(c, body_start, loop_end, break_sent, loop_end);

            pop_loop();
            c->scope_depth--;
            {
                int n = c->local_count - old_lc;
                for (int i = 0; i < n; i++) emit(c, BC_POP, 0, NULL);
            }
            c->local_count = old_lc;
            break;
        }
        case NODE_BREAK: {
            int lid = current_loop_id();
            int n = c->local_count - current_loop_body_lc();
            for (int i = 0; i < n; i++) emit(c, BC_POP, 0, NULL);
            emit(c, BC_JUMP, -(10000 + lid), NULL);
            break;
        }
        case NODE_CONTINUE: {
            int lid = current_loop_id();
            int n = c->local_count - current_loop_body_lc();
            for (int i = 0; i < n; i++) emit(c, BC_POP, 0, NULL);
            emit(c, BC_JUMP, -(20000 + lid), NULL);
            break;
        }
        case NODE_RETURN: {
            if (node->data.ret.value) compile_expr(c, node->data.ret.value);
            else emit(c, BC_PUSH_INT, 0, NULL);
            emit(c, BC_RET, 0, NULL);
            break;
        }
        case NODE_PRINT: {
            compile_expr(c, node->data.print.value);
            emit(c, BC_PRINT, 0, NULL);
            break;
        }
        case NODE_BLOCK: {
            int old_lc = c->local_count;
            c->scope_depth++;
            for (int i = 0; i < node->data.block.stmts.count; i++)
                compile_node(c, node->data.block.stmts.items[i]);
            c->scope_depth--;
            {
                int n = c->local_count - old_lc;
                for (int i = 0; i < n; i++) emit(c, BC_POP, 0, NULL);
            }
            c->local_count = old_lc;
            break;
        }
        case NODE_FUNC: {
            int jump_over = emit(c, BC_JUMP, 0, NULL);

            if (c->func_count >= MAX_FUNCTIONS) { fprintf(stderr, "too many functions\n"); return -1; }
            FuncInfo *fi = &c->functions[c->func_count];
            strncpy(fi->name, node->data.func.name, MAX_IDENT_LEN - 1);
            fi->addr = c->code_count;
            fi->param_count = node->data.func.param_count;
            c->func_count++;

            int old_lc = c->local_count;
            int old_scope = c->scope_depth;
            int old_inf = c->in_function;
            int old_loop_sp = loop_sp;

            c->local_count = 0;
            c->scope_depth = 0;
            c->in_function = 1;
            loop_sp = 0;
            c->scope_depth++;

            for (int i = 0; i < node->data.func.param_count; i++)
                add_local(c, node->data.func.params[i]);

            compile_node(c, node->data.func.body);

            emit(c, BC_PUSH_INT, 0, NULL);
            emit(c, BC_RET, 0, NULL);

            c->scope_depth = old_scope;
            c->local_count = old_lc;
            c->in_function = old_inf;
            loop_sp = old_loop_sp;

            c->code[jump_over].operand = c->code_count;
            break;
        }
        case NODE_EXPR_STMT: {
            compile_expr(c, node->data.expr_stmt.expr);
            emit(c, BC_POP, 0, NULL);
            break;
        }
        default:
            compile_expr(c, node);
            emit(c, BC_POP, 0, NULL);
            break;
    }
    return 0;
}

void compiler_init(Compiler *c) {
    c->code_count = 0; c->local_count = 0; c->scope_depth = 0;
    c->func_count = 0; c->in_function = 0;
    loop_id_counter = 0; loop_sp = 0;
}

int compile(Compiler *c, ASTNode *program) {
    if (compile_node(c, program) < 0) return -1;
    emit(c, BC_HALT, 0, NULL);
    return 0;
}
CODEGENC_EOF

###############################################################################
# vm.h
###############################################################################
cat > src/vm.h << 'VMH_EOF'
#ifndef MINICC_VM_H
#define MINICC_VM_H

#include "common.h"
#include "codegen.h"

typedef struct {
    Value stack[MAX_STACK];
    int sp;
    CallFrame frames[MAX_CALL_FRAMES];
    int frame_count;
    Value globals[MAX_GLOBALS];
    char global_names[MAX_GLOBALS][MAX_IDENT_LEN];
    int global_count;
    Instruction *code;
    int code_count;
    FuncInfo *functions;
    int func_count;
    int ip;
} VM;

void vm_init(VM *vm, Compiler *c);
int vm_run(VM *vm);

#endif
VMH_EOF

###############################################################################
# vm.c
###############################################################################
cat > src/vm.c << 'VMC_EOF'
#include "vm.h"
#include <string.h>

static void push(VM *vm, Value v) {
    if (vm->sp >= MAX_STACK) { fprintf(stderr, "stack overflow\n"); exit(1); }
    vm->stack[vm->sp++] = v;
}

static Value pop(VM *vm) {
    if (vm->sp <= 0) { fprintf(stderr, "stack underflow\n"); exit(1); }
    return vm->stack[--vm->sp];
}

static Value make_int(int64_t v) { Value val; val.type = VAL_INT; val.data.ival = v; return val; }
static Value make_str(const char *s) { Value val; val.type = VAL_STR; val.data.sval = strdup(s); return val; }
static Value make_bool(int b) { Value val; val.type = VAL_BOOL; val.data.bval = b; return val; }

static int resolve_global(VM *vm, const char *name) {
    for (int i = 0; i < vm->global_count; i++)
        if (strcmp(vm->global_names[i], name) == 0) return i;
    return -1;
}

static int add_global(VM *vm, const char *name) {
    if (vm->global_count >= MAX_GLOBALS) { fprintf(stderr, "too many globals\n"); return -1; }
    int idx = vm->global_count;
    strncpy(vm->global_names[idx], name, MAX_IDENT_LEN - 1);
    vm->globals[idx].type = VAL_NULL;
    vm->global_count++;
    return idx;
}

static int64_t value_to_int(Value v) {
    switch (v.type) { case VAL_INT: return v.data.ival; case VAL_BOOL: return v.data.bval ? 1 : 0; default: return 0; }
}

static int value_is_integer_like(Value v) {
    return v.type == VAL_INT || v.type == VAL_BOOL;
}

static int value_truthy(Value v) {
    switch (v.type) {
        case VAL_INT: return v.data.ival != 0;
        case VAL_BOOL: return v.data.bval;
        case VAL_STR: return v.data.sval && v.data.sval[0] != '\0';
        case VAL_ARRAY: return v.data.array.len > 0;
        case VAL_NULL: return 0;
    }
    return 0;
}

static int values_equal(Value a, Value b) {
    if (a.type != b.type) return 0;
    switch (a.type) {
        case VAL_INT: return a.data.ival == b.data.ival;
        case VAL_BOOL: return a.data.bval == b.data.bval;
        case VAL_STR: return strcmp(a.data.sval, b.data.sval) == 0;
        case VAL_NULL: return 1;
        default: return 0;
    }
}

static void print_value(Value v) {
    switch (v.type) {
        case VAL_INT: printf("%lld", (long long)v.data.ival); break;
        case VAL_BOOL: printf("%s", v.data.bval ? "true" : "false"); break;
        case VAL_STR: printf("%s", v.data.sval); break;
        case VAL_ARRAY:
            printf("[");
            for (int i = 0; i < v.data.array.len; i++) {
                if (i > 0) printf(", ");
                print_value(v.data.array.items[i]);
            }
            printf("]");
            break;
        case VAL_NULL: printf("null"); break;
    }
}

void vm_init(VM *vm, Compiler *c) {
    vm->sp = 0; vm->frame_count = 0; vm->global_count = 0;
    vm->code = c->code; vm->code_count = c->code_count;
    vm->functions = c->functions; vm->func_count = c->func_count;
    vm->ip = 0;
}

int vm_run(VM *vm) {
    while (vm->ip < vm->code_count) {
        Instruction *ins = &vm->code[vm->ip++];
        switch (ins->op) {
            case BC_PUSH_INT: push(vm, make_int(ins->operand)); break;
            case BC_PUSH_STR: push(vm, make_str(ins->str_operand)); break;
            case BC_PUSH_BOOL: push(vm, make_bool((int)ins->operand)); break;
            case BC_LOAD_LOCAL: {
                int base = (vm->frame_count > 0) ? vm->frames[vm->frame_count-1].local_start : 0;
                push(vm, vm->stack[base + (int)ins->operand]);
                break;
            }
            case BC_STORE_LOCAL: {
                int base = (vm->frame_count > 0) ? vm->frames[vm->frame_count-1].local_start : 0;
                vm->stack[base + (int)ins->operand] = pop(vm);
                break;
            }
            case BC_LOAD_GLOBAL: {
                int idx = resolve_global(vm, ins->str_operand);
                if (idx < 0) { fprintf(stderr, "undefined variable '%s'\n", ins->str_operand); return -1; }
                push(vm, vm->globals[idx]);
                break;
            }
            case BC_STORE_GLOBAL: {
                int idx = resolve_global(vm, ins->str_operand);
                if (idx < 0) idx = add_global(vm, ins->str_operand);
                vm->globals[idx] = pop(vm);
                break;
            }
            case BC_ADD: {
                Value b = pop(vm); Value a = pop(vm);
                if (a.type == VAL_STR && b.type == VAL_STR) {
                    char *r = malloc(strlen(a.data.sval) + strlen(b.data.sval) + 1);
                    strcpy(r, a.data.sval); strcat(r, b.data.sval);
                    Value v; v.type = VAL_STR; v.data.sval = r; push(vm, v);
                } else { push(vm, make_int(value_to_int(a) + value_to_int(b))); }
                break;
            }
            case BC_SUB: { Value b = pop(vm); Value a = pop(vm);
                if (!value_is_integer_like(a) || !value_is_integer_like(b)) {
                    fprintf(stderr, "operator '-' expects integers\n");
                    return -1;
                }
                push(vm, make_int(value_to_int(a) - value_to_int(b))); break; }
            case BC_MUL: { Value b = pop(vm); Value a = pop(vm);
                if (!value_is_integer_like(a) || !value_is_integer_like(b)) {
                    fprintf(stderr, "operator '*' expects integers\n");
                    return -1;
                }
                push(vm, make_int(value_to_int(a) * value_to_int(b))); break; }
            case BC_DIV: { Value b = pop(vm); Value a = pop(vm);
                if (!value_is_integer_like(a) || !value_is_integer_like(b)) {
                    fprintf(stderr, "operator '/' expects integers\n");
                    return -1;
                }
                if (value_to_int(b) == 0) { fprintf(stderr, "division by zero\n"); return -1; }
                push(vm, make_int(value_to_int(a) / value_to_int(b))); break; }
            case BC_MOD: { Value b = pop(vm); Value a = pop(vm);
                if (!value_is_integer_like(a) || !value_is_integer_like(b)) {
                    fprintf(stderr, "operator '%%' expects integers\n");
                    return -1;
                }
                if (value_to_int(b) == 0) { fprintf(stderr, "modulo by zero\n"); return -1; }
                push(vm, make_int(value_to_int(a) % value_to_int(b))); break; }
            case BC_EQ: { Value b = pop(vm); Value a = pop(vm); push(vm, make_bool(values_equal(a, b))); break; }
            case BC_NEQ: { Value b = pop(vm); Value a = pop(vm); push(vm, make_bool(!values_equal(a, b))); break; }
            case BC_LT: { Value b = pop(vm); Value a = pop(vm); push(vm, make_bool(value_to_int(a) < value_to_int(b))); break; }
            case BC_GT: { Value b = pop(vm); Value a = pop(vm); push(vm, make_bool(value_to_int(a) > value_to_int(b))); break; }
            case BC_LEQ: { Value b = pop(vm); Value a = pop(vm); push(vm, make_bool(value_to_int(a) <= value_to_int(b))); break; }
            case BC_GEQ: { Value b = pop(vm); Value a = pop(vm); push(vm, make_bool(value_to_int(a) >= value_to_int(b))); break; }
            case BC_AND: { Value b = pop(vm); Value a = pop(vm); push(vm, make_bool(value_truthy(a) && value_truthy(b))); break; }
            case BC_OR: { Value b = pop(vm); Value a = pop(vm); push(vm, make_bool(value_truthy(a) || value_truthy(b))); break; }
            case BC_NOT: { Value a = pop(vm); push(vm, make_bool(!value_truthy(a))); break; }
            case BC_NEG: { Value a = pop(vm); push(vm, make_int(-value_to_int(a))); break; }
            case BC_JUMP: vm->ip = (int)ins->operand; break;
            case BC_JUMP_FALSE: { Value cond = pop(vm); if (!value_truthy(cond)) vm->ip = (int)ins->operand; break; }
            case BC_CALL: {
                int fi = (int)ins->operand;
                FuncInfo *func = &vm->functions[fi];
                if (vm->frame_count >= MAX_CALL_FRAMES) { fprintf(stderr, "call stack overflow\n"); return -1; }
                CallFrame *frame = &vm->frames[vm->frame_count++];
                frame->ip = vm->ip;
                frame->bp = vm->sp;
                frame->local_start = vm->sp - func->param_count;
                vm->ip = func->addr;
                break;
            }
            case BC_RET: {
                Value retval = pop(vm);
                if (vm->frame_count <= 0) { fprintf(stderr, "return outside function\n"); return -1; }
                CallFrame *frame = &vm->frames[--vm->frame_count];
                vm->sp = frame->local_start;
                vm->ip = frame->ip;
                push(vm, retval);
                break;
            }
            case BC_PRINT: { Value v = pop(vm); print_value(v); printf("\n"); break; }
            case BC_POP: pop(vm); break;
            case BC_PUSH_ARRAY: {
                int count = (int)ins->operand;
                Value arr; arr.type = VAL_ARRAY;
                arr.data.array.len = count;
                arr.data.array.items = malloc(count * sizeof(Value));
                for (int i = count - 1; i >= 0; i--) arr.data.array.items[i] = pop(vm);
                push(vm, arr); break;
            }
            case BC_INDEX: {
                Value idx = pop(vm); Value obj = pop(vm);
                if (obj.type != VAL_ARRAY) { fprintf(stderr, "cannot index non-array\n"); return -1; }
                int i = (int)value_to_int(idx);
                if (i < 0 || i >= obj.data.array.len) { fprintf(stderr, "index out of bounds: %d\n", i); return -1; }
                push(vm, obj.data.array.items[i]); break;
            }
            case BC_ARRAY_LEN: {
                Value arr = pop(vm);
                if (arr.type != VAL_ARRAY) { push(vm, make_int(0)); }
                else { push(vm, make_int(arr.data.array.len)); }
                break;
            }
            case BC_ARRAY_GET: {
                Value idx = pop(vm); Value arr = pop(vm);
                if (arr.type != VAL_ARRAY) { fprintf(stderr, "cannot index non-array\n"); return -1; }
                int i = (int)value_to_int(idx);
                if (i < 0 || i >= arr.data.array.len) { fprintf(stderr, "index out of bounds: %d\n", i); return -1; }
                push(vm, arr.data.array.items[i]); break;
            }
            case BC_HALT: return 0;
            default: fprintf(stderr, "unknown opcode %d\n", ins->op); return -1;
        }
    }
    return 0;
}
VMC_EOF

###############################################################################
# main.c
###############################################################################
cat > src/main.c << 'MAINC_EOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lexer.h"
#include "parser.h"
#include "codegen.h"
#include "vm.h"

static char *read_file(const char *path) {
    FILE *f = fopen(path, "r");
    if (!f) { fprintf(stderr, "cannot open file: %s\n", path); return NULL; }
    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    if (size > 0) {
        fseek(f, 0, SEEK_SET);
        char *buf = malloc(size + 1);
        if (!buf) { fclose(f); return NULL; }
        size_t rd = fread(buf, 1, size, f);
        buf[rd] = '\0';
        fclose(f);
        return buf;
    }
    fseek(f, 0, SEEK_SET);
    size_t cap = 4096, len = 0;
    char *buf = malloc(cap);
    if (!buf) { fclose(f); return NULL; }
    size_t rd;
    while ((rd = fread(buf + len, 1, cap - len - 1, f)) > 0) {
        len += rd;
        if (len + 1 >= cap) { cap *= 2; buf = realloc(buf, cap); }
    }
    buf[len] = '\0';
    fclose(f);
    return buf;
}

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: minicc <file.mini>\n"); return 1; }
    char *source = read_file(argv[1]);
    if (!source) return 1;

    Lexer lex;
    lexer_init(&lex, source);
    if (lexer_tokenize(&lex) < 0) { free(source); return 1; }

    Parser parser;
    parser_init(&parser, lex.tokens, lex.token_count);
    ASTNode *program = parse_program(&parser);
    if (parser.had_error) { free(source); ast_free_all(); return 1; }

    Compiler compiler;
    compiler_init(&compiler);
    if (compile(&compiler, program) < 0) { free(source); ast_free_all(); return 1; }

    VM vm;
    vm_init(&vm, &compiler);
    int result = vm_run(&vm);

    free(source);
    ast_free_all();
    return result;
}
MAINC_EOF

###############################################################################
# Makefile
###############################################################################
cat > Makefile << 'MAKEFILE_EOF'
CC = gcc
CFLAGS = -Wall -Wextra -std=c11 -g -D_GNU_SOURCE
SRCS = src/main.c src/lexer.c src/ast.c src/parser.c src/codegen.c src/vm.c
OBJS = $(SRCS:.c=.o)
TARGET = minicc

all: $(TARGET)

$(TARGET): $(OBJS)
	$(CC) $(CFLAGS) -o $@ $^

src/%.o: src/%.c
	$(CC) $(CFLAGS) -c -o $@ $<

clean:
	rm -f $(OBJS) $(TARGET)

.PHONY: all clean
MAKEFILE_EOF

# Build
make clean && make
