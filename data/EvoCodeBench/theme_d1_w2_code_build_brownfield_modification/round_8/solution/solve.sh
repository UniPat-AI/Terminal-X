#!/bin/bash
set -e
cd /app

###############################################################################
# Patch common.h - add TOK_DOTDOTDOT, new node types, new opcodes
###############################################################################
python3 << 'PYEOF'
with open('src/common.h') as f:
    s = f.read()

# 1. Add TOK_DOTDOTDOT after TOK_DOT
old = 'TOK_SEMICOLON, TOK_COMMA, TOK_COLON, TOK_DOT,'
new = 'TOK_SEMICOLON, TOK_COMMA, TOK_COLON, TOK_DOT, TOK_DOTDOTDOT,'
assert old in s, "FAIL: cannot find TOK_DOT for TOK_DOTDOTDOT insertion"
s = s.replace(old, new)

# 2. Add NODE_DESTRUCT_ARRAY, NODE_DESTRUCT_OBJECT, NODE_SPREAD
# Insert after NODE_DOT_ASSIGN but BEFORE NODE_THROW (added by round 7)
old = 'NODE_HASHMAP_LIT, NODE_DOT_ACCESS, NODE_DOT_ASSIGN, NODE_THROW, NODE_TRY_CATCH, NODE_METHOD_CALL'
new = 'NODE_HASHMAP_LIT, NODE_DOT_ACCESS, NODE_DOT_ASSIGN, NODE_DESTRUCT_ARRAY, NODE_DESTRUCT_OBJECT, NODE_SPREAD, NODE_THROW, NODE_TRY_CATCH, NODE_METHOD_CALL'
assert old in s, "FAIL: cannot find NodeType for new nodes"
s = s.replace(old, new)

# 3. Add destructuring and spread fields to ASTNode union (after dot_assign)
old_da = 'struct { struct ASTNode *obj; char field[MAX_IDENT_LEN]; struct ASTNode *value; } dot_assign;'
new_da = old_da + '''
        struct { char names[MAX_PARAMS][MAX_IDENT_LEN]; int name_count; int rest_index; struct ASTNode *init; } destruct_array;
        struct { char names[MAX_PARAMS][MAX_IDENT_LEN]; int name_count; struct ASTNode *init; } destruct_object;
        struct { struct ASTNode *operand; } spread;'''
assert old_da in s, "FAIL: cannot find dot_assign field in ASTNode"
s = s.replace(old_da, new_da)

# 4. Add has_rest_param to the func node AND closure node
old_func = 'char params[MAX_PARAMS][MAX_IDENT_LEN]; int param_count; struct ASTNode *body;'
new_func = 'char params[MAX_PARAMS][MAX_IDENT_LEN]; int param_count; int has_rest_param; struct ASTNode *body;'
# This appears in both func and closure definitions in the union
assert s.count(old_func) >= 1, "FAIL: cannot find params/param_count/body in func struct"
s = s.replace(old_func, new_func)

# 5. Add new opcodes
old_ops = 'BC_ITER_PREPARE, BC_METHOD_CALL, BC_MAKE_CELL, BC_LOAD_CELL, BC_STORE_CELL'
new_ops = 'BC_ITER_PREPARE, BC_METHOD_CALL, BC_MAKE_CELL, BC_LOAD_CELL, BC_STORE_CELL, BC_DESTRUCT_ARRAY, BC_DESTRUCT_OBJECT, BC_SPREAD_ARRAY, BC_COLLECT_REST, BC_CALL_SPREAD'
assert old_ops in s, "FAIL: cannot find opcode list for new opcodes"
s = s.replace(old_ops, new_ops)

with open('src/common.h', 'w') as f:
    f.write(s)
print('common.h patched successfully')
PYEOF

###############################################################################
# Patch codegen.h - add has_rest to FuncInfo struct
###############################################################################
python3 << 'PYEOF'
with open('src/codegen.h') as f:
    s = f.read()

old_fi = '''typedef struct {
    char name[MAX_IDENT_LEN];
    int addr;
    int param_count;
} FuncInfo;'''
new_fi = '''typedef struct {
    char name[MAX_IDENT_LEN];
    int addr;
    int param_count;
    int has_rest;
} FuncInfo;'''
assert old_fi in s, "FAIL: cannot find FuncInfo struct in codegen.h"
s = s.replace(old_fi, new_fi)

with open('src/codegen.h', 'w') as f:
    f.write(s)
print('codegen.h patched successfully')
PYEOF

###############################################################################
# Patch lexer.c - change '.' to check for '...'
###############################################################################
python3 << 'PYEOF'
with open('src/lexer.c') as f:
    s = f.read()

# Replace simple dot tokenization with check for ...
old_dot = "        case '.': type = TOK_DOT; break;"
new_dot = """        case '.':
            if (peek(lex)=='.' && lex->source[lex->pos+1]=='.') {
                advance(lex); advance(lex);
                type = TOK_DOTDOTDOT; strcpy(buf, "...");
            } else {
                type = TOK_DOT;
            }
            break;"""
assert old_dot in s, "FAIL: cannot find dot case in lexer"
s = s.replace(old_dot, new_dot)

with open('src/lexer.c', 'w') as f:
    f.write(s)
print('lexer.c patched successfully')
PYEOF

###############################################################################
# Patch parser.c - destructuring in let, spread in arrays/calls, rest params
###############################################################################
python3 << 'PYEOF'
with open('src/parser.c') as f:
    s = f.read()

# 1. Modify parse_stmt's let handling to detect [ and { for destructuring
old_let = '''    if (match(p, TOK_LET)) {
        int line = prev(p)->line;
        expect(p, TOK_IDENT, "identifier");
        char name[MAX_IDENT_LEN];
        strncpy(name, prev(p)->text, MAX_IDENT_LEN - 1); name[MAX_IDENT_LEN-1] = '\\0';
        expect(p, TOK_ASSIGN, "'='");
        ASTNode *init = parse_expr(p);
        expect(p, TOK_SEMICOLON, "';'");
        ASTNode *n = ast_alloc(); n->type = NODE_LET; n->line = line;
        strncpy(n->data.let.name, name, MAX_IDENT_LEN - 1);
        n->data.let.init = init; return n;
    }'''

new_let = '''    if (match(p, TOK_LET)) {
        int line = prev(p)->line;
        if (check(p, TOK_LBRACKET)) {
            p->pos++;
            ASTNode *n = ast_alloc(); n->type = NODE_DESTRUCT_ARRAY; n->line = line;
            n->data.destruct_array.name_count = 0;
            n->data.destruct_array.rest_index = -1;
            while (!check(p, TOK_RBRACKET) && !check(p, TOK_EOF)) {
                if (check(p, TOK_DOTDOTDOT)) {
                    p->pos++;
                    n->data.destruct_array.rest_index = n->data.destruct_array.name_count;
                    expect(p, TOK_IDENT, "identifier after ...");
                    strncpy(n->data.destruct_array.names[n->data.destruct_array.name_count],
                            prev(p)->text, MAX_IDENT_LEN - 1);
                    n->data.destruct_array.name_count++;
                    break;
                }
                expect(p, TOK_IDENT, "identifier");
                strncpy(n->data.destruct_array.names[n->data.destruct_array.name_count],
                        prev(p)->text, MAX_IDENT_LEN - 1);
                n->data.destruct_array.name_count++;
                if (!check(p, TOK_RBRACKET)) match(p, TOK_COMMA);
            }
            expect(p, TOK_RBRACKET, "']'");
            expect(p, TOK_ASSIGN, "'='");
            n->data.destruct_array.init = parse_expr(p);
            expect(p, TOK_SEMICOLON, "';'");
            return n;
        }
        if (check(p, TOK_LBRACE)) {
            p->pos++;
            ASTNode *n = ast_alloc(); n->type = NODE_DESTRUCT_OBJECT; n->line = line;
            n->data.destruct_object.name_count = 0;
            while (!check(p, TOK_RBRACE) && !check(p, TOK_EOF)) {
                expect(p, TOK_IDENT, "identifier");
                strncpy(n->data.destruct_object.names[n->data.destruct_object.name_count],
                        prev(p)->text, MAX_IDENT_LEN - 1);
                n->data.destruct_object.name_count++;
                if (!check(p, TOK_RBRACE)) match(p, TOK_COMMA);
            }
            expect(p, TOK_RBRACE, "'}'");
            expect(p, TOK_ASSIGN, "'='");
            n->data.destruct_object.init = parse_expr(p);
            expect(p, TOK_SEMICOLON, "';'");
            return n;
        }
        expect(p, TOK_IDENT, "identifier");
        char name[MAX_IDENT_LEN];
        strncpy(name, prev(p)->text, MAX_IDENT_LEN - 1); name[MAX_IDENT_LEN-1] = '\\0';
        expect(p, TOK_ASSIGN, "'='");
        ASTNode *init = parse_expr(p);
        expect(p, TOK_SEMICOLON, "';'");
        ASTNode *n = ast_alloc(); n->type = NODE_LET; n->line = line;
        strncpy(n->data.let.name, name, MAX_IDENT_LEN - 1);
        n->data.let.init = init; return n;
    }'''

assert old_let in s, "FAIL: cannot find let handler in parse_stmt"
s = s.replace(old_let, new_let)

# 2. Modify array literal parsing to support spread elements
# This is inside parse_primary, the array literal section
old_array_parse = '''        if (!check(p, TOK_RBRACKET)) {
            do { nodelist_push(&n->data.array_lit.elems, parse_expr(p)); } while (match(p, TOK_COMMA));
        }
        expect(p, TOK_RBRACKET, "']'"); return n;'''

new_array_parse = '''        if (!check(p, TOK_RBRACKET)) {
            do {
                if (check(p, TOK_DOTDOTDOT)) {
                    int sl = current(p)->line;
                    p->pos++;
                    ASTNode *sp = ast_alloc(); sp->type = NODE_SPREAD; sp->line = sl;
                    sp->data.spread.operand = parse_expr(p);
                    nodelist_push(&n->data.array_lit.elems, sp);
                } else {
                    nodelist_push(&n->data.array_lit.elems, parse_expr(p));
                }
            } while (match(p, TOK_COMMA));
        }
        expect(p, TOK_RBRACKET, "']'"); return n;'''

assert old_array_parse in s, "FAIL: cannot find array literal parse code"
s = s.replace(old_array_parse, new_array_parse)

# 3. Modify function definition to support rest parameter
# There are TWO fn param parsing blocks:
# a) in parse_stmt's TOK_FN handler
# b) the closure params in parse_primary (doesn't need rest for this round)
# We only change the fn handler.

old_fn_params = '''        n->data.func.param_count = 0;
        if (!check(p, TOK_RPAREN)) {
            do {
                expect(p, TOK_IDENT, "parameter name");
                strncpy(n->data.func.params[n->data.func.param_count],
                        prev(p)->text, MAX_IDENT_LEN - 1);
                n->data.func.param_count++;
            } while (match(p, TOK_COMMA));
        }
        expect(p, TOK_RPAREN, "')'");'''

new_fn_params = '''        n->data.func.param_count = 0;
        n->data.func.has_rest_param = 0;
        if (!check(p, TOK_RPAREN)) {
            do {
                if (check(p, TOK_DOTDOTDOT)) {
                    p->pos++;
                    n->data.func.has_rest_param = 1;
                    expect(p, TOK_IDENT, "parameter name after ...");
                    strncpy(n->data.func.params[n->data.func.param_count],
                            prev(p)->text, MAX_IDENT_LEN - 1);
                    n->data.func.param_count++;
                    break;
                }
                expect(p, TOK_IDENT, "parameter name");
                strncpy(n->data.func.params[n->data.func.param_count],
                        prev(p)->text, MAX_IDENT_LEN - 1);
                n->data.func.param_count++;
            } while (match(p, TOK_COMMA));
        }
        expect(p, TOK_RPAREN, "')'");'''

assert old_fn_params in s, "FAIL: cannot find fn param parsing"
s = s.replace(old_fn_params, new_fn_params)

# 4. Modify function call parsing to support spread arguments
old_call_args = '''            if (!check(p, TOK_RPAREN)) {
                do { nodelist_push(&n->data.call.args, parse_expr(p)); } while (match(p, TOK_COMMA));
            }
            expect(p, TOK_RPAREN, "')'"); return n;'''

new_call_args = '''            if (!check(p, TOK_RPAREN)) {
                do {
                    if (check(p, TOK_DOTDOTDOT)) {
                        int sl = current(p)->line;
                        p->pos++;
                        ASTNode *sp = ast_alloc(); sp->type = NODE_SPREAD; sp->line = sl;
                        sp->data.spread.operand = parse_expr(p);
                        nodelist_push(&n->data.call.args, sp);
                    } else {
                        nodelist_push(&n->data.call.args, parse_expr(p));
                    }
                } while (match(p, TOK_COMMA));
            }
            expect(p, TOK_RPAREN, "')'"); return n;'''

assert old_call_args in s, "FAIL: cannot find call args parsing"
s = s.replace(old_call_args, new_call_args)

with open('src/parser.c', 'w') as f:
    f.write(s)
print('parser.c patched successfully')
PYEOF

###############################################################################
# Patch codegen.c - compile destructuring, spread in arrays, rest params,
#                   spread in calls
###############################################################################
python3 << 'PYEOF'
with open('src/codegen.c') as f:
    s = f.read()

# 1. Add NODE_DESTRUCT_ARRAY and NODE_DESTRUCT_OBJECT handling in compile_node
# Insert after NODE_LET case
old_let_case = '''        case NODE_LET: {
            int slot = add_local(c, node->data.let.name);
            if (slot < 0) return -1;
            compile_expr(c, node->data.let.init);
            break;
        }'''

new_let_case = '''        case NODE_LET: {
            int slot = add_local(c, node->data.let.name);
            if (slot < 0) return -1;
            compile_expr(c, node->data.let.init);
            break;
        }
        case NODE_DESTRUCT_ARRAY: {
            compile_expr(c, node->data.destruct_array.init);
            int nc = node->data.destruct_array.name_count;
            int rest_idx = node->data.destruct_array.rest_index;
            emit(c, BC_DESTRUCT_ARRAY, nc, NULL);
            {
                char info[64];
                sprintf(info, "%d", rest_idx);
                c->code[c->code_count - 1].str_operand = strdup(info);
            }
            for (int i = 0; i < nc; i++) {
                add_local(c, node->data.destruct_array.names[i]);
            }
            break;
        }
        case NODE_DESTRUCT_OBJECT: {
            compile_expr(c, node->data.destruct_object.init);
            int nc = node->data.destruct_object.name_count;
            char *names_str = malloc(nc * MAX_IDENT_LEN);
            names_str[0] = '\\0';
            for (int i = 0; i < nc; i++) {
                if (i > 0) strcat(names_str, ",");
                strcat(names_str, node->data.destruct_object.names[i]);
            }
            emit(c, BC_DESTRUCT_OBJECT, nc, names_str);
            for (int i = 0; i < nc; i++) {
                add_local(c, node->data.destruct_object.names[i]);
            }
            break;
        }'''

assert old_let_case in s, "FAIL: cannot find NODE_LET case in compile_node"
s = s.replace(old_let_case, new_let_case)

# 2. Modify NODE_ARRAY_LIT compilation to handle spread elements
old_array_lit = '''        case NODE_ARRAY_LIT:
            for (int i = 0; i < node->data.array_lit.elems.count; i++)
                compile_expr(c, node->data.array_lit.elems.items[i]);
            emit(c, BC_PUSH_ARRAY, node->data.array_lit.elems.count, NULL); break;'''

new_array_lit = '''        case NODE_ARRAY_LIT: {
            int has_spread = 0;
            for (int i = 0; i < node->data.array_lit.elems.count; i++) {
                if (node->data.array_lit.elems.items[i]->type == NODE_SPREAD) has_spread = 1;
            }
            if (!has_spread) {
                for (int i = 0; i < node->data.array_lit.elems.count; i++)
                    compile_expr(c, node->data.array_lit.elems.items[i]);
                emit(c, BC_PUSH_ARRAY, node->data.array_lit.elems.count, NULL);
            } else {
                emit(c, BC_PUSH_ARRAY, 0, NULL);
                for (int i = 0; i < node->data.array_lit.elems.count; i++) {
                    ASTNode *elem = node->data.array_lit.elems.items[i];
                    if (elem->type == NODE_SPREAD) {
                        compile_expr(c, elem->data.spread.operand);
                        emit(c, BC_SPREAD_ARRAY, 0, NULL);
                    } else {
                        compile_expr(c, elem);
                        emit(c, BC_PUSH_ELEM, 0, NULL);
                    }
                }
            }
            break;
        }'''

assert old_array_lit in s, "FAIL: cannot find NODE_ARRAY_LIT case in compile_expr"
s = s.replace(old_array_lit, new_array_lit)

# 3. Modify NODE_FUNC compilation to handle rest parameter
# Store has_rest in FuncInfo, and emit BC_COLLECT_REST after param locals
old_func_fi = '''            FuncInfo *fi = &c->functions[c->func_count];
            strncpy(fi->name, node->data.func.name, MAX_IDENT_LEN - 1);
            fi->addr = c->code_count;
            fi->param_count = node->data.func.param_count;
            c->func_count++;'''

new_func_fi = '''            FuncInfo *fi = &c->functions[c->func_count];
            strncpy(fi->name, node->data.func.name, MAX_IDENT_LEN - 1);
            fi->addr = c->code_count;
            fi->param_count = node->data.func.param_count;
            fi->has_rest = node->data.func.has_rest_param;
            c->func_count++;'''

assert old_func_fi in s, "FAIL: cannot find FuncInfo setup in NODE_FUNC"
s = s.replace(old_func_fi, new_func_fi)

# Add BC_COLLECT_REST emission after params are added as locals
old_func_params = '''            for (int i = 0; i < node->data.func.param_count; i++)
                add_local(c, node->data.func.params[i]);

            compile_node(c, node->data.func.body);'''

new_func_params = '''            for (int i = 0; i < node->data.func.param_count; i++)
                add_local(c, node->data.func.params[i]);

            if (node->data.func.has_rest_param) {
                emit(c, BC_COLLECT_REST, node->data.func.param_count - 1, NULL);
            }

            compile_node(c, node->data.func.body);'''

assert old_func_params in s, "FAIL: cannot find func param locals in NODE_FUNC"
s = s.replace(old_func_params, new_func_params)

# 4. Handle NODE_CALL with spread arguments
# When a call has any spread arg, we build an args array and use BC_CALL_SPREAD
# Insert the spread check at the beginning of NODE_CALL before builtins
old_call_start = '''        case NODE_CALL: {
            // Builtin: keys(obj)'''

new_call_start = '''        case NODE_CALL: {
            {
                int call_has_spread = 0;
                for (int i = 0; i < node->data.call.args.count; i++) {
                    if (node->data.call.args.items[i]->type == NODE_SPREAD) { call_has_spread = 1; break; }
                }
                if (call_has_spread) {
                    // Build a flat args array
                    emit(c, BC_PUSH_ARRAY, 0, NULL);
                    for (int i = 0; i < node->data.call.args.count; i++) {
                        ASTNode *arg = node->data.call.args.items[i];
                        if (arg->type == NODE_SPREAD) {
                            compile_expr(c, arg->data.spread.operand);
                            emit(c, BC_SPREAD_ARRAY, 0, NULL);
                        } else {
                            compile_expr(c, arg);
                            emit(c, BC_PUSH_ELEM, 0, NULL);
                        }
                    }
                    // Now args array is on top of stack
                    int local_slot = resolve_local(c, node->data.call.name);
                    if (local_slot >= 0) {
                        emit(c, BC_LOAD_LOCAL, local_slot, NULL);
                        emit(c, BC_CALL_SPREAD, 1, NULL);  // 1 = closure mode
                    } else {
                        int fi = find_function(c, node->data.call.name);
                        if (fi >= 0) {
                            char buf[16];
                            sprintf(buf, "%d", fi);
                            emit(c, BC_CALL_SPREAD, 0, strdup(buf));  // 0 = named func mode
                        } else {
                            emit(c, BC_LOAD_GLOBAL, 0, strdup(node->data.call.name));
                            emit(c, BC_CALL_SPREAD, 1, NULL);  // 1 = closure mode
                        }
                    }
                    break;
                }
            }
            // Builtin: keys(obj)'''

assert old_call_start in s, "FAIL: cannot find NODE_CALL start for spread insertion"
s = s.replace(old_call_start, new_call_start)

# 5. For non-spread calls to functions with rest params, emit actual arg count
# We need to change the regular call path to include arg count info
# Find: emit(c, BC_CALL, fi, NULL); in the named function path
# The named function call is:
#   int fi = find_function(c, node->data.call.name);
#   if (fi >= 0) {
#       for (int i = 0; ...) compile_expr(...);
#       emit(c, BC_CALL, fi, NULL);
#       break;
#   }
# We change BC_CALL to also pass actual arg count in str_operand

old_named_call = '''            // Try as a named function
            int fi = find_function(c, node->data.call.name);
            if (fi >= 0) {
                for (int i = 0; i < node->data.call.args.count; i++)
                    compile_expr(c, node->data.call.args.items[i]);
                emit(c, BC_CALL, fi, NULL);
                break;
            }'''

new_named_call = '''            // Try as a named function
            int fi = find_function(c, node->data.call.name);
            if (fi >= 0) {
                for (int i = 0; i < node->data.call.args.count; i++)
                    compile_expr(c, node->data.call.args.items[i]);
                {
                    char buf[16];
                    sprintf(buf, "%d", node->data.call.args.count);
                    emit(c, BC_CALL, fi, strdup(buf));
                }
                break;
            }'''

assert old_named_call in s, "FAIL: cannot find named function call path"
s = s.replace(old_named_call, new_named_call)

with open('src/codegen.c', 'w') as f:
    f.write(s)
print('codegen.c patched successfully')
PYEOF

###############################################################################
# Patch codegen.h - initialize has_rest in compiler_init
###############################################################################
python3 << 'PYEOF'
with open('src/codegen.c') as f:
    s = f.read()

# Make sure compiler_init zeros out functions (which includes has_rest)
# The existing compiler_init does: c->func_count = 0;
# We should also zero the functions array or at least has_rest fields
# Actually memset is already done implicitly by the compile since functions
# are only accessed up to func_count. But has_rest needs to be 0 by default
# for functions added without the round 8 patch. Let's add memset.
old_init = '''void compiler_init(Compiler *c) {
    c->code_count = 0; c->local_count = 0; c->scope_depth = 0;
    c->func_count = 0; c->in_function = 0;
    loop_id_counter = 0; loop_sp = 0;
}'''

new_init = '''void compiler_init(Compiler *c) {
    c->code_count = 0; c->local_count = 0; c->scope_depth = 0;
    c->func_count = 0; c->in_function = 0;
    memset(c->functions, 0, sizeof(c->functions));
    loop_id_counter = 0; loop_sp = 0;
}'''

assert old_init in s, "FAIL: cannot find compiler_init"
s = s.replace(old_init, new_init)

with open('src/codegen.c', 'w') as f:
    f.write(s)
print('codegen.c compiler_init patched')
PYEOF

###############################################################################
# Patch vm.c - implement new opcodes: BC_DESTRUCT_ARRAY, BC_DESTRUCT_OBJECT,
#              BC_SPREAD_ARRAY, BC_COLLECT_REST, BC_CALL_SPREAD
#              Also fix BC_CALL for rest params (use actual arg count)
###############################################################################
python3 << 'PYEOF'
with open('src/vm.c') as f:
    s = f.read()

# 1. Modify BC_CALL to use actual arg count from str_operand when available
# This is critical for rest parameters: when caller pushes more args than formal
# params, we need local_start to cover ALL actual args, not just param_count.
old_bc_call = '''            case BC_CALL: {
                int fi = (int)ins->operand;
                FuncInfo *func = &vm->functions[fi];
                if (vm->frame_count >= MAX_CALL_FRAMES) { fprintf(stderr, "call stack overflow\\n"); return -1; }
                CallFrame *frame = &vm->frames[vm->frame_count++];
                frame->ip = vm->ip;
                frame->bp = vm->sp;
                frame->local_start = vm->sp - func->param_count;
                vm->ip = func->addr;
                break;
            }'''

new_bc_call = '''            case BC_CALL: {
                int fi = (int)ins->operand;
                FuncInfo *func = &vm->functions[fi];
                if (vm->frame_count >= MAX_CALL_FRAMES) { fprintf(stderr, "call stack overflow\\n"); return -1; }
                CallFrame *frame = &vm->frames[vm->frame_count++];
                frame->ip = vm->ip;
                frame->bp = vm->sp;
                int actual_argc = func->param_count;
                if (ins->str_operand) actual_argc = atoi(ins->str_operand);
                frame->local_start = vm->sp - actual_argc;
                vm->ip = func->addr;
                break;
            }'''

assert old_bc_call in s, "FAIL: cannot find BC_CALL in vm.c"
s = s.replace(old_bc_call, new_bc_call)

# 2. Add new opcodes before BC_HALT
old_halt = '            case BC_HALT: return 0;'

new_opcodes = '''            case BC_DESTRUCT_ARRAY: {
                int name_count = (int)ins->operand;
                int rest_index = -1;
                if (ins->str_operand) rest_index = atoi(ins->str_operand);
                Value arr = pop(vm);
                if (rest_index < 0) {
                    // No rest element: push name_count values
                    for (int i = 0; i < name_count; i++) {
                        if (arr.type == VAL_ARRAY && i < arr.data.array.len) {
                            push(vm, arr.data.array.items[i]);
                        } else {
                            Value null_val; null_val.type = VAL_NULL;
                            push(vm, null_val);
                        }
                    }
                } else {
                    // Has rest: push rest_index normal values, then rest array
                    for (int i = 0; i < rest_index; i++) {
                        if (arr.type == VAL_ARRAY && i < arr.data.array.len) {
                            push(vm, arr.data.array.items[i]);
                        } else {
                            Value null_val; null_val.type = VAL_NULL;
                            push(vm, null_val);
                        }
                    }
                    // Build rest array from rest_index to end
                    Value rest_arr;
                    rest_arr.type = VAL_ARRAY;
                    int total = (arr.type == VAL_ARRAY) ? arr.data.array.len : 0;
                    int rest_len = (total > rest_index) ? total - rest_index : 0;
                    rest_arr.data.array.len = rest_len;
                    if (rest_len > 0) {
                        rest_arr.data.array.items = malloc(rest_len * sizeof(Value));
                        for (int i = 0; i < rest_len; i++) {
                            rest_arr.data.array.items[i] = arr.data.array.items[rest_index + i];
                        }
                    } else {
                        rest_arr.data.array.items = malloc(1 * sizeof(Value));
                    }
                    push(vm, rest_arr);
                }
                break;
            }
            case BC_DESTRUCT_OBJECT: {
                int name_count = (int)ins->operand;
                char *names_str = ins->str_operand;
                Value hm = pop(vm);
                // Parse comma-separated names
                char names_copy[4096];
                strncpy(names_copy, names_str, 4095);
                names_copy[4095] = '\\0';
                char *save_ptr = NULL;
                char *tok = strtok_r(names_copy, ",", &save_ptr);
                for (int i = 0; i < name_count; i++) {
                    if (hm.type == VAL_HASHMAP && tok) {
                        push(vm, hashmap_get(&hm, tok));
                    } else {
                        Value null_val; null_val.type = VAL_NULL;
                        push(vm, null_val);
                    }
                    tok = strtok_r(NULL, ",", &save_ptr);
                }
                break;
            }
            case BC_SPREAD_ARRAY: {
                // Pop src array and dest array, extend dest with src elements
                Value src = pop(vm);
                Value dest = pop(vm);
                if (src.type != VAL_ARRAY) {
                    fprintf(stderr, "spread requires an array\\n");
                    return -1;
                }
                if (dest.type != VAL_ARRAY) {
                    fprintf(stderr, "spread target must be array\\n");
                    return -1;
                }
                int new_len = dest.data.array.len + src.data.array.len;
                dest.data.array.items = realloc(dest.data.array.items, (new_len > 0 ? new_len : 1) * sizeof(Value));
                for (int i = 0; i < src.data.array.len; i++) {
                    dest.data.array.items[dest.data.array.len + i] = src.data.array.items[i];
                }
                dest.data.array.len = new_len;
                push(vm, dest);
                break;
            }
            case BC_COLLECT_REST: {
                // Collects extra args into a rest array for the last parameter
                // operand = number of non-rest params
                int normal_params = (int)ins->operand;
                int base = (vm->frame_count > 0) ? vm->frames[vm->frame_count-1].local_start : 0;
                int total_on_stack = vm->sp - base;
                // total_on_stack includes all actual args pushed by the caller
                // We want: slots 0..normal_params-1 = normal params
                //          slot normal_params = rest array built from remaining
                int rest_count = total_on_stack - normal_params;
                if (rest_count < 0) rest_count = 0;
                Value rest_arr;
                rest_arr.type = VAL_ARRAY;
                rest_arr.data.array.len = rest_count;
                if (rest_count > 0) {
                    rest_arr.data.array.items = malloc(rest_count * sizeof(Value));
                    int rest_start = base + normal_params;
                    for (int i = 0; i < rest_count; i++) {
                        rest_arr.data.array.items[i] = vm->stack[rest_start + i];
                    }
                } else {
                    rest_arr.data.array.items = malloc(1 * sizeof(Value));
                }
                // Collapse: set sp to base + normal_params + 1 (the rest slot)
                vm->sp = base + normal_params + 1;
                vm->stack[base + normal_params] = rest_arr;
                break;
            }
            case BC_CALL_SPREAD: {
                // operand: 0 = named function (func_idx in str_operand)
                //          1 = closure (closure value is above args_array on stack)
                int is_closure = (int)ins->operand;
                Value closure_val;
                Value args_arr;
                int func_idx = -1;
                if (is_closure) {
                    closure_val = pop(vm);
                    args_arr = pop(vm);
                    if (closure_val.type != VAL_CLOSURE) {
                        fprintf(stderr, "attempt to call non-closure with spread\\n");
                        return -1;
                    }
                    func_idx = closure_val.data.closure.func_index;
                } else {
                    args_arr = pop(vm);
                    func_idx = atoi(ins->str_operand);
                }
                if (args_arr.type != VAL_ARRAY) {
                    fprintf(stderr, "spread call requires array of args\\n");
                    return -1;
                }
                int argc = args_arr.data.array.len;
                if (is_closure) {
                    int n_captures = closure_val.data.closure.capture_count;
                    for (int i = 0; i < n_captures; i++) {
                        push(vm, closure_val.data.closure.captures[i]);
                    }
                    for (int i = 0; i < argc; i++) {
                        push(vm, args_arr.data.array.items[i]);
                    }
                    if (vm->frame_count >= MAX_CALL_FRAMES) {
                        fprintf(stderr, "call stack overflow\\n");
                        return -1;
                    }
                    FuncInfo *func = &vm->functions[func_idx];
                    CallFrame *frame = &vm->frames[vm->frame_count++];
                    frame->ip = vm->ip;
                    frame->bp = vm->sp;
                    frame->local_start = vm->sp - n_captures - argc;
                    vm->ip = func->addr;
                } else {
                    for (int i = 0; i < argc; i++) {
                        push(vm, args_arr.data.array.items[i]);
                    }
                    if (vm->frame_count >= MAX_CALL_FRAMES) {
                        fprintf(stderr, "call stack overflow\\n");
                        return -1;
                    }
                    FuncInfo *func = &vm->functions[func_idx];
                    CallFrame *frame = &vm->frames[vm->frame_count++];
                    frame->ip = vm->ip;
                    frame->bp = vm->sp;
                    frame->local_start = vm->sp - argc;
                    vm->ip = func->addr;
                }
                break;
            }
            case BC_HALT: return 0;'''

assert old_halt in s, "FAIL: cannot find BC_HALT in vm.c"
s = s.replace(old_halt, new_opcodes)

with open('src/vm.c', 'w') as f:
    f.write(s)
print('vm.c patched successfully')
PYEOF

###############################################################################
# Build and verify
###############################################################################
make clean && make && echo "Build successful"
