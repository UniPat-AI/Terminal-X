#!/bin/bash
set -e
cd /app

###############################################################################
# Patch common.h - add VAL_CLOSURE, new opcodes, new AST node
###############################################################################
python3 << 'PYEOF'
with open('src/common.h') as f:
    s = f.read()

# 1. Add VAL_CLOSURE to ValueType
s = s.replace('VAL_INT, VAL_STR, VAL_BOOL, VAL_ARRAY, VAL_NULL',
              'VAL_INT, VAL_STR, VAL_BOOL, VAL_ARRAY, VAL_NULL, VAL_CLOSURE')

# 2. Add closure field to Value union (after array field)
s = s.replace(
    'struct { struct Value *items; int len; } array;',
    'struct { struct Value *items; int len; } array;\n        struct { int func_index; struct Value *captures; int capture_count; } closure;'
)

# 3. Add NODE_CLOSURE to NodeType (after NODE_COMPOUND_ASSIGN)
s = s.replace('NODE_COMPOUND_ASSIGN', 'NODE_COMPOUND_ASSIGN, NODE_CLOSURE, NODE_INDEX_ASSIGN')

# 4. Add closure struct to ASTNode union (after compound_assign field)
old_compound = 'struct { char name[MAX_IDENT_LEN]; BinOp op; struct ASTNode *value; } compound_assign;'
new_compound = old_compound + '\n        struct { char params[MAX_PARAMS][MAX_IDENT_LEN]; int param_count; struct ASTNode *body; } closure;\n        struct { struct ASTNode *obj; struct ASTNode *index; struct ASTNode *value; } index_assign;'
s = s.replace(old_compound, new_compound)

# 5. Add new opcodes: BC_DUP, BC_JUMP_TRUE, BC_MAKE_CLOSURE, BC_CALL_VALUE, BC_INDEX_SET, BC_PUSH_ELEM
s = s.replace('BC_ARRAY_LEN, BC_ARRAY_GET',
              'BC_ARRAY_LEN, BC_ARRAY_GET,\n    BC_DUP, BC_JUMP_TRUE, BC_MAKE_CLOSURE, BC_CALL_VALUE, BC_INDEX_SET, BC_PUSH_ELEM')

# 6. Add MAX_CAPTURES define
s = s.replace('#define MAX_PARAMS 16', '#define MAX_PARAMS 16\n#define MAX_CAPTURES 64')

with open('src/common.h', 'w') as f:
    f.write(s)
print('common.h patched')
PYEOF

###############################################################################
# Patch parser.c - add closure expression parsing in parse_primary
###############################################################################
python3 << 'PYEOF'
with open('src/parser.c') as f:
    s = f.read()

# The actual parse_primary starts with:
#   if (match(p, TOK_NUM)) { ...
# We need to add fn-closure handling BEFORE the TOK_LBRACKET case
# The actual code has: "if (match(p, TOK_LBRACKET)) {" for array literals

# Insert closure parsing before the array literal case
old_arr = '    if (match(p, TOK_LBRACKET)) {\n        ASTNode *n = ast_alloc(); n->type = NODE_ARRAY_LIT;'

new_closure_parse = '''    if (current(p)->type == TOK_FN && p->tokens[p->pos + 1].type == TOK_LPAREN) {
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
        ASTNode *n = ast_alloc(); n->type = NODE_ARRAY_LIT;'''

s = s.replace(old_arr, new_closure_parse)

# Add index assignment parsing to try_parse_assign_or_compound
old_try = '''static ASTNode *try_parse_assign_or_compound(Parser *p) {
    if (!check(p, TOK_IDENT)) return NULL;
    int saved = p->pos;
    p->pos++;
    if (check(p, TOK_ASSIGN)) {'''

new_try = '''static ASTNode *try_parse_assign_or_compound(Parser *p) {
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
    if (check(p, TOK_ASSIGN)) {'''

s = s.replace(old_try, new_try)

with open('src/parser.c', 'w') as f:
    f.write(s)
print('parser.c patched')
PYEOF

###############################################################################
# Patch codegen.c - fix NODE_CALL for len() and closure calls,
#                   short-circuit already done by previous patches
###############################################################################
python3 << 'PYEOF'
with open('src/codegen.c') as f:
    s = f.read()

# 0a. Short-circuit AND/OR: replace eager evaluation with conditional jumps
# The binop case compiles left and right then switches on op. We intercept AND/OR before right.
old_binop = '''        case NODE_BINOP:
            compile_expr(c, node->data.binop.left);
            compile_expr(c, node->data.binop.right);
            switch (node->data.binop.op) {'''

new_binop = '''        case NODE_BINOP:
            if (node->data.binop.op == OP_AND) {
                compile_expr(c, node->data.binop.left);
                emit(c, BC_DUP, 0, NULL);
                int and_end = c->code_count;
                emit(c, BC_JUMP_FALSE, 0, NULL);
                emit(c, BC_POP, 0, NULL);
                compile_expr(c, node->data.binop.right);
                c->code[and_end].operand = c->code_count;
                break;
            }
            if (node->data.binop.op == OP_OR) {
                compile_expr(c, node->data.binop.left);
                emit(c, BC_DUP, 0, NULL);
                int or_end = c->code_count;
                emit(c, BC_JUMP_TRUE, 0, NULL);
                emit(c, BC_POP, 0, NULL);
                compile_expr(c, node->data.binop.right);
                c->code[or_end].operand = c->code_count;
                break;
            }
            compile_expr(c, node->data.binop.left);
            compile_expr(c, node->data.binop.right);
            switch (node->data.binop.op) {'''

s = s.replace(old_binop, new_binop)

# 0b. Add NODE_CLOSURE case to compile_expr (before NODE_ARRAY_LIT)
old_arrlit = '''        case NODE_ARRAY_LIT:
            for (int i = 0; i < node->data.array_lit.elems.count; i++)
                compile_expr(c, node->data.array_lit.elems.items[i]);
            emit(c, BC_PUSH_ARRAY, node->data.array_lit.elems.count, NULL); break;'''

new_closure_expr = '''        case NODE_CLOSURE: {
            int saved_local_count = c->local_count;
            int saved_scope_depth = c->scope_depth;
            Local saved_locals[MAX_LOCALS];
            memcpy(saved_locals, c->locals, sizeof(Local) * c->local_count);

            int capture_slots[MAX_CAPTURES];
            int n_captures = 0;

            c->local_count = 0;
            c->scope_depth = 0;

            for (int i = 0; i < saved_local_count; i++) {
                capture_slots[n_captures] = i;
                c->locals[c->local_count].scope_depth = 0;
                strncpy(c->locals[c->local_count].name, saved_locals[i].name, MAX_IDENT_LEN);
                c->local_count++;
                n_captures++;
                if (n_captures >= MAX_CAPTURES) break;
            }

            for (int i = 0; i < node->data.closure.param_count; i++) {
                c->locals[c->local_count].scope_depth = 0;
                strncpy(c->locals[c->local_count].name, node->data.closure.params[i], MAX_IDENT_LEN);
                c->local_count++;
            }

            int func_idx = c->func_count;
            strncpy(c->functions[c->func_count].name, "__closure__", MAX_IDENT_LEN);
            c->functions[c->func_count].addr = c->code_count;
            c->functions[c->func_count].param_count = n_captures + node->data.closure.param_count;
            c->func_count++;

            int jump_over = c->code_count;
            emit(c, BC_JUMP, 0, NULL);
            c->functions[func_idx].addr = c->code_count;

            c->scope_depth = 1;
            c->in_function = 1;
            compile_node(c, node->data.closure.body);
            emit(c, BC_PUSH_INT, 0, NULL);
            emit(c, BC_RET, 0, NULL);

            c->code[jump_over].operand = c->code_count;

            c->local_count = saved_local_count;
            c->scope_depth = saved_scope_depth;
            c->in_function = 0;
            memcpy(c->locals, saved_locals, sizeof(Local) * saved_local_count);

            for (int i = 0; i < n_captures; i++) {
                emit(c, BC_LOAD_LOCAL, capture_slots[i], NULL);
            }
            emit(c, BC_MAKE_CLOSURE, func_idx, NULL);
            c->code[c->code_count - 1].str_operand = malloc(16);
            sprintf(c->code[c->code_count - 1].str_operand, "%d", n_captures);
            break;
        }
        case NODE_ARRAY_LIT:
            for (int i = 0; i < node->data.array_lit.elems.count; i++)
                compile_expr(c, node->data.array_lit.elems.items[i]);
            emit(c, BC_PUSH_ARRAY, node->data.array_lit.elems.count, NULL); break;'''

s = s.replace(old_arrlit, new_closure_expr)

# Replace NODE_CALL to handle: len() builtin, closure calls, regular calls
old_call = '''        case NODE_CALL: {
            int fi = find_function(c, node->data.call.name);
            if (fi < 0) { error_at(node->line, "undefined function '%s'", node->data.call.name); return -1; }
            for (int i = 0; i < node->data.call.args.count; i++)
                compile_expr(c, node->data.call.args.items[i]);
            emit(c, BC_CALL, fi, NULL);
            break;
        }'''

new_call = '''        case NODE_CALL: {
            // Builtin: len(x)
            if (strcmp(node->data.call.name, "len") == 0 && node->data.call.args.count == 1) {
                compile_expr(c, node->data.call.args.items[0]);
                emit(c, BC_ARRAY_LEN, 0, NULL);
                break;
            }
            // Builtin: push(arr, val)
            if (strcmp(node->data.call.name, "push") == 0 && node->data.call.args.count == 2) {
                compile_expr(c, node->data.call.args.items[0]);
                compile_expr(c, node->data.call.args.items[1]);
                emit(c, BC_PUSH_ELEM, 0, NULL);
                // Stack now has modified array. Dup it, store back, then get len as return value.
                emit(c, BC_DUP, 0, NULL);
                if (node->data.call.args.items[0]->type == NODE_IDENT) {
                    compile_store(c, node->data.call.args.items[0]->data.ident);
                } else { emit(c, BC_POP, 0, NULL); }
                emit(c, BC_ARRAY_LEN, 0, NULL);
                break;
            }
            // Check if callee is a local variable (closure call)
            int local_slot = resolve_local(c, node->data.call.name);
            if (local_slot >= 0) {
                emit(c, BC_LOAD_LOCAL, local_slot, NULL);
                for (int i = 0; i < node->data.call.args.count; i++)
                    compile_expr(c, node->data.call.args.items[i]);
                emit(c, BC_CALL_VALUE, node->data.call.args.count, NULL);
                break;
            }
            // Try as a named function
            int fi = find_function(c, node->data.call.name);
            if (fi >= 0) {
                for (int i = 0; i < node->data.call.args.count; i++)
                    compile_expr(c, node->data.call.args.items[i]);
                emit(c, BC_CALL, fi, NULL);
                break;
            }
            // Try as a global variable (closure call via global)
            emit(c, BC_LOAD_GLOBAL, 0, strdup(node->data.call.name));
            for (int i = 0; i < node->data.call.args.count; i++)
                compile_expr(c, node->data.call.args.items[i]);
            emit(c, BC_CALL_VALUE, node->data.call.args.count, NULL);
            break;
        }'''

s = s.replace(old_call, new_call)

# Add NODE_INDEX_ASSIGN handler in compile_node (after NODE_ASSIGN case)
old_assign_node = '''        case NODE_ASSIGN: {
            compile_expr(c, node->data.assign.value);
            compile_store(c, node->data.assign.name);
            break;
        }'''

new_assign_node = '''        case NODE_ASSIGN: {
            compile_expr(c, node->data.assign.value);
            compile_store(c, node->data.assign.name);
            break;
        }
        case NODE_INDEX_ASSIGN: {
            compile_expr(c, node->data.index_assign.obj);
            compile_expr(c, node->data.index_assign.index);
            compile_expr(c, node->data.index_assign.value);
            emit(c, BC_INDEX_SET, 0, NULL);
            // Store modified array back
            if (node->data.index_assign.obj->type == NODE_IDENT) {
                compile_store(c, node->data.index_assign.obj->data.ident);
            } else {
                emit(c, BC_POP, 0, NULL);
            }
            break;
        }'''

s = s.replace(old_assign_node, new_assign_node)

with open('src/codegen.c', 'w') as f:
    f.write(s)
print('codegen.c patched')
PYEOF

###############################################################################
# Patch vm.c - add BC_DUP, BC_JUMP_TRUE, BC_MAKE_CLOSURE, BC_CALL_VALUE, fix len
###############################################################################
python3 << 'PYEOF'
with open('src/vm.c') as f:
    s = f.read()

# 1. Modify BC_ARRAY_LEN to handle strings too
old_array_len = '''            case BC_ARRAY_LEN: {
                Value arr = pop(vm);
                if (arr.type != VAL_ARRAY) { push(vm, make_int(0)); }
                else { push(vm, make_int(arr.data.array.len)); }
                break;
            }'''

new_array_len = '''            case BC_ARRAY_LEN: {
                Value arr = pop(vm);
                if (arr.type == VAL_ARRAY) { push(vm, make_int(arr.data.array.len)); }
                else if (arr.type == VAL_STR) { push(vm, make_int((int64_t)strlen(arr.data.sval))); }
                else { push(vm, make_int(0)); }
                break;
            }'''

s = s.replace(old_array_len, new_array_len)

# 2. Add new opcodes before BC_HALT
old_halt = '            case BC_HALT: return 0;'

new_opcodes = '''            case BC_DUP: {
                Value v = vm->stack[vm->sp - 1];
                push(vm, v);
                break;
            }
            case BC_JUMP_TRUE: {
                Value cond = pop(vm);
                if (value_truthy(cond)) vm->ip = (int)ins->operand;
                break;
            }
            case BC_MAKE_CLOSURE: {
                int func_idx = (int)ins->operand;
                int n_captures = 0;
                if (ins->str_operand) n_captures = atoi(ins->str_operand);
                Value closure;
                closure.type = VAL_CLOSURE;
                closure.data.closure.func_index = func_idx;
                closure.data.closure.capture_count = n_captures;
                closure.data.closure.captures = NULL;
                if (n_captures > 0) {
                    closure.data.closure.captures = malloc(n_captures * sizeof(Value));
                    for (int i = n_captures - 1; i >= 0; i--) {
                        closure.data.closure.captures[i] = pop(vm);
                    }
                }
                push(vm, closure);
                break;
            }
            case BC_CALL_VALUE: {
                int arg_count = (int)ins->operand;
                // Stack: [..., closure_val, arg0, ..., argN-1]
                Value closure_val = vm->stack[vm->sp - arg_count - 1];
                if (closure_val.type != VAL_CLOSURE) {
                    fprintf(stderr, "attempt to call non-closure value\\n");
                    return -1;
                }
                int func_idx = closure_val.data.closure.func_index;
                FuncInfo *func = &vm->functions[func_idx];
                int n_captures = closure_val.data.closure.capture_count;

                if (vm->frame_count >= MAX_CALL_FRAMES) {
                    fprintf(stderr, "call stack overflow\\n");
                    return -1;
                }

                // Save args temporarily
                Value args[MAX_PARAMS];
                for (int i = arg_count - 1; i >= 0; i--) {
                    args[i] = pop(vm);
                }
                pop(vm); // remove closure value from stack

                // Push captures first (they become the first locals)
                for (int i = 0; i < n_captures; i++) {
                    push(vm, closure_val.data.closure.captures[i]);
                }
                // Push args after captures
                for (int i = 0; i < arg_count; i++) {
                    push(vm, args[i]);
                }

                // Set up call frame
                CallFrame *frame = &vm->frames[vm->frame_count++];
                frame->ip = vm->ip;
                frame->bp = vm->sp;
                frame->local_start = vm->sp - n_captures - arg_count;
                vm->ip = func->addr;
                break;
            }
            case BC_INDEX_SET: {
                Value val = pop(vm);
                Value idx = pop(vm);
                Value arr = pop(vm);
                if (arr.type != VAL_ARRAY) { fprintf(stderr, "cannot index-assign non-array\\n"); return -1; }
                int i = (int)value_to_int(idx);
                if (i < 0 || i >= arr.data.array.len) { fprintf(stderr, "index out of bounds: %d\\n", i); return -1; }
                arr.data.array.items[i] = val;
                push(vm, arr);
                break;
            }
            case BC_PUSH_ELEM: {
                Value val = pop(vm);
                Value arr = pop(vm);
                if (arr.type != VAL_ARRAY) { fprintf(stderr, "cannot push to non-array\\n"); return -1; }
                arr.data.array.items = realloc(arr.data.array.items, (arr.data.array.len + 1) * sizeof(Value));
                arr.data.array.items[arr.data.array.len] = val;
                arr.data.array.len++;
                push(vm, arr);
                break;
            }
            case BC_HALT: return 0;'''

s = s.replace(old_halt, new_opcodes)

# 3. Add print support for closures
old_print_null = '        case VAL_NULL: printf("null"); break;'
new_print = '        case VAL_NULL: printf("null"); break;\n        case VAL_CLOSURE: printf("<closure>"); break;'
s = s.replace(old_print_null, new_print)

# 4. Add VAL_CLOSURE to values_equal (after VAL_STR case)
old_values_equal = '        case VAL_STR: return strcmp(a.data.sval, b.data.sval) == 0;\n        case VAL_NULL: return 1;'
new_values_equal = '        case VAL_STR: return strcmp(a.data.sval, b.data.sval) == 0;\n        case VAL_CLOSURE: return a.data.closure.func_index == b.data.closure.func_index;\n        case VAL_NULL: return 1;'
s = s.replace(old_values_equal, new_values_equal)

# 5. Fix value_truthy to handle VAL_CLOSURE (always truthy)
# value_truthy has: case VAL_NULL: return 0;\n    }\n    return 0;
old_truthy = '        case VAL_NULL: return 0;\n    }\n    return 0;\n}'
new_truthy = '        case VAL_NULL: return 0;\n        case VAL_CLOSURE: return 1;\n    }\n    return 0;\n}'
s = s.replace(old_truthy, new_truthy)

with open('src/vm.c', 'w') as f:
    f.write(s)
print('vm.c patched')
PYEOF

###############################################################################
# Build and verify
###############################################################################
make clean && make
echo "Build successful"
