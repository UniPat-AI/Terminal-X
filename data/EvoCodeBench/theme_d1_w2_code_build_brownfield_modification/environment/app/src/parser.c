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
    if (current(p)->type == TOK_FN && p->tokens[p->pos + 1].type == TOK_LPAREN) {
        int line = current(p)->line;
        p->pos++; // skip 'fn'
        p->pos++; // skip '('
        ASTNode *n = ast_alloc(); n->type = NODE_CLOSURE; n->line = line;
        n->data.closure.param_count = 0;
        if (!check(p, TOK_RPAREN)) {
            strncpy(n->data.closure.params[n->data.closure.param_count++],
                    current(p)->text, MAX_IDENT_LEN - 1);
            p->pos++;
            while (match(p, TOK_COMMA)) {
                strncpy(n->data.closure.params[n->data.closure.param_count++],
                        current(p)->text, MAX_IDENT_LEN - 1);
                p->pos++;
            }
        }
        expect(p, TOK_RPAREN, "')'");
        n->data.closure.body = parse_block(p);
        return n;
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
    if (check(p, TOK_LBRACKET)) {
        p->pos++;
        ASTNode *idx = parse_expr(p);
        expect(p, TOK_RBRACKET, "']'");
        if (check(p, TOK_ASSIGN)) {
            p->pos++;
            ASTNode *val = parse_expr(p);
            int line = p->tokens[saved].line;
            ASTNode *obj = ast_alloc(); obj->type = NODE_IDENT; obj->line = line;
            strncpy(obj->data.ident, p->tokens[saved].text, MAX_IDENT_LEN - 1);
            ASTNode *n = ast_alloc(); n->type = NODE_INDEX_ASSIGN; n->line = line;
            n->data.index_assign.obj = obj;
            n->data.index_assign.index = idx;
            n->data.index_assign.value = val;
            return n;
        }
        p->pos = saved; return NULL;
    }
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
        if (check(p, TOK_IN) || check(p, TOK_OF)) {
            int is_of = check(p, TOK_OF);
            p->pos = saved; match(p, TOK_IDENT);
            char vname[MAX_IDENT_LEN];
            strncpy(vname, prev(p)->text, MAX_IDENT_LEN - 1); vname[MAX_IDENT_LEN-1] = '\0';
            p->pos++; // skip 'in' or 'of'
            ASTNode *iterable = parse_expr(p);
            expect(p, TOK_RPAREN, "')'");
            ASTNode *body = parse_block(p);
            ASTNode *n = ast_alloc(); n->line = line;
            n->type = is_of ? NODE_FOR_OF : NODE_FOR_IN;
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
