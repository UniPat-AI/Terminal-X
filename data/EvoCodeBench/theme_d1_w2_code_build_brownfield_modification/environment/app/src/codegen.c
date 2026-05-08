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
        }
        case NODE_INDEX:
            compile_expr(c, node->data.index_access.obj);
            compile_expr(c, node->data.index_access.index);
            emit(c, BC_INDEX, 0, NULL); break;
        case NODE_CLOSURE: {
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
