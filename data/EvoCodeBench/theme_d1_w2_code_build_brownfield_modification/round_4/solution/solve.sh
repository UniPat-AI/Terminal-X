#!/bin/bash
set -e
cd /app

###############################################################################
# Patch common.h - add hashmap value type, nodes, and opcodes
###############################################################################
python3 << 'PYEOF'
with open('src/common.h') as f:
    s = f.read()

# 1. Add TOK_COLON, TOK_DOT after TOK_COMMA
s = s.replace('TOK_SEMICOLON, TOK_COMMA,',
              'TOK_SEMICOLON, TOK_COMMA, TOK_COLON, TOK_DOT,')

# 2. Add VAL_HASHMAP to ValueType (after VAL_CLOSURE)
s = s.replace('VAL_INT, VAL_STR, VAL_BOOL, VAL_ARRAY, VAL_NULL, VAL_CLOSURE',
              'VAL_INT, VAL_STR, VAL_BOOL, VAL_ARRAY, VAL_NULL, VAL_CLOSURE, VAL_HASHMAP')

# 3. Add hashmap struct to Value union (after closure field)
s = s.replace(
    'struct { int func_index; struct Value *captures; int capture_count; } closure;',
    'struct { int func_index; struct Value *captures; int capture_count; } closure;\n        struct { char **keys; struct Value *values; int len; int cap; } hashmap;'
)

# 4. Add NODE_HASHMAP_LIT, NODE_DOT_ACCESS, NODE_DOT_ASSIGN after NODE_INDEX_ASSIGN
s = s.replace('NODE_COMPOUND_ASSIGN, NODE_CLOSURE, NODE_INDEX_ASSIGN',
              'NODE_COMPOUND_ASSIGN, NODE_CLOSURE, NODE_INDEX_ASSIGN, NODE_HASHMAP_LIT, NODE_DOT_ACCESS, NODE_DOT_ASSIGN')

# 5. Add hashmap_lit, dot_access, dot_assign to ASTNode union (after index_assign)
old_ia = 'struct { struct ASTNode *obj; struct ASTNode *index; struct ASTNode *value; } index_assign;'
new_ia = old_ia + '''
        struct { NodeList keys; NodeList values; } hashmap_lit;
        struct { struct ASTNode *obj; char field[MAX_IDENT_LEN]; } dot_access;
        struct { struct ASTNode *obj; char field[MAX_IDENT_LEN]; struct ASTNode *value; } dot_assign;'''
s = s.replace(old_ia, new_ia)

# 6. Add new opcodes: BC_HASHMAP_NEW, BC_HASHMAP_SET, BC_HASHMAP_GET, BC_HASHMAP_KEYS, BC_HASHMAP_DELETE, BC_HASHMAP_HAS
s = s.replace('BC_DUP, BC_JUMP_TRUE, BC_MAKE_CLOSURE, BC_CALL_VALUE, BC_INDEX_SET, BC_PUSH_ELEM',
              'BC_DUP, BC_JUMP_TRUE, BC_MAKE_CLOSURE, BC_CALL_VALUE, BC_INDEX_SET, BC_PUSH_ELEM,\n    BC_HASHMAP_NEW, BC_HASHMAP_SET, BC_HASHMAP_GET, BC_HASHMAP_KEYS, BC_HASHMAP_DELETE, BC_HASHMAP_HAS')

with open('src/common.h', 'w') as f:
    f.write(s)
print('common.h patched')
PYEOF

###############################################################################
# Patch lexer.c - add ':' and '.' tokenization
###############################################################################
python3 << 'PYEOF'
with open('src/lexer.c') as f:
    s = f.read()

# Add ':' and '.' to single-char tokens (after ']')
old_bracket = "case ']': type = TOK_RBRACKET; break;"
new_bracket = """case ']': type = TOK_RBRACKET; break;
        case ':': type = TOK_COLON; break;
        case '.': type = TOK_DOT; break;"""
s = s.replace(old_bracket, new_bracket)

with open('src/lexer.c', 'w') as f:
    f.write(s)
print('lexer.c patched')
PYEOF

###############################################################################
# Patch parser.c - hashmap literal, dot access, dot assign
###############################################################################
python3 << 'PYEOF'
with open('src/parser.c') as f:
    s = f.read()

# 1. Add hashmap literal parsing in parse_primary (after closure/before array)
# After: "if (match(p, TOK_LBRACKET)) {"  there should be a block.
# We need to add a TOK_LBRACE case for hashmap literals BEFORE that.
# Insert before the closure case (which checks TOK_FN)
old_closure_start = '    if (current(p)->type == TOK_FN && p->tokens[p->pos + 1].type == TOK_LPAREN) {'

new_hashmap_parse = '''    if (match(p, TOK_LBRACE)) {
        ASTNode *n = ast_alloc(); n->type = NODE_HASHMAP_LIT; n->line = current(p)->line;
        n->data.hashmap_lit.keys.items = NULL; n->data.hashmap_lit.keys.count = 0; n->data.hashmap_lit.keys.cap = 0;
        n->data.hashmap_lit.values.items = NULL; n->data.hashmap_lit.values.count = 0; n->data.hashmap_lit.values.cap = 0;
        if (!check(p, TOK_RBRACE)) {
            do {
                ASTNode *key = parse_primary(p);
                expect(p, TOK_COLON, "':'");
                ASTNode *val = parse_expr(p);
                if (n->data.hashmap_lit.keys.count >= n->data.hashmap_lit.keys.cap) {
                    int nc = n->data.hashmap_lit.keys.cap ? n->data.hashmap_lit.keys.cap * 2 : 4;
                    n->data.hashmap_lit.keys.items = realloc(n->data.hashmap_lit.keys.items, nc * sizeof(ASTNode*));
                    n->data.hashmap_lit.keys.cap = nc;
                }
                n->data.hashmap_lit.keys.items[n->data.hashmap_lit.keys.count++] = key;
                if (n->data.hashmap_lit.values.count >= n->data.hashmap_lit.values.cap) {
                    int nc = n->data.hashmap_lit.values.cap ? n->data.hashmap_lit.values.cap * 2 : 4;
                    n->data.hashmap_lit.values.items = realloc(n->data.hashmap_lit.values.items, nc * sizeof(ASTNode*));
                    n->data.hashmap_lit.values.cap = nc;
                }
                n->data.hashmap_lit.values.items[n->data.hashmap_lit.values.count++] = val;
            } while (match(p, TOK_COMMA));
        }
        expect(p, TOK_RBRACE, "'}'");
        return n;
    }
    if (current(p)->type == TOK_FN && p->tokens[p->pos + 1].type == TOK_LPAREN) {'''

s = s.replace(old_closure_start, new_hashmap_parse)

# 2. Add dot access in parse_primary (after index access for ident)
# The parser handles ident( for calls, ident[ for index, then returns ident.
# We need to add ident. for dot access. Insert BEFORE the "return ident" fallback.
# And also handle chained access (ident.foo[0].bar etc.)
old_ident_return = '''        if (match(p, TOK_LBRACKET)) {
            ASTNode *idx = parse_expr(p); expect(p, TOK_RBRACKET, "']'");
            ASTNode *n = ast_alloc(); n->type = NODE_INDEX; n->line = line;
            ASTNode *obj = ast_alloc(); obj->type = NODE_IDENT; obj->line = line;
            strncpy(obj->data.ident, name, MAX_IDENT_LEN - 1);
            n->data.index_access.obj = obj; n->data.index_access.index = idx; return n;
        }
        ASTNode *n = ast_alloc(); n->type = NODE_IDENT; n->line = line;
        strncpy(n->data.ident, name, MAX_IDENT_LEN - 1); return n;'''

new_ident_return = '''        if (match(p, TOK_LBRACKET)) {
            ASTNode *idx = parse_expr(p); expect(p, TOK_RBRACKET, "']'");
            ASTNode *n = ast_alloc(); n->type = NODE_INDEX; n->line = line;
            ASTNode *obj = ast_alloc(); obj->type = NODE_IDENT; obj->line = line;
            strncpy(obj->data.ident, name, MAX_IDENT_LEN - 1);
            n->data.index_access.obj = obj; n->data.index_access.index = idx;
            while (check(p, TOK_LBRACKET) || check(p, TOK_DOT)) {
                if (check(p, TOK_DOT)) { p->pos++;
                    ASTNode *da = ast_alloc(); da->type = NODE_DOT_ACCESS; da->line = n->line;
                    da->data.dot_access.obj = n; strncpy(da->data.dot_access.field, current(p)->text, MAX_IDENT_LEN - 1);
                    p->pos++; n = da;
                } else { p->pos++;
                    ASTNode *idx2 = parse_expr(p); expect(p, TOK_RBRACKET, "']'");
                    ASTNode *ia = ast_alloc(); ia->type = NODE_INDEX; ia->line = n->line;
                    ia->data.index_access.obj = n; ia->data.index_access.index = idx2; n = ia;
                }
            }
            return n;
        }
        if (check(p, TOK_DOT)) {
            ASTNode *left = ast_alloc(); left->type = NODE_IDENT; left->line = line;
            strncpy(left->data.ident, name, MAX_IDENT_LEN - 1);
            while (check(p, TOK_DOT) || check(p, TOK_LBRACKET)) {
                if (check(p, TOK_DOT)) { p->pos++;
                    ASTNode *da = ast_alloc(); da->type = NODE_DOT_ACCESS; da->line = left->line;
                    da->data.dot_access.obj = left; strncpy(da->data.dot_access.field, current(p)->text, MAX_IDENT_LEN - 1);
                    p->pos++; left = da;
                } else { p->pos++;
                    ASTNode *idx2 = parse_expr(p); expect(p, TOK_RBRACKET, "']'");
                    ASTNode *ia = ast_alloc(); ia->type = NODE_INDEX; ia->line = left->line;
                    ia->data.index_access.obj = left; ia->data.index_access.index = idx2; left = ia;
                }
            }
            return left;
        }
        ASTNode *n = ast_alloc(); n->type = NODE_IDENT; n->line = line;
        strncpy(n->data.ident, name, MAX_IDENT_LEN - 1); return n;'''

s = s.replace(old_ident_return, new_ident_return)

# 3. Add dot assignment parsing in try_parse_assign_or_compound
# After the existing TOK_LBRACKET check for index assignment, add DOT check
old_index_assign_end = '''        p->pos = saved; return NULL;
    }
    if (check(p, TOK_ASSIGN)) {'''

# We need to add dot-assign: ident.field = value
new_dot_assign = '''        p->pos = saved; return NULL;
    }
    if (check(p, TOK_DOT)) {
        p->pos++;
        char field[MAX_IDENT_LEN];
        strncpy(field, current(p)->text, MAX_IDENT_LEN - 1); field[MAX_IDENT_LEN-1] = '\\0';
        p->pos++;
        if (check(p, TOK_ASSIGN)) {
            p->pos++;
            ASTNode *val = parse_expr(p);
            int line = p->tokens[saved].line;
            ASTNode *obj = ast_alloc(); obj->type = NODE_IDENT; obj->line = line;
            strncpy(obj->data.ident, p->tokens[saved].text, MAX_IDENT_LEN - 1);
            ASTNode *n = ast_alloc(); n->type = NODE_DOT_ASSIGN; n->line = line;
            n->data.dot_assign.obj = obj;
            strncpy(n->data.dot_assign.field, field, MAX_IDENT_LEN - 1);
            n->data.dot_assign.value = val;
            return n;
        }
        p->pos = saved; return NULL;
    }
    if (check(p, TOK_ASSIGN)) {'''

s = s.replace(old_index_assign_end, new_dot_assign)

with open('src/parser.c', 'w') as f:
    f.write(s)
print('parser.c patched')
PYEOF

###############################################################################
# Patch codegen.c - compile hashmap nodes and builtins
###############################################################################
python3 << 'PYEOF'
with open('src/codegen.c') as f:
    s = f.read()

# 1. Add NODE_HASHMAP_LIT compilation in compile_expr (after NODE_ARRAY_LIT)
old_arrlit_end = "            emit(c, BC_PUSH_ARRAY, node->data.array_lit.elems.count, NULL); break;"

new_arrlit_and_hashmap = '''            emit(c, BC_PUSH_ARRAY, node->data.array_lit.elems.count, NULL); break;
        case NODE_HASHMAP_LIT: {
            emit(c, BC_HASHMAP_NEW, node->data.hashmap_lit.keys.count, NULL);
            for (int i = 0; i < node->data.hashmap_lit.keys.count; i++) {
                compile_expr(c, node->data.hashmap_lit.keys.items[i]);
                compile_expr(c, node->data.hashmap_lit.values.items[i]);
                emit(c, BC_HASHMAP_SET, 0, NULL);
            }
            break;
        }
        case NODE_DOT_ACCESS: {
            compile_expr(c, node->data.dot_access.obj);
            emit(c, BC_PUSH_STR, 0, strdup(node->data.dot_access.field));
            emit(c, BC_HASHMAP_GET, 0, NULL);
            break;
        }'''

s = s.replace(old_arrlit_end, new_arrlit_and_hashmap)

# 2. Add keys(), delete(), has() builtins in NODE_CALL (before len check)
old_len_check = '''            // Builtin: len(x)
            if (strcmp(node->data.call.name, "len") == 0 && node->data.call.args.count == 1) {
                compile_expr(c, node->data.call.args.items[0]);
                emit(c, BC_ARRAY_LEN, 0, NULL);
                break;
            }'''

new_builtins = '''            // Builtin: keys(obj)
            if (strcmp(node->data.call.name, "keys") == 0 && node->data.call.args.count == 1) {
                compile_expr(c, node->data.call.args.items[0]);
                emit(c, BC_HASHMAP_KEYS, 0, NULL);
                break;
            }
            // Builtin: delete(obj, key)
            if (strcmp(node->data.call.name, "delete") == 0 && node->data.call.args.count == 2) {
                compile_expr(c, node->data.call.args.items[0]);
                compile_expr(c, node->data.call.args.items[1]);
                emit(c, BC_HASHMAP_DELETE, 0, NULL);
                emit(c, BC_DUP, 0, NULL);
                if (node->data.call.args.items[0]->type == NODE_IDENT) {
                    compile_store(c, node->data.call.args.items[0]->data.ident);
                } else { emit(c, BC_POP, 0, NULL); }
                break;
            }
            // Builtin: has(obj, key)
            if (strcmp(node->data.call.name, "has") == 0 && node->data.call.args.count == 2) {
                compile_expr(c, node->data.call.args.items[0]);
                compile_expr(c, node->data.call.args.items[1]);
                emit(c, BC_HASHMAP_HAS, 0, NULL);
                break;
            }
            // Builtin: len(x)
            if (strcmp(node->data.call.name, "len") == 0 && node->data.call.args.count == 1) {
                compile_expr(c, node->data.call.args.items[0]);
                emit(c, BC_ARRAY_LEN, 0, NULL);
                break;
            }'''

s = s.replace(old_len_check, new_builtins)

# 3. Add NODE_DOT_ASSIGN in compile_node (after NODE_INDEX_ASSIGN case)
old_index_assign_case = '''        case NODE_INDEX_ASSIGN: {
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

new_index_and_dot_assign = '''        case NODE_INDEX_ASSIGN: {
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
        case NODE_DOT_ASSIGN: {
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

s = s.replace(old_index_assign_case, new_index_and_dot_assign)

# 4. Handle bracket assign on hashmap: NODE_INDEX_ASSIGN should also work for hashmaps
# The existing BC_INDEX_SET in vm.c will be extended to handle hashmaps

with open('src/codegen.c', 'w') as f:
    f.write(s)
print('codegen.c patched')
PYEOF

###############################################################################
# Patch vm.c - implement hashmap opcodes
###############################################################################
python3 << 'PYEOF'
with open('src/vm.c') as f:
    s = f.read()

# 1. Add hashmap helper functions before vm_run
old_run = 'int vm_run(VM *vm) {'

new_hashmap_helpers = '''static Value make_hashmap(int cap) {
    Value v;
    v.type = VAL_HASHMAP;
    v.data.hashmap.len = 0;
    v.data.hashmap.cap = cap > 0 ? cap : 4;
    v.data.hashmap.keys = calloc(v.data.hashmap.cap, sizeof(char*));
    v.data.hashmap.values = calloc(v.data.hashmap.cap, sizeof(Value));
    return v;
}

static int hashmap_find(Value *hm, const char *key) {
    for (int i = 0; i < hm->data.hashmap.len; i++) {
        if (hm->data.hashmap.keys[i] && strcmp(hm->data.hashmap.keys[i], key) == 0) return i;
    }
    return -1;
}

static void hashmap_set(Value *hm, const char *key, Value val) {
    int idx = hashmap_find(hm, key);
    if (idx >= 0) {
        hm->data.hashmap.values[idx] = val;
        return;
    }
    if (hm->data.hashmap.len >= hm->data.hashmap.cap) {
        int nc = hm->data.hashmap.cap * 2;
        hm->data.hashmap.keys = realloc(hm->data.hashmap.keys, nc * sizeof(char*));
        hm->data.hashmap.values = realloc(hm->data.hashmap.values, nc * sizeof(Value));
        hm->data.hashmap.cap = nc;
    }
    hm->data.hashmap.keys[hm->data.hashmap.len] = strdup(key);
    hm->data.hashmap.values[hm->data.hashmap.len] = val;
    hm->data.hashmap.len++;
}

static Value hashmap_get(Value *hm, const char *key) {
    int idx = hashmap_find(hm, key);
    if (idx >= 0) return hm->data.hashmap.values[idx];
    Value null_val; null_val.type = VAL_NULL; return null_val;
}

int vm_run(VM *vm) {'''

s = s.replace(old_run, new_hashmap_helpers)

# 2. Add hashmap opcodes before BC_HALT
old_halt = '            case BC_HALT: return 0;'

new_hashmap_ops = '''            case BC_HASHMAP_NEW: {
                int n = (int)ins->operand;
                Value hm = make_hashmap(n > 0 ? n : 4);
                push(vm, hm);
                break;
            }
            case BC_HASHMAP_SET: {
                Value val = pop(vm);
                Value key_v = pop(vm);
                Value hm = pop(vm);
                if (hm.type != VAL_HASHMAP) { fprintf(stderr, "cannot set field on non-hashmap\\n"); return -1; }
                const char *key_s = (key_v.type == VAL_STR) ? key_v.data.sval : "";
                hashmap_set(&hm, key_s, val);
                push(vm, hm);
                break;
            }
            case BC_HASHMAP_GET: {
                Value key_v = pop(vm);
                Value hm = pop(vm);
                if (hm.type != VAL_HASHMAP) { fprintf(stderr, "cannot get field from non-hashmap\\n"); return -1; }
                const char *key_s = (key_v.type == VAL_STR) ? key_v.data.sval : "";
                push(vm, hashmap_get(&hm, key_s));
                break;
            }
            case BC_HASHMAP_KEYS: {
                Value hm = pop(vm);
                if (hm.type != VAL_HASHMAP) { fprintf(stderr, "keys() requires a hashmap\\n"); return -1; }
                Value arr;
                arr.type = VAL_ARRAY;
                arr.data.array.len = hm.data.hashmap.len;
                arr.data.array.items = malloc(hm.data.hashmap.len * sizeof(Value));
                for (int i = 0; i < hm.data.hashmap.len; i++) {
                    arr.data.array.items[i].type = VAL_STR;
                    arr.data.array.items[i].data.sval = strdup(hm.data.hashmap.keys[i]);
                }
                push(vm, arr);
                break;
            }
            case BC_HASHMAP_DELETE: {
                Value key_v = pop(vm);
                Value hm = pop(vm);
                if (hm.type != VAL_HASHMAP) { fprintf(stderr, "delete() requires a hashmap\\n"); return -1; }
                const char *key_s = (key_v.type == VAL_STR) ? key_v.data.sval : "";
                int idx = hashmap_find(&hm, key_s);
                if (idx >= 0) {
                    free(hm.data.hashmap.keys[idx]);
                    for (int i = idx; i < hm.data.hashmap.len - 1; i++) {
                        hm.data.hashmap.keys[i] = hm.data.hashmap.keys[i+1];
                        hm.data.hashmap.values[i] = hm.data.hashmap.values[i+1];
                    }
                    hm.data.hashmap.len--;
                    push(vm, hm);
                    push(vm, make_bool(1));
                } else {
                    push(vm, hm);
                    push(vm, make_bool(0));
                }
                break;
            }
            case BC_HASHMAP_HAS: {
                Value key_v = pop(vm);
                Value hm = pop(vm);
                if (hm.type != VAL_HASHMAP) { push(vm, make_bool(0)); break; }
                const char *key_s = (key_v.type == VAL_STR) ? key_v.data.sval : "";
                int idx = hashmap_find(&hm, key_s);
                push(vm, make_bool(idx >= 0));
                break;
            }
            case BC_HALT: return 0;'''

s = s.replace(old_halt, new_hashmap_ops)

# 3. Fix BC_INDEX_SET to also handle hashmap bracket assignment
old_index_set = '''            case BC_INDEX_SET: {
                Value val = pop(vm);
                Value idx = pop(vm);
                Value arr = pop(vm);
                if (arr.type != VAL_ARRAY) { fprintf(stderr, "cannot index-assign non-array\\n"); return -1; }
                int i = (int)value_to_int(idx);
                if (i < 0 || i >= arr.data.array.len) { fprintf(stderr, "index out of bounds: %d\\n", i); return -1; }
                arr.data.array.items[i] = val;
                push(vm, arr);
                break;
            }'''

new_index_set = '''            case BC_INDEX_SET: {
                Value val = pop(vm);
                Value idx = pop(vm);
                Value arr = pop(vm);
                if (arr.type == VAL_HASHMAP) {
                    const char *key_s = (idx.type == VAL_STR) ? idx.data.sval : "";
                    hashmap_set(&arr, key_s, val);
                    push(vm, arr);
                } else if (arr.type == VAL_ARRAY) {
                    int i = (int)value_to_int(idx);
                    if (i < 0 || i >= arr.data.array.len) { fprintf(stderr, "index out of bounds: %d\\n", i); return -1; }
                    arr.data.array.items[i] = val;
                    push(vm, arr);
                } else { fprintf(stderr, "cannot index-assign non-array/hashmap\\n"); return -1; }
                break;
            }'''

s = s.replace(old_index_set, new_index_set)

# 4. Fix BC_INDEX (array get) to also handle hashmap bracket read
old_array_get = '''            case BC_ARRAY_GET: {
                Value idx = pop(vm); Value arr = pop(vm);
                if (arr.type != VAL_ARRAY) { fprintf(stderr, "cannot index non-array\\n"); return -1; }
                int i = (int)value_to_int(idx);
                if (i < 0 || i >= arr.data.array.len) { fprintf(stderr, "index out of bounds: %d\\n", i); return -1; }
                push(vm, arr.data.array.items[i]); break;
            }'''

new_array_get = '''            case BC_ARRAY_GET: {
                Value idx = pop(vm); Value arr = pop(vm);
                if (arr.type == VAL_HASHMAP) {
                    const char *key_s = (idx.type == VAL_STR) ? idx.data.sval : "";
                    push(vm, hashmap_get(&arr, key_s));
                } else if (arr.type == VAL_ARRAY) {
                    int i = (int)value_to_int(idx);
                    if (i < 0 || i >= arr.data.array.len) { fprintf(stderr, "index out of bounds: %d\\n", i); return -1; }
                    push(vm, arr.data.array.items[i]);
                } else { fprintf(stderr, "cannot index non-array/hashmap\\n"); return -1; }
                break;
            }'''

s = s.replace(old_array_get, new_array_get)

# 5. Add print support for hashmap
old_print_closure = '        case VAL_CLOSURE: printf("<closure>"); break;'
new_print = '''        case VAL_CLOSURE: printf("<closure>"); break;
        case VAL_HASHMAP: printf("{...}"); break;'''
s = s.replace(old_print_closure, new_print)

# 6. Fix value_truthy for hashmap (truthy if non-empty)
old_closure_truthy = '        case VAL_CLOSURE: return 1;'
new_truthy = '        case VAL_CLOSURE: return 1;\n        case VAL_HASHMAP: return v.data.hashmap.len > 0;'
s = s.replace(old_closure_truthy, new_truthy)

# 7. Fix BC_ARRAY_LEN to handle hashmap (len of a hashmap = number of keys)
old_array_len = '''            case BC_ARRAY_LEN: {
                Value arr = pop(vm);
                if (arr.type == VAL_ARRAY) { push(vm, make_int(arr.data.array.len)); }
                else if (arr.type == VAL_STR) { push(vm, make_int((int64_t)strlen(arr.data.sval))); }
                else { push(vm, make_int(0)); }
                break;
            }'''

new_array_len = '''            case BC_ARRAY_LEN: {
                Value arr = pop(vm);
                if (arr.type == VAL_ARRAY) { push(vm, make_int(arr.data.array.len)); }
                else if (arr.type == VAL_STR) { push(vm, make_int((int64_t)strlen(arr.data.sval))); }
                else if (arr.type == VAL_HASHMAP) { push(vm, make_int(arr.data.hashmap.len)); }
                else { push(vm, make_int(0)); }
                break;
            }'''

s = s.replace(old_array_len, new_array_len)

# 8. Fix BC_INDEX opcode to handle hashmap bracket access
old_bc_index = '''            case BC_INDEX: {
                Value idx = pop(vm); Value obj = pop(vm);
                if (obj.type != VAL_ARRAY) { fprintf(stderr, "cannot index non-array\\n"); return -1; }
                int i = (int)value_to_int(idx);
                if (i < 0 || i >= obj.data.array.len) { fprintf(stderr, "index out of bounds: %d\\n", i); return -1; }
                push(vm, obj.data.array.items[i]); break;
            }'''

new_bc_index = '''            case BC_INDEX: {
                Value idx = pop(vm); Value obj = pop(vm);
                if (obj.type == VAL_HASHMAP) {
                    const char *key_s = (idx.type == VAL_STR) ? idx.data.sval : "";
                    push(vm, hashmap_get(&obj, key_s));
                } else if (obj.type == VAL_ARRAY) {
                    int i = (int)value_to_int(idx);
                    if (i < 0 || i >= obj.data.array.len) { fprintf(stderr, "index out of bounds: %d\\n", i); return -1; }
                    push(vm, obj.data.array.items[i]);
                } else { fprintf(stderr, "cannot index non-array/hashmap\\n"); return -1; }
                break;
            }'''

s = s.replace(old_bc_index, new_bc_index)

# 9. Handle for..in on hashmap in NODE_FOR_IN codegen
# This is tricky - the codegen emits BC_ARRAY_LEN for the loop bound.
# For hashmaps, BC_ARRAY_LEN already returns # of keys (step 7).
# But accessing hashmap by integer index won't work - we need BC_HASHMAP_KEYS first.
# Actually, the simplest approach: in the FOR_IN codegen, before the loop,
# if the iterable could be a hashmap, we should call keys() on it and iterate that.
# But we can't know at compile time. So at runtime, we handle it:
# The for..in loop uses BC_ARRAY_LEN (now works for hashmaps) and BC_ARRAY_GET.
# But BC_ARRAY_GET on a hashmap with an integer index won't work right.
# Solution: make for..in on hashmap iterate keys by converting to keys array at runtime.
# We can do this in the codegen by emitting BC_HASHMAP_KEYS conditionally...
# Actually, the cleanest fix: make BC_ARRAY_GET on a hashmap with int index return the key at that index.
# Let's update BC_ARRAY_GET to handle: hashmap[int] -> keys[i] (for iteration)

# Actually let me update the approach: for..in already does:
# 1. Store iterable in arr_slot
# 2. var starts at 0, increments to len(arr)
# 3. Loop var IS the index
# For hashmap iteration, if we emit BC_HASHMAP_KEYS before storing, the rest works.
# But that only works if we know it's a hashmap at compile time.
# Simplest approach: make BC_ARRAY_GET on hashmap with int index return keys[index].
# Then for..in on a hashmap would iterate integer indices, and accessing hashmap[i] returns key_i.
# That's weird.

# Better: Let's just store it differently. When for..in is on a hashmap, the var should iterate keys.
# Cleanest: Add a runtime check in the loop. Actually, the instruction says:
# "for..in on a hash map iterates over its keys (strings)"
# So var should be the key string, not an index.

# The easiest implementation: emit a BC_HASHMAP_KEYS before storing to arr_slot.
# But we can't know at compile time... unless we add a runtime opcode.
# Let's add a BC_TO_KEYS opcode that: if value is hashmap, converts to keys array; else keeps it.
# Insert this after compile_expr(iterable) in NODE_FOR_IN.

# Actually even simpler: in the for_in codegen, after compiling the iterable,
# we can always emit BC_HASHMAP_KEYS-or-passthrough. But we need a new opcode.
# Let's call it BC_ITER_PREPARE: if hashmap, convert to keys array. If array, leave as-is.
# Hmm, that adds complexity.

# Simplest hack: update BC_ARRAY_GET to handle hashmap access by int index
# returning the key at that position. And BC_ARRAY_LEN already returns # keys for hashmap.
# Then for..in iterates 0..len-1 and the var holds 0,1,2... which are indices.
# The user then does obj[k] where k is an int which... won't match any string key.

# OK I think the correct approach is:
# Add a new opcode or tweak codegen. Let me add BC_ITER_KEYS that converts hashmap to keys array.
# Emit it right after the iterable in NODE_FOR_IN. For arrays it's a no-op, for hashmaps it returns keys.

# Let me patch the codegen's NODE_FOR_IN to emit an extra opcode after compile_expr(iterable).
# Wait, but the codegen was written in round_3 solve.sh which we don't want to modify here.
# We need to add this to round_4's patch.

# Actually re-reading the codegen for NODE_FOR_IN (post-round-3):
# It stores the iterable array and iterates indices 0..len-1.
# The loop var IS the index itself (not arr[idx]).
# So for arrays: var = 0, 1, 2, ...  (user does arr[var] to get values)
# For hashmaps: we want var = "a", "b", "c", ... (the keys)
#
# The cleanest fix: in VM's BC_ARRAY_LEN, if hashmap return len (done).
# Then we need the loop to assign var = key[i] instead of var = i.
# But the for..in codegen just assigns var = idx (a counter).
#
# So we need to change the for..in codegen to:
# If the iterable is a hashmap, do something different.
# But we can't know at compile time.
#
# Simplest runtime solution: Add a BC_FORIN_VAR opcode that:
# Takes arr_slot, idx_slot on stack. If arr is array, pushes idx. If hashmap, pushes keys[idx].
# Then store to var_slot.
#
# Actually, let me just take the simplest approach that works:
# In the round 4 codegen patch, modify NODE_FOR_IN to emit a "prepare iterable" step
# that converts hashmaps to their keys array. Then iteration works normally.
# We add BC_ITER_PREPARE: pop value, if hashmap push keys(value), else push value unchanged.

with open('src/vm.c', 'w') as f:
    f.write(s)
print('vm.c patched (partial)')
PYEOF

# Now add BC_ITER_PREPARE opcode
python3 << 'PYEOF'
with open('src/common.h') as f:
    s = f.read()

s = s.replace('BC_HASHMAP_NEW, BC_HASHMAP_SET, BC_HASHMAP_GET, BC_HASHMAP_KEYS, BC_HASHMAP_DELETE, BC_HASHMAP_HAS',
              'BC_HASHMAP_NEW, BC_HASHMAP_SET, BC_HASHMAP_GET, BC_HASHMAP_KEYS, BC_HASHMAP_DELETE, BC_HASHMAP_HAS, BC_ITER_PREPARE')

with open('src/common.h', 'w') as f:
    f.write(s)
print('common.h: added BC_ITER_PREPARE')
PYEOF

python3 << 'PYEOF'
with open('src/vm.c') as f:
    s = f.read()

# Add BC_ITER_PREPARE before BC_HALT
old_halt = '            case BC_HALT: return 0;'
new_iter = '''            case BC_ITER_PREPARE: {
                Value v = pop(vm);
                if (v.type == VAL_HASHMAP) {
                    Value arr;
                    arr.type = VAL_ARRAY;
                    arr.data.array.len = v.data.hashmap.len;
                    arr.data.array.items = malloc(v.data.hashmap.len * sizeof(Value));
                    for (int i = 0; i < v.data.hashmap.len; i++) {
                        arr.data.array.items[i].type = VAL_STR;
                        arr.data.array.items[i].data.sval = strdup(v.data.hashmap.keys[i]);
                    }
                    push(vm, arr);
                } else if (v.type == VAL_ARRAY) {
                    Value idx_arr;
                    idx_arr.type = VAL_ARRAY;
                    idx_arr.data.array.len = v.data.array.len;
                    idx_arr.data.array.items = malloc(v.data.array.len * sizeof(Value));
                    for (int i = 0; i < v.data.array.len; i++) {
                        idx_arr.data.array.items[i] = make_int(i);
                    }
                    push(vm, idx_arr);
                } else {
                    push(vm, v);
                }
                break;
            }
            case BC_HALT: return 0;'''

s = s.replace(old_halt, new_iter)

with open('src/vm.c', 'w') as f:
    f.write(s)
print('vm.c: added BC_ITER_PREPARE')
PYEOF

# Now patch codegen to emit BC_ITER_PREPARE in NODE_FOR_IN after compiling iterable
python3 << 'PYEOF'
with open('src/codegen.c') as f:
    s = f.read()

# In NODE_FOR_IN, after compile_expr(iterable), before storing to arr_slot,
# we need to emit BC_ITER_PREPARE. The iterable is compiled and left on stack,
# then stored to arr_slot. We insert BC_ITER_PREPARE between compile and store.
# The current pattern: compile_expr puts iterable on stack, then it's stored as the local.
# Looking at the for_in codegen:
#   int arr_slot = add_local(c, "__forin_arr");
#   compile_expr(c, node->data.for_in.iterable);
# The add_local allocates slot, compile_expr pushes value which goes to that slot.
# We need to emit BC_ITER_PREPARE after compile_expr but before the next instruction.

# Find the specific pattern in NODE_FOR_IN
old_forin_iter = '''        case NODE_FOR_IN: {
            int old_lc = c->local_count;
            c->scope_depth++;

            int arr_slot = add_local(c, "__forin_arr");
            compile_expr(c, node->data.for_in.iterable);'''

new_forin_iter = '''        case NODE_FOR_IN: {
            int old_lc = c->local_count;
            c->scope_depth++;

            int arr_slot = add_local(c, "__forin_arr");
            compile_expr(c, node->data.for_in.iterable);
            emit(c, BC_ITER_PREPARE, 0, NULL);'''

s = s.replace(old_forin_iter, new_forin_iter)

# Also change the for..in loop body to iterate VALUES of the prepared array
# (after BC_ITER_PREPARE, arrays become [0,1,2,...] and hashmaps become ["k1","k2",...])
# The current for..in uses var as a simple counter. We need: var = prepared_arr[idx].
old_forin_body = '''            int var_slot = add_local(c, node->data.for_in.var_name);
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
            emit(c, BC_STORE_LOCAL, var_slot, NULL);'''

new_forin_body = '''            int idx_slot = add_local(c, "__forin_idx");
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
            emit(c, BC_STORE_LOCAL, idx_slot, NULL);'''

s = s.replace(old_forin_body, new_forin_body)

with open('src/codegen.c', 'w') as f:
    f.write(s)
print('codegen.c: added BC_ITER_PREPARE to for..in')
PYEOF

# Fix the delete builtin codegen - delete returns the bool result, not the hashmap
# The current codegen for delete does: compile obj, compile key, BC_HASHMAP_DELETE, BC_DUP, compile_store
# But BC_HASHMAP_DELETE pushes [modified_hm, bool_result] on stack.
# We need: pop bool_result, store hm back, push bool_result back as the expression value.
python3 << 'PYEOF'
with open('src/codegen.c') as f:
    s = f.read()

old_delete = '''            // Builtin: delete(obj, key)
            if (strcmp(node->data.call.name, "delete") == 0 && node->data.call.args.count == 2) {
                compile_expr(c, node->data.call.args.items[0]);
                compile_expr(c, node->data.call.args.items[1]);
                emit(c, BC_HASHMAP_DELETE, 0, NULL);
                emit(c, BC_DUP, 0, NULL);
                if (node->data.call.args.items[0]->type == NODE_IDENT) {
                    compile_store(c, node->data.call.args.items[0]->data.ident);
                } else { emit(c, BC_POP, 0, NULL); }
                break;
            }'''

# After BC_HASHMAP_DELETE: stack = [..., modified_hm, bool_result]
# We need to: swap them, store hm, leave bool on top
# We don't have a SWAP opcode. Let's use a different approach:
# Store bool to a temp, store hm back, load bool.
# Or simpler: change BC_HASHMAP_DELETE to only push the bool, and modify hm in place.
# Since hm is shared (pointer), modifying it in place inside BC_HASHMAP_DELETE already
# modifies the shared storage. So we just need to push bool and not push hm at all.
# Let's fix BC_HASHMAP_DELETE in vm.c to not push hm, only push bool.

new_delete = '''            // Builtin: delete(obj, key)
            if (strcmp(node->data.call.name, "delete") == 0 && node->data.call.args.count == 2) {
                compile_expr(c, node->data.call.args.items[0]);
                compile_expr(c, node->data.call.args.items[1]);
                emit(c, BC_HASHMAP_DELETE, 0, NULL);
                break;
            }'''

s = s.replace(old_delete, new_delete)

with open('src/codegen.c', 'w') as f:
    f.write(s)
print('codegen.c: fixed delete builtin')
PYEOF

# Fix BC_HASHMAP_DELETE in vm.c to just push bool (hm is modified in place via shared pointer)
python3 << 'PYEOF'
with open('src/vm.c') as f:
    s = f.read()

old_delete_vm = '''            case BC_HASHMAP_DELETE: {
                Value key_v = pop(vm);
                Value hm = pop(vm);
                if (hm.type != VAL_HASHMAP) { fprintf(stderr, "delete() requires a hashmap\\n"); return -1; }
                const char *key_s = (key_v.type == VAL_STR) ? key_v.data.sval : "";
                int idx = hashmap_find(&hm, key_s);
                if (idx >= 0) {
                    free(hm.data.hashmap.keys[idx]);
                    for (int i = idx; i < hm.data.hashmap.len - 1; i++) {
                        hm.data.hashmap.keys[i] = hm.data.hashmap.keys[i+1];
                        hm.data.hashmap.values[i] = hm.data.hashmap.values[i+1];
                    }
                    hm.data.hashmap.len--;
                    push(vm, hm);
                    push(vm, make_bool(1));
                } else {
                    push(vm, hm);
                    push(vm, make_bool(0));
                }
                break;
            }'''

# Since hashmap uses shared pointers (like arrays), modifying hm in place
# via the pointers will be visible everywhere. But we popped it off the stack,
# so the variable still holds the old Value struct with the same pointers.
# Actually no - the Value struct for hashmap has keys/values pointers.
# If we pop the hm Value, modify through its pointers (realloc/shift),
# the original variable's copy of the Value still points to the same memory.
# So deletion through pointers IS visible. We just need to push bool result.
# But wait - we also need to update the len field in the caller's copy.
# The caller's copy still has the old len. This is the same shallow-copy issue as arrays.
# Since we can't easily fix this without a different memory model, let's keep it simple:
# push modified hm back AND bool, then in codegen we handle the stack properly.
# Actually, let's just push bool. The modification to .len happens through the pointer...
# Wait no, .len is stored by value in the Value struct, not behind a pointer.
# So reducing len in our local copy doesn't affect other copies.
#
# OK, since arrays have the same issue (shallow copy shares items pointer),
# let's just push the modified hm back and then push bool.
# Then in codegen: after BC_HASHMAP_DELETE, stack has [hm, bool].
# We need to store hm back and leave bool. Use a swap approach.
# Actually let's just not support delete modifying the original... or
# let's store hm back in the opcode itself.
#
# Simplest: change the opcode to store hm back at a specific local slot.
# Too complex. Let me just accept that delete needs the caller to
# re-assign: let result = delete(obj, key) leaves just bool on stack,
# and we store modified hm back using compile_store in codegen.
# Stack after BC_HASHMAP_DELETE: [modified_hm, bool]
# codegen: BC_HASHMAP_DELETE, then swap somehow, store hm, leave bool.
# We don't have swap. Let's store bool to temp, store hm, load bool.
# But we don't have temp storage...
#
# OK simplest correct approach: keep BC_HASHMAP_DELETE pushing [hm, bool].
# In codegen:
# 1. After BC_HASHMAP_DELETE, stack = [..., hm, bool]
# 2. We need a local to hold the bool temporarily.
# Actually even simpler - use a different stack discipline:
# BC_HASHMAP_DELETE pops key and obj, modifies obj, pushes obj back, then pushes bool.
# Codegen: after BC_HASHMAP_DELETE we have [..., obj, bool]
# We want to store obj back and keep bool as the expression result.
# So we emit: BC_HASHMAP_DELETE, then store-second-from-top.
# We don't have that. Let me just redefine:
# BC_HASHMAP_DELETE will push ONLY bool on stack.
# The modification to hm is done in place through shared pointers.
# For the .len update, we'll store it back separately.
#
# Actually the simplest thing: make BC_HASHMAP_DELETE push [hm, bool],
# then in codegen we store hm and pop it, leaving bool.
# Codegen pattern:
#   compile obj -> stack [..., obj]
#   compile key -> stack [..., obj, key]
#   BC_HASHMAP_DELETE -> stack [..., hm_modified, bool]
#   swap: not available...
#
# Let me just restructure. Make BC_HASHMAP_DELETE push [bool, hm] (reversed order).
# Then codegen: BC_HASHMAP_DELETE, compile_store(obj_name) [stores hm], leaves bool.
# That's clean!

new_delete_vm = '''            case BC_HASHMAP_DELETE: {
                Value key_v = pop(vm);
                Value hm = pop(vm);
                if (hm.type != VAL_HASHMAP) { fprintf(stderr, "delete() requires a hashmap\\n"); return -1; }
                const char *key_s = (key_v.type == VAL_STR) ? key_v.data.sval : "";
                int idx = hashmap_find(&hm, key_s);
                int found = (idx >= 0);
                if (found) {
                    free(hm.data.hashmap.keys[idx]);
                    for (int i = idx; i < hm.data.hashmap.len - 1; i++) {
                        hm.data.hashmap.keys[i] = hm.data.hashmap.keys[i+1];
                        hm.data.hashmap.values[i] = hm.data.hashmap.values[i+1];
                    }
                    hm.data.hashmap.len--;
                }
                push(vm, make_bool(found));
                push(vm, hm);
                break;
            }'''

s = s.replace(old_delete_vm, new_delete_vm)

with open('src/vm.c', 'w') as f:
    f.write(s)
print('vm.c: fixed BC_HASHMAP_DELETE stack order')
PYEOF

# Now fix codegen for delete to match new stack order: [bool, hm]
# After BC_HASHMAP_DELETE: stack = [..., bool, hm]
# Store hm back to obj variable, then we're left with bool on top.
python3 << 'PYEOF'
with open('src/codegen.c') as f:
    s = f.read()

old_delete2 = '''            // Builtin: delete(obj, key)
            if (strcmp(node->data.call.name, "delete") == 0 && node->data.call.args.count == 2) {
                compile_expr(c, node->data.call.args.items[0]);
                compile_expr(c, node->data.call.args.items[1]);
                emit(c, BC_HASHMAP_DELETE, 0, NULL);
                break;
            }'''

new_delete2 = '''            // Builtin: delete(obj, key) -> pushes [bool, hm]; store hm back, leave bool
            if (strcmp(node->data.call.name, "delete") == 0 && node->data.call.args.count == 2) {
                compile_expr(c, node->data.call.args.items[0]);
                compile_expr(c, node->data.call.args.items[1]);
                emit(c, BC_HASHMAP_DELETE, 0, NULL);
                if (node->data.call.args.items[0]->type == NODE_IDENT) {
                    compile_store(c, node->data.call.args.items[0]->data.ident);
                } else { emit(c, BC_POP, 0, NULL); }
                break;
            }'''

s = s.replace(old_delete2, new_delete2)

with open('src/codegen.c', 'w') as f:
    f.write(s)
print('codegen.c: fixed delete codegen for new stack order')
PYEOF

###############################################################################
# Patch vm.c again - key coercion and shared hashmap backing for reference semantics
###############################################################################
python3 << 'PYEOF'
with open('src/vm.c') as f:
    s = f.read()

s = s.replace(
    "static int value_is_integer_like(Value v) {\n    return v.type == VAL_INT || v.type == VAL_BOOL;\n}\n",
    "static int value_is_integer_like(Value v) {\n    return v.type == VAL_INT || v.type == VAL_BOOL;\n}\n\nstatic int hashmap_len(Value *hm);\n"
)

old_helpers = '''static Value make_hashmap(int cap) {
    Value v;
    v.type = VAL_HASHMAP;
    v.data.hashmap.len = 0;
    v.data.hashmap.cap = cap > 0 ? cap : 4;
    v.data.hashmap.keys = calloc(v.data.hashmap.cap, sizeof(char*));
    v.data.hashmap.values = calloc(v.data.hashmap.cap, sizeof(Value));
    return v;
}

static int hashmap_find(Value *hm, const char *key) {
    for (int i = 0; i < hm->data.hashmap.len; i++) {
        if (hm->data.hashmap.keys[i] && strcmp(hm->data.hashmap.keys[i], key) == 0) return i;
    }
    return -1;
}

static void hashmap_set(Value *hm, const char *key, Value val) {
    int idx = hashmap_find(hm, key);
    if (idx >= 0) {
        hm->data.hashmap.values[idx] = val;
        return;
    }
    if (hm->data.hashmap.len >= hm->data.hashmap.cap) {
        int nc = hm->data.hashmap.cap * 2;
        hm->data.hashmap.keys = realloc(hm->data.hashmap.keys, nc * sizeof(char*));
        hm->data.hashmap.values = realloc(hm->data.hashmap.values, nc * sizeof(Value));
        hm->data.hashmap.cap = nc;
    }
    hm->data.hashmap.keys[hm->data.hashmap.len] = strdup(key);
    hm->data.hashmap.values[hm->data.hashmap.len] = val;
    hm->data.hashmap.len++;
}

static Value hashmap_get(Value *hm, const char *key) {
    int idx = hashmap_find(hm, key);
    if (idx >= 0) return hm->data.hashmap.values[idx];
    Value null_val; null_val.type = VAL_NULL; return null_val;
}'''

new_helpers = r'''typedef struct {
    char **keys;
    Value *values;
    int len;
    int cap;
} HashMapBacking;

typedef struct {
    char **alias_keys;
    HashMapBacking *backing;
} HashMapAlias;

static HashMapAlias hashmap_aliases[2048];
static int hashmap_alias_count = 0;

static void hashmap_remember_alias(char **keys, HashMapBacking *backing) {
    if (!keys || !backing) return;
    for (int i = 0; i < hashmap_alias_count; i++) {
        if (hashmap_aliases[i].alias_keys == keys) {
            hashmap_aliases[i].backing = backing;
            return;
        }
    }
    if (hashmap_alias_count < 2048) {
        hashmap_aliases[hashmap_alias_count].alias_keys = keys;
        hashmap_aliases[hashmap_alias_count].backing = backing;
        hashmap_alias_count++;
    }
}

static void hashmap_sync(Value *hm, HashMapBacking *backing) {
    hm->data.hashmap.keys = backing->keys;
    hm->data.hashmap.values = backing->values;
    hm->data.hashmap.len = backing->len;
    hm->data.hashmap.cap = backing->cap;
}

static HashMapBacking *hashmap_backing(Value *hm) {
    if (hm->type != VAL_HASHMAP) return NULL;
    for (int i = 0; i < hashmap_alias_count; i++) {
        if (hashmap_aliases[i].alias_keys == hm->data.hashmap.keys) {
            hashmap_sync(hm, hashmap_aliases[i].backing);
            return hashmap_aliases[i].backing;
        }
    }
    HashMapBacking *backing = malloc(sizeof(HashMapBacking));
    backing->keys = hm->data.hashmap.keys;
    backing->values = hm->data.hashmap.values;
    backing->len = hm->data.hashmap.len;
    backing->cap = hm->data.hashmap.cap;
    hashmap_remember_alias(hm->data.hashmap.keys, backing);
    return backing;
}

static const char *value_to_key_string(Value v, char *buf, size_t buf_size) {
    switch (v.type) {
        case VAL_STR: return v.data.sval;
        case VAL_INT:
            snprintf(buf, buf_size, "%lld", (long long)v.data.ival);
            return buf;
        case VAL_BOOL:
            return v.data.bval ? "true" : "false";
        case VAL_NULL:
            return "null";
        case VAL_CLOSURE:
            return "<closure>";
        case VAL_ARRAY:
            return "[array]";
        case VAL_HASHMAP:
            return "{hashmap}";
    }
    return "";
}

static Value make_hashmap(int cap) {
    Value v;
    v.type = VAL_HASHMAP;
    v.data.hashmap.len = 0;
    v.data.hashmap.cap = cap > 0 ? cap : 4;
    v.data.hashmap.keys = calloc(v.data.hashmap.cap, sizeof(char*));
    v.data.hashmap.values = calloc(v.data.hashmap.cap, sizeof(Value));
    HashMapBacking *backing = malloc(sizeof(HashMapBacking));
    backing->keys = v.data.hashmap.keys;
    backing->values = v.data.hashmap.values;
    backing->len = 0;
    backing->cap = v.data.hashmap.cap;
    hashmap_remember_alias(v.data.hashmap.keys, backing);
    return v;
}

static int hashmap_find(Value *hm, const char *key) {
    HashMapBacking *backing = hashmap_backing(hm);
    for (int i = 0; i < backing->len; i++) {
        if (backing->keys[i] && strcmp(backing->keys[i], key) == 0) return i;
    }
    return -1;
}

static int hashmap_len(Value *hm) {
    HashMapBacking *backing = hashmap_backing(hm);
    return backing ? backing->len : 0;
}

static void hashmap_set(Value *hm, const char *key, Value val) {
    HashMapBacking *backing = hashmap_backing(hm);
    int idx = hashmap_find(hm, key);
    if (idx >= 0) {
        backing->values[idx] = val;
        hashmap_sync(hm, backing);
        return;
    }
    if (backing->len >= backing->cap) {
        int nc = backing->cap * 2;
        char **old_keys = backing->keys;
        backing->keys = realloc(backing->keys, nc * sizeof(char*));
        backing->values = realloc(backing->values, nc * sizeof(Value));
        backing->cap = nc;
        hashmap_remember_alias(old_keys, backing);
        hashmap_remember_alias(backing->keys, backing);
    }
    backing->keys[backing->len] = strdup(key);
    backing->values[backing->len] = val;
    backing->len++;
    hashmap_sync(hm, backing);
}

static Value hashmap_get(Value *hm, const char *key) {
    HashMapBacking *backing = hashmap_backing(hm);
    int idx = hashmap_find(hm, key);
    if (idx >= 0) return backing->values[idx];
    Value null_val; null_val.type = VAL_NULL; return null_val;
}

static int hashmap_delete(Value *hm, const char *key) {
    HashMapBacking *backing = hashmap_backing(hm);
    int idx = hashmap_find(hm, key);
    if (idx < 0) return 0;
    free(backing->keys[idx]);
    for (int i = idx; i < backing->len - 1; i++) {
        backing->keys[i] = backing->keys[i + 1];
        backing->values[i] = backing->values[i + 1];
    }
    backing->len--;
    hashmap_sync(hm, backing);
    return 1;
}

static Value hashmap_keys_array(Value *hm) {
    HashMapBacking *backing = hashmap_backing(hm);
    Value arr;
    arr.type = VAL_ARRAY;
    arr.data.array.len = backing->len;
    arr.data.array.items = malloc(backing->len * sizeof(Value));
    for (int i = 0; i < backing->len; i++) {
        arr.data.array.items[i].type = VAL_STR;
        arr.data.array.items[i].data.sval = strdup(backing->keys[i]);
    }
    return arr;
}'''

s = s.replace(old_helpers, new_helpers)

s = s.replace('case VAL_HASHMAP: return v.data.hashmap.len > 0;', 'case VAL_HASHMAP: return hashmap_len(&v) > 0;')
s = s.replace('const char *key_s = (idx.type == VAL_STR) ? idx.data.sval : "";', 'char key_buf[64]; const char *key_s = value_to_key_string(idx, key_buf, sizeof(key_buf));')
s = s.replace('const char *key_s = (key_v.type == VAL_STR) ? key_v.data.sval : "";', 'char key_buf[64]; const char *key_s = value_to_key_string(key_v, key_buf, sizeof(key_buf));')
s = s.replace('else if (arr.type == VAL_HASHMAP) { push(vm, make_int(arr.data.hashmap.len)); }', 'else if (arr.type == VAL_HASHMAP) { push(vm, make_int(hashmap_len(&arr))); }')

old_keys_case = '''            case BC_HASHMAP_KEYS: {
                Value hm = pop(vm);
                if (hm.type != VAL_HASHMAP) { fprintf(stderr, "keys() requires a hashmap\\n"); return -1; }
                Value arr;
                arr.type = VAL_ARRAY;
                arr.data.array.len = hm.data.hashmap.len;
                arr.data.array.items = malloc(hm.data.hashmap.len * sizeof(Value));
                for (int i = 0; i < hm.data.hashmap.len; i++) {
                    arr.data.array.items[i].type = VAL_STR;
                    arr.data.array.items[i].data.sval = strdup(hm.data.hashmap.keys[i]);
                }
                push(vm, arr);
                break;
            }'''

new_keys_case = '''            case BC_HASHMAP_KEYS: {
                Value hm = pop(vm);
                if (hm.type != VAL_HASHMAP) { fprintf(stderr, "keys() requires a hashmap\\n"); return -1; }
                push(vm, hashmap_keys_array(&hm));
                break;
            }'''

s = s.replace(old_keys_case, new_keys_case)

old_delete_case = '''            case BC_HASHMAP_DELETE: {
                Value key_v = pop(vm);
                Value hm = pop(vm);
                if (hm.type != VAL_HASHMAP) { fprintf(stderr, "delete() requires a hashmap\\n"); return -1; }
                const char *key_s = (key_v.type == VAL_STR) ? key_v.data.sval : "";
                int idx = hashmap_find(&hm, key_s);
                int found = (idx >= 0);
                if (found) {
                    free(hm.data.hashmap.keys[idx]);
                    for (int i = idx; i < hm.data.hashmap.len - 1; i++) {
                        hm.data.hashmap.keys[i] = hm.data.hashmap.keys[i+1];
                        hm.data.hashmap.values[i] = hm.data.hashmap.values[i+1];
                    }
                    hm.data.hashmap.len--;
                }
                push(vm, make_bool(found));
                push(vm, hm);
                break;
            }'''

new_delete_case = '''            case BC_HASHMAP_DELETE: {
                Value key_v = pop(vm);
                Value hm = pop(vm);
                if (hm.type != VAL_HASHMAP) { fprintf(stderr, "delete() requires a hashmap\\n"); return -1; }
                char key_buf[64]; const char *key_s = value_to_key_string(key_v, key_buf, sizeof(key_buf));
                int found = hashmap_delete(&hm, key_s);
                push(vm, make_bool(found));
                push(vm, hm);
                break;
            }'''

s = s.replace(old_delete_case, new_delete_case)

old_delete_case2 = '''            case BC_HASHMAP_DELETE: {
                Value key_v = pop(vm);
                Value hm = pop(vm);
                if (hm.type != VAL_HASHMAP) { fprintf(stderr, "delete() requires a hashmap\\n"); return -1; }
                char key_buf[64]; const char *key_s = value_to_key_string(key_v, key_buf, sizeof(key_buf));
                int idx = hashmap_find(&hm, key_s);
                int found = (idx >= 0);
                if (found) {
                    free(hm.data.hashmap.keys[idx]);
                    for (int i = idx; i < hm.data.hashmap.len - 1; i++) {
                        hm.data.hashmap.keys[i] = hm.data.hashmap.keys[i+1];
                        hm.data.hashmap.values[i] = hm.data.hashmap.values[i+1];
                    }
                    hm.data.hashmap.len--;
                }
                push(vm, make_bool(found));
                push(vm, hm);
                break;
            }'''

s = s.replace(old_delete_case2, new_delete_case)

old_iter_prepare = '''            case BC_ITER_PREPARE: {
                Value v = pop(vm);
                if (v.type == VAL_HASHMAP) {
                    Value arr;
                    arr.type = VAL_ARRAY;
                    arr.data.array.len = v.data.hashmap.len;
                    arr.data.array.items = malloc(v.data.hashmap.len * sizeof(Value));
                    for (int i = 0; i < v.data.hashmap.len; i++) {
                        arr.data.array.items[i].type = VAL_STR;
                        arr.data.array.items[i].data.sval = strdup(v.data.hashmap.keys[i]);
                    }
                    push(vm, arr);
                } else if (v.type == VAL_ARRAY) {'''

new_iter_prepare = '''            case BC_ITER_PREPARE: {
                Value v = pop(vm);
                if (v.type == VAL_HASHMAP) {
                    push(vm, hashmap_keys_array(&v));
                } else if (v.type == VAL_ARRAY) {'''

s = s.replace(old_iter_prepare, new_iter_prepare)

with open('src/vm.c', 'w') as f:
    f.write(s)
print('vm.c: fixed hashmap key coercion and shared backing semantics')
PYEOF

###############################################################################
# Build and verify
###############################################################################
make clean && make
echo "Build successful"
