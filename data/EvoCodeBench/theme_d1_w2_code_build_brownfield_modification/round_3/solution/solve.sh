#!/bin/bash
set -e
cd /app

###############################################################################
# Patch common.h - add TOK_OF and NODE_FOR_OF
###############################################################################
python3 << 'PYEOF'
with open('src/common.h') as f:
    s = f.read()

# Add TOK_OF after TOK_IN
s = s.replace('TOK_FOR, TOK_IN, TOK_BREAK, TOK_CONTINUE,',
              'TOK_FOR, TOK_IN, TOK_OF, TOK_BREAK, TOK_CONTINUE,')

# Add NODE_FOR_OF after NODE_FOR_IN
s = s.replace('NODE_FOR, NODE_FOR_IN, NODE_BREAK, NODE_CONTINUE,',
              'NODE_FOR, NODE_FOR_IN, NODE_FOR_OF, NODE_BREAK, NODE_CONTINUE,')

with open('src/common.h', 'w') as f:
    f.write(s)
print('common.h patched')
PYEOF

###############################################################################
# Patch lexer.c - add "of" keyword
###############################################################################
python3 << 'PYEOF'
with open('src/lexer.c') as f:
    s = f.read()

s = s.replace(
    'else if (strcmp(buf, "in") == 0)       type = TOK_IN;',
    'else if (strcmp(buf, "in") == 0)       type = TOK_IN;\n    else if (strcmp(buf, "of") == 0)       type = TOK_OF;'
)

with open('src/lexer.c', 'w') as f:
    f.write(s)
print('lexer.c patched')
PYEOF

###############################################################################
# Patch parser.c - handle for..of in addition to for..in
###############################################################################
python3 << 'PYEOF'
with open('src/parser.c') as f:
    s = f.read()

# Replace the for..in parsing to also check for TOK_OF
old_forin = '''    if (check(p, TOK_IDENT)) {
        int saved = p->pos;
        p->pos++;
        if (check(p, TOK_IN)) {
            p->pos = saved; match(p, TOK_IDENT);
            char vname[MAX_IDENT_LEN];
            strncpy(vname, prev(p)->text, MAX_IDENT_LEN - 1); vname[MAX_IDENT_LEN-1] = '\\0';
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
    }'''

new_forin = '''    if (check(p, TOK_IDENT)) {
        int saved = p->pos;
        p->pos++;
        if (check(p, TOK_IN) || check(p, TOK_OF)) {
            int is_of = check(p, TOK_OF);
            p->pos = saved; match(p, TOK_IDENT);
            char vname[MAX_IDENT_LEN];
            strncpy(vname, prev(p)->text, MAX_IDENT_LEN - 1); vname[MAX_IDENT_LEN-1] = '\\0';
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
    }'''

s = s.replace(old_forin, new_forin)

with open('src/parser.c', 'w') as f:
    f.write(s)
print('parser.c patched')
PYEOF

###############################################################################
# Patch codegen.c - NODE_FOR_IN iterates indices, add NODE_FOR_OF for values
###############################################################################
python3 << 'PYEOF'
with open('src/codegen.c') as f:
    s = f.read()

# Current NODE_FOR_IN iterates values. Change it to iterate indices.
# And add NODE_FOR_OF that iterates values (old behavior).
old_for_in = '''        case NODE_FOR_IN: {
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
        }'''

# New NODE_FOR_IN: iterates INDICES (var = 0, 1, 2, ...)
# New NODE_FOR_OF: iterates VALUES (var = arr[0], arr[1], ...) - old behavior
new_for_in = '''        case NODE_FOR_IN: {
            int old_lc = c->local_count;
            c->scope_depth++;

            int arr_slot = add_local(c, "__forin_arr");
            compile_expr(c, node->data.for_in.iterable);

            int var_slot = add_local(c, node->data.for_in.var_name);
            emit(c, BC_PUSH_INT, 0, NULL);

            push_loop(c->local_count);
            int lid = current_loop_id();
            int64_t break_sent = -(10000 + lid);
            int64_t cont_sent  = -(20000 + lid);

            int cond_addr = c->code_count;
            emit(c, BC_LOAD_LOCAL, var_slot, NULL);
            emit(c, BC_LOAD_LOCAL, arr_slot, NULL);
            emit(c, BC_ARRAY_LEN, 0, NULL);
            emit(c, BC_LT, 0, NULL);
            int jf = emit(c, BC_JUMP_FALSE, 0, NULL);

            int body_start = c->code_count;
            compile_node(c, node->data.for_in.body);

            int step_addr = c->code_count;
            emit(c, BC_LOAD_LOCAL, var_slot, NULL);
            emit(c, BC_PUSH_INT, 1, NULL);
            emit(c, BC_ADD, 0, NULL);
            emit(c, BC_STORE_LOCAL, var_slot, NULL);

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
        case NODE_FOR_OF: {
            int old_lc = c->local_count;
            c->scope_depth++;

            int arr_slot = add_local(c, "__forof_arr");
            compile_expr(c, node->data.for_in.iterable);

            int idx_slot = add_local(c, "__forof_idx");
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
        }'''

s = s.replace(old_for_in, new_for_in)

with open('src/codegen.c', 'w') as f:
    f.write(s)
print('codegen.c patched')
PYEOF

###############################################################################
# Patch vm.c - fix BC_ADD for string coercion, fix comparisons for strings
###############################################################################
python3 << 'PYEOF'
with open('src/vm.c') as f:
    s = f.read()

# 1. Fix BC_ADD to handle mixed string/int coercion
old_add = '''            case BC_ADD: {
                Value b = pop(vm); Value a = pop(vm);
                if (a.type == VAL_STR && b.type == VAL_STR) {
                    char *r = malloc(strlen(a.data.sval) + strlen(b.data.sval) + 1);
                    strcpy(r, a.data.sval); strcat(r, b.data.sval);
                    Value v; v.type = VAL_STR; v.data.sval = r; push(vm, v);
                } else { push(vm, make_int(value_to_int(a) + value_to_int(b))); }
                break;
            }'''

new_add = '''            case BC_ADD: {
                Value b = pop(vm); Value a = pop(vm);
                if (a.type == VAL_STR || b.type == VAL_STR) {
                    char sa[64], sb[64];
                    const char *as, *bs;
                    if (a.type == VAL_STR) as = a.data.sval;
                    else if (a.type == VAL_INT) { sprintf(sa, "%lld", (long long)a.data.ival); as = sa; }
                    else if (a.type == VAL_BOOL) { as = a.data.bval ? "true" : "false"; }
                    else { as = "null"; }
                    if (b.type == VAL_STR) bs = b.data.sval;
                    else if (b.type == VAL_INT) { sprintf(sb, "%lld", (long long)b.data.ival); bs = sb; }
                    else if (b.type == VAL_BOOL) { bs = b.data.bval ? "true" : "false"; }
                    else { bs = "null"; }
                    char *r = malloc(strlen(as) + strlen(bs) + 1);
                    strcpy(r, as); strcat(r, bs);
                    Value v; v.type = VAL_STR; v.data.sval = r; push(vm, v);
                } else { push(vm, make_int(value_to_int(a) + value_to_int(b))); }
                break;
            }'''

s = s.replace(old_add, new_add)

# 2. Fix BC_LT, BC_GT, BC_LEQ, BC_GEQ to handle string comparison
old_lt = '            case BC_LT: { Value b = pop(vm); Value a = pop(vm); push(vm, make_bool(value_to_int(a) < value_to_int(b))); break; }'
new_lt = '''            case BC_LT: { Value b = pop(vm); Value a = pop(vm);
                if (a.type == VAL_STR && b.type == VAL_STR) push(vm, make_bool(strcmp(a.data.sval, b.data.sval) < 0));
                else push(vm, make_bool(value_to_int(a) < value_to_int(b))); break; }'''

old_gt = '            case BC_GT: { Value b = pop(vm); Value a = pop(vm); push(vm, make_bool(value_to_int(a) > value_to_int(b))); break; }'
new_gt = '''            case BC_GT: { Value b = pop(vm); Value a = pop(vm);
                if (a.type == VAL_STR && b.type == VAL_STR) push(vm, make_bool(strcmp(a.data.sval, b.data.sval) > 0));
                else push(vm, make_bool(value_to_int(a) > value_to_int(b))); break; }'''

old_leq = '            case BC_LEQ: { Value b = pop(vm); Value a = pop(vm); push(vm, make_bool(value_to_int(a) <= value_to_int(b))); break; }'
new_leq = '''            case BC_LEQ: { Value b = pop(vm); Value a = pop(vm);
                if (a.type == VAL_STR && b.type == VAL_STR) push(vm, make_bool(strcmp(a.data.sval, b.data.sval) <= 0));
                else push(vm, make_bool(value_to_int(a) <= value_to_int(b))); break; }'''

old_geq = '            case BC_GEQ: { Value b = pop(vm); Value a = pop(vm); push(vm, make_bool(value_to_int(a) >= value_to_int(b))); break; }'
new_geq = '''            case BC_GEQ: { Value b = pop(vm); Value a = pop(vm);
                if (a.type == VAL_STR && b.type == VAL_STR) push(vm, make_bool(strcmp(a.data.sval, b.data.sval) >= 0));
                else push(vm, make_bool(value_to_int(a) >= value_to_int(b))); break; }'''

s = s.replace(old_lt, new_lt)
s = s.replace(old_gt, new_gt)
s = s.replace(old_leq, new_leq)
s = s.replace(old_geq, new_geq)

with open('src/vm.c', 'w') as f:
    f.write(s)
print('vm.c patched')
PYEOF

###############################################################################
# Build and verify
###############################################################################
make clean && make
echo "Build successful"
