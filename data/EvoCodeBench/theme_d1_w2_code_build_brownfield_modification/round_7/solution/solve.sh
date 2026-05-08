#!/bin/bash
set -e
cd /app

###############################################################################
# Patch common.h - add TOK_TRY, TOK_CATCH, TOK_THROW, NODE_THROW,
#                  NODE_TRY_CATCH, BC_THROW, BC_TRY_ENTER, BC_TRY_EXIT
###############################################################################
python3 << 'PYEOF'
with open('src/common.h') as f:
    s = f.read()

# 1. Add TOK_TRY, TOK_CATCH, TOK_THROW after TOK_CONTINUE
s = s.replace(
    'TOK_CONTINUE,',
    'TOK_CONTINUE, TOK_TRY, TOK_CATCH, TOK_THROW,'
)

# 2. Add NODE_THROW, NODE_TRY_CATCH after NODE_DOT_ASSIGN (last node type added)
# Need to find the end of the NodeType enum - NODE_DOT_ASSIGN is last from round 4
s = s.replace(
    'NODE_HASHMAP_LIT, NODE_DOT_ACCESS, NODE_DOT_ASSIGN',
    'NODE_HASHMAP_LIT, NODE_DOT_ACCESS, NODE_DOT_ASSIGN, NODE_THROW, NODE_TRY_CATCH'
)

# 3. Add throw/try_catch data to ASTNode union (after dot_assign field)
old_dot_assign_field = 'struct { struct ASTNode *obj; char field[MAX_IDENT_LEN]; struct ASTNode *value; } dot_assign;'
new_fields = old_dot_assign_field + '''
        struct { struct ASTNode *value; } throw_stmt;
        struct { struct ASTNode *body; char var_name[MAX_IDENT_LEN]; struct ASTNode *catch_body; } try_catch;'''
s = s.replace(old_dot_assign_field, new_fields)

# 4. Add BC_THROW, BC_TRY_ENTER, BC_TRY_EXIT opcodes (after BC_STORE_CELL)
s = s.replace(
    'BC_MAKE_CELL, BC_LOAD_CELL, BC_STORE_CELL',
    'BC_MAKE_CELL, BC_LOAD_CELL, BC_STORE_CELL, BC_THROW, BC_TRY_ENTER, BC_TRY_EXIT'
)

# 5. Add MAX_TRY_FRAMES define (after MAX_CALL_FRAMES)
s = s.replace(
    '#define MAX_CALL_FRAMES 64',
    '#define MAX_CALL_FRAMES 64\n#define MAX_TRY_FRAMES 64'
)

with open('src/common.h', 'w') as f:
    f.write(s)
print('common.h patched')
PYEOF

###############################################################################
# Patch lexer.c - add "try", "catch", "throw" keywords
###############################################################################
python3 << 'PYEOF'
with open('src/lexer.c') as f:
    s = f.read()

# Add try, catch, throw keywords after "continue" in lex_ident
s = s.replace(
    "else if (strcmp(buf, \"continue\") == 0) type = TOK_CONTINUE;",
    """else if (strcmp(buf, "continue") == 0) type = TOK_CONTINUE;
    else if (strcmp(buf, "try") == 0)      type = TOK_TRY;
    else if (strcmp(buf, "catch") == 0)    type = TOK_CATCH;
    else if (strcmp(buf, "throw") == 0)    type = TOK_THROW;"""
)

with open('src/lexer.c', 'w') as f:
    f.write(s)
print('lexer.c patched')
PYEOF

###############################################################################
# Patch parser.c - add throw statement and try/catch parsing
###############################################################################
python3 << 'PYEOF'
with open('src/parser.c') as f:
    s = f.read()

# Add throw and try/catch parsing in parse_stmt, before TOK_RETURN
old_return = '''    if (match(p, TOK_RETURN)) {
        int line = prev(p)->line;
        ASTNode *value = NULL;
        if (!check(p, TOK_SEMICOLON)) value = parse_expr(p);
        expect(p, TOK_SEMICOLON, "';'");
        ASTNode *n = ast_alloc(); n->type = NODE_RETURN; n->line = line;
        n->data.ret.value = value; return n;
    }'''

new_throw_try_return = '''    if (match(p, TOK_THROW)) {
        int line = prev(p)->line;
        ASTNode *value = parse_expr(p);
        expect(p, TOK_SEMICOLON, "';'");
        ASTNode *n = ast_alloc(); n->type = NODE_THROW; n->line = line;
        n->data.throw_stmt.value = value; return n;
    }
    if (match(p, TOK_TRY)) {
        int line = prev(p)->line;
        ASTNode *body = parse_block(p);
        expect(p, TOK_CATCH, "'catch'");
        expect(p, TOK_LPAREN, "'('");
        expect(p, TOK_IDENT, "catch variable name");
        char var_name[MAX_IDENT_LEN];
        strncpy(var_name, prev(p)->text, MAX_IDENT_LEN - 1); var_name[MAX_IDENT_LEN-1] = '\\0';
        expect(p, TOK_RPAREN, "')'");
        ASTNode *catch_body = parse_block(p);
        ASTNode *n = ast_alloc(); n->type = NODE_TRY_CATCH; n->line = line;
        n->data.try_catch.body = body;
        strncpy(n->data.try_catch.var_name, var_name, MAX_IDENT_LEN - 1);
        n->data.try_catch.catch_body = catch_body;
        return n;
    }
    if (match(p, TOK_RETURN)) {
        int line = prev(p)->line;
        ASTNode *value = NULL;
        if (!check(p, TOK_SEMICOLON)) value = parse_expr(p);
        expect(p, TOK_SEMICOLON, "';'");
        ASTNode *n = ast_alloc(); n->type = NODE_RETURN; n->line = line;
        n->data.ret.value = value; return n;
    }'''

s = s.replace(old_return, new_throw_try_return)

with open('src/parser.c', 'w') as f:
    f.write(s)
print('parser.c patched')
PYEOF

###############################################################################
# Patch codegen.c - add NODE_THROW and NODE_TRY_CATCH compilation
###############################################################################
python3 << 'PYEOF'
with open('src/codegen.c') as f:
    s = f.read()

# Add NODE_THROW and NODE_TRY_CATCH in compile_node, after NODE_DOT_ASSIGN
old_dot_assign_case = '''        case NODE_DOT_ASSIGN: {
            compile_expr(c, node->data.dot_assign.obj);
            emit(c, BC_PUSH_STR, 0, strdup(node->data.dot_assign.field));
            compile_expr(c, node->data.dot_assign.value);
            emit(c, BC_HASHMAP_SET, 0, NULL);
            // Store modified hashmap back
            if (node->data.dot_assign.obj->type == NODE_IDENT) {
                compile_store(c, node->data.dot_assign.obj->data.ident);
            } else {
                emit(c, BC_POP, 0, NULL);
            }
            break;
        }'''

new_dot_assign_and_throw_try = '''        case NODE_DOT_ASSIGN: {
            compile_expr(c, node->data.dot_assign.obj);
            emit(c, BC_PUSH_STR, 0, strdup(node->data.dot_assign.field));
            compile_expr(c, node->data.dot_assign.value);
            emit(c, BC_HASHMAP_SET, 0, NULL);
            // Store modified hashmap back
            if (node->data.dot_assign.obj->type == NODE_IDENT) {
                compile_store(c, node->data.dot_assign.obj->data.ident);
            } else {
                emit(c, BC_POP, 0, NULL);
            }
            break;
        }
        case NODE_THROW: {
            compile_expr(c, node->data.throw_stmt.value);
            emit(c, BC_THROW, 0, NULL);
            break;
        }
        case NODE_TRY_CATCH: {
            // Emit BC_TRY_ENTER with placeholder for catch address
            int try_enter = emit(c, BC_TRY_ENTER, 0, NULL);

            // Compile try body
            compile_node(c, node->data.try_catch.body);

            // Emit BC_TRY_EXIT to pop the try frame
            emit(c, BC_TRY_EXIT, 0, NULL);

            // Jump over catch body
            int jump_over_catch = emit(c, BC_JUMP, 0, NULL);

            // Catch handler starts here - patch BC_TRY_ENTER operand
            int catch_addr = c->code_count;
            c->code[try_enter].operand = catch_addr;

            // The thrown value is on the stack; store it into the catch variable
            int old_lc = c->local_count;
            c->scope_depth++;
            int var_slot = add_local(c, node->data.try_catch.var_name);
            // The thrown value was pushed by BC_THROW handler; it is on top of stack.
            // BC_STORE_LOCAL will pop it into the local slot. But we need a stack slot
            // for the catch variable. The thrown value IS already on the stack and
            // occupies the slot. We just need the local table to know about it.
            // Actually, add_local reserves a slot but doesn't emit a push.
            // The thrown value on the stack IS the value for this slot.
            // So we do NOT need a store - the value is already in position.
            // But we should NOT emit BC_STORE_LOCAL because that would pop and re-store.
            // The convention: add_local increments local_count, and the next stack slot
            // is the local. Since the thrown value was pushed onto the stack by the VM,
            // it naturally occupies this slot.

            // Compile catch body
            compile_node(c, node->data.try_catch.catch_body);

            // Pop the catch variable
            c->scope_depth--;
            {
                int n = c->local_count - old_lc;
                for (int i = 0; i < n; i++) emit(c, BC_POP, 0, NULL);
            }
            c->local_count = old_lc;

            // Patch jump over catch
            c->code[jump_over_catch].operand = c->code_count;
            break;
        }'''

s = s.replace(old_dot_assign_case, new_dot_assign_and_throw_try)

with open('src/codegen.c', 'w') as f:
    f.write(s)
print('codegen.c patched')
PYEOF

###############################################################################
# Patch vm.h - add TryFrame to VM struct
###############################################################################
python3 << 'PYEOF'
with open('src/vm.h') as f:
    s = f.read()

# Add TryFrame struct and try_frames/try_count to VM struct
old_vm_struct = '''typedef struct {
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
} VM;'''

new_vm_struct = '''typedef struct {
    int catch_addr;
    int frame_count;
    int sp;
} TryFrame;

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
    TryFrame try_frames[MAX_TRY_FRAMES];
    int try_count;
} VM;'''

s = s.replace(old_vm_struct, new_vm_struct)

with open('src/vm.h', 'w') as f:
    f.write(s)
print('vm.h patched')
PYEOF

###############################################################################
# Patch vm.c - add BC_THROW, BC_TRY_ENTER, BC_TRY_EXIT; init try_count;
#              add throw value print helper
###############################################################################
python3 << 'PYEOF'
with open('src/vm.c') as f:
    s = f.read()

# 1. Initialize try_count in vm_init
s = s.replace(
    'vm->ip = 0;\n}',
    'vm->ip = 0;\n    vm->try_count = 0;\n}'
)

# 2. Add BC_TRY_ENTER, BC_TRY_EXIT, BC_THROW opcodes before BC_HALT
# Find the cell opcodes that were added in round 5 before BC_HALT
old_halt = '            case BC_HALT: return 0;'

new_try_ops = '''            case BC_TRY_ENTER: {
                if (vm->try_count >= MAX_TRY_FRAMES) {
                    fprintf(stderr, "try stack overflow\\n");
                    return -1;
                }
                TryFrame *tf = &vm->try_frames[vm->try_count++];
                tf->catch_addr = (int)ins->operand;
                tf->frame_count = vm->frame_count;
                tf->sp = vm->sp;
                break;
            }
            case BC_TRY_EXIT: {
                if (vm->try_count > 0) vm->try_count--;
                break;
            }
            case BC_THROW: {
                Value thrown = pop(vm);
                if (vm->try_count <= 0) {
                    fprintf(stderr, "uncaught exception: ");
                    switch (thrown.type) {
                        case VAL_INT: fprintf(stderr, "%lld", (long long)thrown.data.ival); break;
                        case VAL_STR: fprintf(stderr, "%s", thrown.data.sval); break;
                        case VAL_BOOL: fprintf(stderr, "%s", thrown.data.bval ? "true" : "false"); break;
                        default: fprintf(stderr, "<value>"); break;
                    }
                    fprintf(stderr, "\\n");
                    return -1;
                }
                TryFrame *tf = &vm->try_frames[--vm->try_count];
                // Unwind call frames
                vm->frame_count = tf->frame_count;
                // Restore stack pointer to state at try entry
                vm->sp = tf->sp;
                // Push thrown value onto the stack (catch handler expects it)
                push(vm, thrown);
                // Jump to catch handler
                vm->ip = tf->catch_addr;
                break;
            }
            case BC_HALT: return 0;'''

s = s.replace(old_halt, new_try_ops)

with open('src/vm.c', 'w') as f:
    f.write(s)
print('vm.c patched')
PYEOF

###############################################################################
# Patch vm.c again - uncaught exceptions must print the thrown value, not
# a placeholder, for compound values like arrays.
###############################################################################
python3 << 'PYEOF'
with open('src/vm.c') as f:
    s = f.read()

old_print_value = '''static void print_value(Value v) {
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
        case VAL_CLOSURE: printf("<closure>"); break;
        case VAL_HASHMAP: printf("{...}"); break;
        case VAL_CELL: { Value cv = *v.data.cell; switch(cv.type) {
            case VAL_INT: printf("%lld", (long long)cv.data.ival); break;
            case VAL_STR: printf("%s", cv.data.sval); break;
            case VAL_BOOL: printf(cv.data.bval ? "true" : "false"); break;
            default: printf("<cell>"); break;
        } break; }
    }
}'''

new_print_value = '''static void fprint_value(FILE *out, Value v) {
    switch (v.type) {
        case VAL_INT: fprintf(out, "%lld", (long long)v.data.ival); break;
        case VAL_BOOL: fprintf(out, "%s", v.data.bval ? "true" : "false"); break;
        case VAL_STR: fprintf(out, "%s", v.data.sval); break;
        case VAL_ARRAY:
            fprintf(out, "[");
            for (int i = 0; i < v.data.array.len; i++) {
                if (i > 0) fprintf(out, ", ");
                fprint_value(out, v.data.array.items[i]);
            }
            fprintf(out, "]");
            break;
        case VAL_NULL: fprintf(out, "null"); break;
        case VAL_CLOSURE: fprintf(out, "<closure>"); break;
        case VAL_HASHMAP: fprintf(out, "{...}"); break;
        case VAL_CELL:
            fprint_value(out, *v.data.cell);
            break;
    }
}

static void print_value(Value v) {
    fprint_value(stdout, v);
}'''

s = s.replace(old_print_value, new_print_value)

old_uncaught = '''                if (vm->try_count <= 0) {
                    fprintf(stderr, "uncaught exception: ");
                    switch (thrown.type) {
                        case VAL_INT: fprintf(stderr, "%lld", (long long)thrown.data.ival); break;
                        case VAL_STR: fprintf(stderr, "%s", thrown.data.sval); break;
                        case VAL_BOOL: fprintf(stderr, "%s", thrown.data.bval ? "true" : "false"); break;
                        default: fprintf(stderr, "<value>"); break;
                    }
                    fprintf(stderr, "\\n");
                    return -1;
                }'''

new_uncaught = '''                if (vm->try_count <= 0) {
                    fprintf(stderr, "uncaught exception: ");
                    fprint_value(stderr, thrown);
                    fprintf(stderr, "\\n");
                    return -1;
                }'''

s = s.replace(old_uncaught, new_uncaught)

with open('src/vm.c', 'w') as f:
    f.write(s)
print('vm.c: fixed uncaught exception value printing')
PYEOF

###############################################################################
# Build and verify
###############################################################################
make clean && make
echo "Build successful"
