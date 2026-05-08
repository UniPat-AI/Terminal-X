#!/bin/bash
set -e
cd /app

###############################################################################
# Patch common.h - add NODE_METHOD_CALL and BC_METHOD_CALL
###############################################################################
python3 << 'PYEOF'
with open('src/common.h') as f:
    s = f.read()

# 1. Add NODE_METHOD_CALL after NODE_DOT_ASSIGN (end of NodeType enum)
s = s.replace(
    'NODE_HASHMAP_LIT, NODE_DOT_ACCESS, NODE_DOT_ASSIGN\n} NodeType;',
    'NODE_HASHMAP_LIT, NODE_DOT_ACCESS, NODE_DOT_ASSIGN, NODE_METHOD_CALL\n} NodeType;'
)

# 2. Add method_call struct to ASTNode union (after dot_assign)
s = s.replace(
    '        struct { struct ASTNode *obj; char field[MAX_IDENT_LEN]; struct ASTNode *value; } dot_assign;\n    } data;',
    '        struct { struct ASTNode *obj; char field[MAX_IDENT_LEN]; struct ASTNode *value; } dot_assign;\n        struct { struct ASTNode *obj; char method[MAX_IDENT_LEN]; NodeList args; } method_call;\n    } data;'
)

# 3. Add BC_METHOD_CALL opcode (before BC_MAKE_CELL)
s = s.replace(
    'BC_ITER_PREPARE, BC_MAKE_CELL',
    'BC_ITER_PREPARE, BC_METHOD_CALL, BC_MAKE_CELL'
)

with open('src/common.h', 'w') as f:
    f.write(s)
print('common.h patched')
PYEOF

###############################################################################
# Patch parser.c - add method call detection in ident DOT chaining,
#                  and add general postfix chaining after parse_primary
###############################################################################
python3 << 'PYEOF'
with open('src/parser.c') as f:
    s = f.read()

# 1. Modify the ident DOT-after-bracket chaining.
#    Lines 55-65 in the actual file (inside parse_primary, after ident[idx]).
old_chain1 = """            while (check(p, TOK_LBRACKET) || check(p, TOK_DOT)) {
                if (check(p, TOK_DOT)) { p->pos++;
                    ASTNode *da = ast_alloc(); da->type = NODE_DOT_ACCESS; da->line = n->line;
                    da->data.dot_access.obj = n; strncpy(da->data.dot_access.field, current(p)->text, MAX_IDENT_LEN - 1);
                    p->pos++; n = da;
                } else { p->pos++;
                    ASTNode *idx2 = parse_expr(p); expect(p, TOK_RBRACKET, \"']'\");
                    ASTNode *ia = ast_alloc(); ia->type = NODE_INDEX; ia->line = n->line;
                    ia->data.index_access.obj = n; ia->data.index_access.index = idx2; n = ia;
                }
            }
            return n;
        }
        if (check(p, TOK_DOT)) {"""

new_chain1 = """            while (check(p, TOK_LBRACKET) || check(p, TOK_DOT)) {
                if (check(p, TOK_DOT)) { p->pos++;
                    char _mname[MAX_IDENT_LEN];
                    strncpy(_mname, current(p)->text, MAX_IDENT_LEN - 1); _mname[MAX_IDENT_LEN-1] = '\\0';
                    p->pos++;
                    if (check(p, TOK_LPAREN)) {
                        p->pos++;
                        ASTNode *mc = ast_alloc(); mc->type = NODE_METHOD_CALL; mc->line = n->line;
                        mc->data.method_call.obj = n;
                        strncpy(mc->data.method_call.method, _mname, MAX_IDENT_LEN - 1);
                        nodelist_init(&mc->data.method_call.args);
                        if (!check(p, TOK_RPAREN)) {
                            do { nodelist_push(&mc->data.method_call.args, parse_expr(p)); } while (match(p, TOK_COMMA));
                        }
                        expect(p, TOK_RPAREN, \"')'\");
                        n = mc;
                    } else {
                        ASTNode *da = ast_alloc(); da->type = NODE_DOT_ACCESS; da->line = n->line;
                        da->data.dot_access.obj = n; strncpy(da->data.dot_access.field, _mname, MAX_IDENT_LEN - 1);
                        n = da;
                    }
                } else { p->pos++;
                    ASTNode *idx2 = parse_expr(p); expect(p, TOK_RBRACKET, \"']'\");
                    ASTNode *ia = ast_alloc(); ia->type = NODE_INDEX; ia->line = n->line;
                    ia->data.index_access.obj = n; ia->data.index_access.index = idx2; n = ia;
                }
            }
            return n;
        }
        if (check(p, TOK_DOT)) {"""

s = s.replace(old_chain1, new_chain1)

# 2. Modify the standalone ident DOT chaining (lines 71-82).
old_chain2 = """            while (check(p, TOK_DOT) || check(p, TOK_LBRACKET)) {
                if (check(p, TOK_DOT)) { p->pos++;
                    ASTNode *da = ast_alloc(); da->type = NODE_DOT_ACCESS; da->line = left->line;
                    da->data.dot_access.obj = left; strncpy(da->data.dot_access.field, current(p)->text, MAX_IDENT_LEN - 1);
                    p->pos++; left = da;
                } else { p->pos++;
                    ASTNode *idx2 = parse_expr(p); expect(p, TOK_RBRACKET, \"']'\");
                    ASTNode *ia = ast_alloc(); ia->type = NODE_INDEX; ia->line = left->line;
                    ia->data.index_access.obj = left; ia->data.index_access.index = idx2; left = ia;
                }
            }
            return left;
        }
        ASTNode *n = ast_alloc(); n->type = NODE_IDENT; n->line = line;
        strncpy(n->data.ident, name, MAX_IDENT_LEN - 1); return n;"""

new_chain2 = """            while (check(p, TOK_DOT) || check(p, TOK_LBRACKET)) {
                if (check(p, TOK_DOT)) { p->pos++;
                    char _mname[MAX_IDENT_LEN];
                    strncpy(_mname, current(p)->text, MAX_IDENT_LEN - 1); _mname[MAX_IDENT_LEN-1] = '\\0';
                    p->pos++;
                    if (check(p, TOK_LPAREN)) {
                        p->pos++;
                        ASTNode *mc = ast_alloc(); mc->type = NODE_METHOD_CALL; mc->line = left->line;
                        mc->data.method_call.obj = left;
                        strncpy(mc->data.method_call.method, _mname, MAX_IDENT_LEN - 1);
                        nodelist_init(&mc->data.method_call.args);
                        if (!check(p, TOK_RPAREN)) {
                            do { nodelist_push(&mc->data.method_call.args, parse_expr(p)); } while (match(p, TOK_COMMA));
                        }
                        expect(p, TOK_RPAREN, \"')'\");
                        left = mc;
                    } else {
                        ASTNode *da = ast_alloc(); da->type = NODE_DOT_ACCESS; da->line = left->line;
                        da->data.dot_access.obj = left; strncpy(da->data.dot_access.field, _mname, MAX_IDENT_LEN - 1);
                        left = da;
                    }
                } else { p->pos++;
                    ASTNode *idx2 = parse_expr(p); expect(p, TOK_RBRACKET, \"']'\");
                    ASTNode *ia = ast_alloc(); ia->type = NODE_INDEX; ia->line = left->line;
                    ia->data.index_access.obj = left; ia->data.index_access.index = idx2; left = ia;
                }
            }
            return left;
        }
        ASTNode *n = ast_alloc(); n->type = NODE_IDENT; n->line = line;
        strncpy(n->data.ident, name, MAX_IDENT_LEN - 1); return n;"""

s = s.replace(old_chain2, new_chain2)

# 3. Add general postfix chaining for non-ident primaries.
#    Replace "return parse_primary(p);" at the end of parse_unary
#    with a loop that handles DOT/BRACKET chaining on arbitrary expressions.
old_unary_end = """    return parse_primary(p);
}"""

new_unary_end = """    {
        ASTNode *left = parse_primary(p);
        while (check(p, TOK_DOT) || check(p, TOK_LBRACKET)) {
            if (check(p, TOK_DOT)) { p->pos++;
                char _mname[MAX_IDENT_LEN];
                strncpy(_mname, current(p)->text, MAX_IDENT_LEN - 1); _mname[MAX_IDENT_LEN-1] = '\\0';
                p->pos++;
                if (check(p, TOK_LPAREN)) {
                    p->pos++;
                    ASTNode *mc = ast_alloc(); mc->type = NODE_METHOD_CALL; mc->line = left->line;
                    mc->data.method_call.obj = left;
                    strncpy(mc->data.method_call.method, _mname, MAX_IDENT_LEN - 1);
                    nodelist_init(&mc->data.method_call.args);
                    if (!check(p, TOK_RPAREN)) {
                        do { nodelist_push(&mc->data.method_call.args, parse_expr(p)); } while (match(p, TOK_COMMA));
                    }
                    expect(p, TOK_RPAREN, \"')'\");
                    left = mc;
                } else {
                    ASTNode *da = ast_alloc(); da->type = NODE_DOT_ACCESS; da->line = left->line;
                    da->data.dot_access.obj = left; strncpy(da->data.dot_access.field, _mname, MAX_IDENT_LEN - 1);
                    left = da;
                }
            } else { p->pos++;
                ASTNode *idx2 = parse_expr(p); expect(p, TOK_RBRACKET, \"']'\");
                ASTNode *ia = ast_alloc(); ia->type = NODE_INDEX; ia->line = left->line;
                ia->data.index_access.obj = left; ia->data.index_access.index = idx2; left = ia;
            }
        }
        return left;
    }
}"""

s = s.replace(old_unary_end, new_unary_end)

with open('src/parser.c', 'w') as f:
    f.write(s)
print('parser.c patched')
PYEOF

###############################################################################
# Patch codegen.c - compile NODE_METHOD_CALL
###############################################################################
python3 << 'PYEOF'
with open('src/codegen.c') as f:
    s = f.read()

# Add NODE_METHOD_CALL case in compile_expr after NODE_DOT_ACCESS
old_dot = """        case NODE_DOT_ACCESS: {
            compile_expr(c, node->data.dot_access.obj);
            emit(c, BC_PUSH_STR, 0, strdup(node->data.dot_access.field));
            emit(c, BC_HASHMAP_GET, 0, NULL);
            break;
        }
        default:"""

new_dot = """        case NODE_DOT_ACCESS: {
            compile_expr(c, node->data.dot_access.obj);
            emit(c, BC_PUSH_STR, 0, strdup(node->data.dot_access.field));
            emit(c, BC_HASHMAP_GET, 0, NULL);
            break;
        }
        case NODE_METHOD_CALL: {
            compile_expr(c, node->data.method_call.obj);
            for (int i = 0; i < node->data.method_call.args.count; i++)
                compile_expr(c, node->data.method_call.args.items[i]);
            emit(c, BC_METHOD_CALL, node->data.method_call.args.count, strdup(node->data.method_call.method));
            break;
        }
        default:"""

s = s.replace(old_dot, new_dot)

with open('src/codegen.c', 'w') as f:
    f.write(s)
print('codegen.c patched')
PYEOF

###############################################################################
# Patch vm.c - make BC_HASHMAP_GET type-aware for str.length;
#              add string method helpers and BC_METHOD_CALL opcode
###############################################################################
python3 << 'PYEOF'
with open('src/vm.c') as f:
    s = f.read()

# 1. Make BC_HASHMAP_GET handle string .length property.
old_hashmap_get = """            case BC_HASHMAP_GET: {
                Value key_v = pop(vm);
                Value hm = pop(vm);
                if (hm.type != VAL_HASHMAP) { fprintf(stderr, "cannot get field from non-hashmap\\n"); return -1; }
                const char *key_s = (key_v.type == VAL_STR) ? key_v.data.sval : "";
                push(vm, hashmap_get(&hm, key_s));
                break;
            }"""

new_hashmap_get = """            case BC_HASHMAP_GET: {
                Value key_v = pop(vm);
                Value obj_hg = pop(vm);
                if (obj_hg.type == VAL_STR) {
                    const char *kk = (key_v.type == VAL_STR) ? key_v.data.sval : "";
                    if (strcmp(kk, "length") == 0) {
                        push(vm, make_int((int64_t)strlen(obj_hg.data.sval)));
                    } else {
                        push(vm, make_int(0));
                    }
                } else if (obj_hg.type == VAL_HASHMAP) {
                    const char *key_s = (key_v.type == VAL_STR) ? key_v.data.sval : "";
                    push(vm, hashmap_get(&obj_hg, key_s));
                } else {
                    fprintf(stderr, "cannot get field from value of type %d\\n", obj_hg.type);
                    return -1;
                }
                break;
            }"""

s = s.replace(old_hashmap_get, new_hashmap_get)

# 2. Add string method helpers before vm_run
old_vm_run = 'int vm_run(VM *vm) {'

string_helpers = r"""static Value str_method_split(const char *str, const char *delim) {
    Value arr; arr.type = VAL_ARRAY; arr.data.array.len = 0;
    int cap = 8;
    arr.data.array.items = malloc(cap * sizeof(Value));
    if (strlen(delim) == 0) {
        int slen = (int)strlen(str);
        for (int i = 0; i < slen; i++) {
            if (arr.data.array.len >= cap) { cap *= 2; arr.data.array.items = realloc(arr.data.array.items, cap * sizeof(Value)); }
            char *ch = malloc(2); ch[0] = str[i]; ch[1] = '\0';
            arr.data.array.items[arr.data.array.len].type = VAL_STR;
            arr.data.array.items[arr.data.array.len].data.sval = ch;
            arr.data.array.len++;
        }
        return arr;
    }
    int dlen = (int)strlen(delim);
    const char *p = str;
    while (1) {
        const char *found = strstr(p, delim);
        if (!found) {
            if (arr.data.array.len >= cap) { cap *= 2; arr.data.array.items = realloc(arr.data.array.items, cap * sizeof(Value)); }
            arr.data.array.items[arr.data.array.len].type = VAL_STR;
            arr.data.array.items[arr.data.array.len].data.sval = strdup(p);
            arr.data.array.len++;
            break;
        }
        int seg = (int)(found - p);
        char *part = malloc(seg + 1);
        memcpy(part, p, seg); part[seg] = '\0';
        if (arr.data.array.len >= cap) { cap *= 2; arr.data.array.items = realloc(arr.data.array.items, cap * sizeof(Value)); }
        arr.data.array.items[arr.data.array.len].type = VAL_STR;
        arr.data.array.items[arr.data.array.len].data.sval = part;
        arr.data.array.len++;
        p = found + dlen;
    }
    return arr;
}

static Value str_method_slice(const char *str, int start, int end) {
    int slen = (int)strlen(str);
    if (start < 0) start = 0;
    if (end > slen) end = slen;
    if (start >= end) return make_str("");
    int rlen = end - start;
    char *buf = malloc(rlen + 1);
    memcpy(buf, str + start, rlen); buf[rlen] = '\0';
    Value v; v.type = VAL_STR; v.data.sval = buf; return v;
}

static Value str_method_indexOf(const char *str, const char *sub) {
    const char *f = strstr(str, sub);
    if (!f) return make_int(-1);
    return make_int((int64_t)(f - str));
}

static Value str_method_replace(const char *str, const char *old_s, const char *new_s) {
    const char *f = strstr(str, old_s);
    if (!f) return make_str(str);
    int prefix_len = (int)(f - str);
    int olen = (int)strlen(old_s);
    int nlen = (int)strlen(new_s);
    int slen = (int)strlen(str);
    int rlen = slen - olen + nlen;
    char *buf = malloc(rlen + 1);
    memcpy(buf, str, prefix_len);
    memcpy(buf + prefix_len, new_s, nlen);
    memcpy(buf + prefix_len + nlen, f + olen, slen - prefix_len - olen);
    buf[rlen] = '\0';
    Value v; v.type = VAL_STR; v.data.sval = buf; return v;
}

static Value str_method_startsWith(const char *str, const char *prefix) {
    int plen = (int)strlen(prefix);
    return make_bool(strncmp(str, prefix, plen) == 0);
}

static Value str_method_endsWith(const char *str, const char *suffix) {
    int slen = (int)strlen(str);
    int xlen = (int)strlen(suffix);
    if (xlen > slen) return make_bool(0);
    return make_bool(strcmp(str + slen - xlen, suffix) == 0);
}

static Value str_method_toUpper(const char *str) {
    char *buf = strdup(str);
    for (int i = 0; buf[i]; i++) buf[i] = (char)toupper((unsigned char)buf[i]);
    Value v; v.type = VAL_STR; v.data.sval = buf; return v;
}

static Value str_method_toLower(const char *str) {
    char *buf = strdup(str);
    for (int i = 0; buf[i]; i++) buf[i] = (char)tolower((unsigned char)buf[i]);
    Value v; v.type = VAL_STR; v.data.sval = buf; return v;
}

static Value str_method_trim(const char *str) {
    int slen = (int)strlen(str);
    int start = 0, end = slen;
    while (start < end && (str[start] == ' ' || str[start] == '\t' || str[start] == '\n' || str[start] == '\r')) start++;
    while (end > start && (str[end-1] == ' ' || str[end-1] == '\t' || str[end-1] == '\n' || str[end-1] == '\r')) end--;
    int rlen = end - start;
    char *buf = malloc(rlen + 1);
    memcpy(buf, str + start, rlen); buf[rlen] = '\0';
    Value v; v.type = VAL_STR; v.data.sval = buf; return v;
}

""" + old_vm_run

s = s.replace(old_vm_run, string_helpers)

# 3. Add BC_METHOD_CALL opcode before BC_HALT
old_halt = '            case BC_HALT: return 0;'

new_method_call = r"""            case BC_METHOD_CALL: {
                int argc = (int)ins->operand;
                const char *method = ins->str_operand;
                Value margs[16];
                for (int i = argc - 1; i >= 0; i--) margs[i] = pop(vm);
                Value mobj = pop(vm);
                if (mobj.type == VAL_STR) {
                    const char *sv = mobj.data.sval;
                    if (strcmp(method, "split") == 0 && argc == 1) {
                        const char *delim = (margs[0].type == VAL_STR) ? margs[0].data.sval : "";
                        push(vm, str_method_split(sv, delim));
                    } else if (strcmp(method, "slice") == 0 && argc == 2) {
                        int mstart = (int)value_to_int(margs[0]);
                        int mend = (int)value_to_int(margs[1]);
                        push(vm, str_method_slice(sv, mstart, mend));
                    } else if (strcmp(method, "indexOf") == 0 && argc == 1) {
                        const char *sub = (margs[0].type == VAL_STR) ? margs[0].data.sval : "";
                        push(vm, str_method_indexOf(sv, sub));
                    } else if (strcmp(method, "replace") == 0 && argc == 2) {
                        const char *old_s = (margs[0].type == VAL_STR) ? margs[0].data.sval : "";
                        const char *new_s = (margs[1].type == VAL_STR) ? margs[1].data.sval : "";
                        push(vm, str_method_replace(sv, old_s, new_s));
                    } else if (strcmp(method, "startsWith") == 0 && argc == 1) {
                        const char *pfx = (margs[0].type == VAL_STR) ? margs[0].data.sval : "";
                        push(vm, str_method_startsWith(sv, pfx));
                    } else if (strcmp(method, "endsWith") == 0 && argc == 1) {
                        const char *sfx = (margs[0].type == VAL_STR) ? margs[0].data.sval : "";
                        push(vm, str_method_endsWith(sv, sfx));
                    } else if (strcmp(method, "toUpper") == 0 && argc == 0) {
                        push(vm, str_method_toUpper(sv));
                    } else if (strcmp(method, "toLower") == 0 && argc == 0) {
                        push(vm, str_method_toLower(sv));
                    } else if (strcmp(method, "trim") == 0 && argc == 0) {
                        push(vm, str_method_trim(sv));
                    } else {
                        fprintf(stderr, "unknown string method '%s'\n", method);
                        return -1;
                    }
                } else {
                    fprintf(stderr, "method call on non-string type %d\n", mobj.type);
                    return -1;
                }
                break;
            }
""" + '            case BC_HALT: return 0;'

s = s.replace(old_halt, new_method_call)

with open('src/vm.c', 'w') as f:
    f.write(s)
print('vm.c patched')
PYEOF

###############################################################################
# Patch vm.c again - round_4 already changed BC_HASHMAP_GET, so patch the
# current shape as well to make string .length work on the inherited baseline.
###############################################################################
python3 << 'PYEOF'
with open('src/vm.c') as f:
    s = f.read()

old_hashmap_get_current = """            case BC_HASHMAP_GET: {
                Value key_v = pop(vm);
                Value hm = pop(vm);
                if (hm.type != VAL_HASHMAP) { fprintf(stderr, "cannot get field from non-hashmap\\n"); return -1; }
                char key_buf[64]; const char *key_s = value_to_key_string(key_v, key_buf, sizeof(key_buf));
                push(vm, hashmap_get(&hm, key_s));
                break;
            }"""

new_hashmap_get_current = """            case BC_HASHMAP_GET: {
                Value key_v = pop(vm);
                Value obj_hg = pop(vm);
                if (obj_hg.type == VAL_STR) {
                    const char *field = (key_v.type == VAL_STR) ? key_v.data.sval : "";
                    if (strcmp(field, "length") == 0) {
                        push(vm, make_int((int64_t)strlen(obj_hg.data.sval)));
                    } else {
                        Value null_v; null_v.type = VAL_NULL;
                        push(vm, null_v);
                    }
                } else if (obj_hg.type == VAL_HASHMAP) {
                    char key_buf[64]; const char *key_s = value_to_key_string(key_v, key_buf, sizeof(key_buf));
                    push(vm, hashmap_get(&obj_hg, key_s));
                } else {
                    fprintf(stderr, "cannot get field from value of type %d\\n", obj_hg.type);
                    return -1;
                }
                break;
            }"""

s = s.replace(old_hashmap_get_current, new_hashmap_get_current)

with open('src/vm.c', 'w') as f:
    f.write(s)
print('vm.c: fixed BC_HASHMAP_GET for string length on inherited baseline')
PYEOF

###############################################################################
# Build and verify
###############################################################################
make clean && make
echo "Build successful"
