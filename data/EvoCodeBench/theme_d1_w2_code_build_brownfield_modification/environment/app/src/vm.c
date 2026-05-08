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

static int value_truthy(Value v) {
    switch (v.type) {
        case VAL_INT: return v.data.ival != 0;
        case VAL_BOOL: return v.data.bval;
        case VAL_STR: return v.data.sval && v.data.sval[0] != '\0';
        case VAL_ARRAY: return v.data.array.len > 0;
        case VAL_NULL: return 0;
        case VAL_CLOSURE: return 1;
    }
    return 0;
}

static int values_equal(Value a, Value b) {
    if (a.type != b.type) return 0;
    switch (a.type) {
        case VAL_INT: return a.data.ival == b.data.ival;
        case VAL_BOOL: return a.data.bval == b.data.bval;
        case VAL_STR: return strcmp(a.data.sval, b.data.sval) == 0;
        case VAL_CLOSURE: return a.data.closure.func_index == b.data.closure.func_index;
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
        case VAL_CLOSURE: printf("<closure>"); break;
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
            }
            case BC_SUB: { Value b = pop(vm); Value a = pop(vm); push(vm, make_int(value_to_int(a) - value_to_int(b))); break; }
            case BC_MUL: { Value b = pop(vm); Value a = pop(vm); push(vm, make_int(value_to_int(a) * value_to_int(b))); break; }
            case BC_DIV: { Value b = pop(vm); Value a = pop(vm);
                if (value_to_int(b) == 0) { fprintf(stderr, "division by zero\n"); return -1; }
                push(vm, make_int(value_to_int(a) / value_to_int(b))); break; }
            case BC_MOD: { Value b = pop(vm); Value a = pop(vm);
                if (value_to_int(b) == 0) { fprintf(stderr, "modulo by zero\n"); return -1; }
                push(vm, make_int(value_to_int(a) % value_to_int(b))); break; }
            case BC_EQ: { Value b = pop(vm); Value a = pop(vm); push(vm, make_bool(values_equal(a, b))); break; }
            case BC_NEQ: { Value b = pop(vm); Value a = pop(vm); push(vm, make_bool(!values_equal(a, b))); break; }
            case BC_LT: { Value b = pop(vm); Value a = pop(vm);
                if (a.type == VAL_STR && b.type == VAL_STR) push(vm, make_bool(strcmp(a.data.sval, b.data.sval) < 0));
                else push(vm, make_bool(value_to_int(a) < value_to_int(b))); break; }
            case BC_GT: { Value b = pop(vm); Value a = pop(vm);
                if (a.type == VAL_STR && b.type == VAL_STR) push(vm, make_bool(strcmp(a.data.sval, b.data.sval) > 0));
                else push(vm, make_bool(value_to_int(a) > value_to_int(b))); break; }
            case BC_LEQ: { Value b = pop(vm); Value a = pop(vm);
                if (a.type == VAL_STR && b.type == VAL_STR) push(vm, make_bool(strcmp(a.data.sval, b.data.sval) <= 0));
                else push(vm, make_bool(value_to_int(a) <= value_to_int(b))); break; }
            case BC_GEQ: { Value b = pop(vm); Value a = pop(vm);
                if (a.type == VAL_STR && b.type == VAL_STR) push(vm, make_bool(strcmp(a.data.sval, b.data.sval) >= 0));
                else push(vm, make_bool(value_to_int(a) >= value_to_int(b))); break; }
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
                if (arr.type == VAL_ARRAY) { push(vm, make_int(arr.data.array.len)); }
                else if (arr.type == VAL_STR) { push(vm, make_int((int64_t)strlen(arr.data.sval))); }
                else { push(vm, make_int(0)); }
                break;
            }
            case BC_ARRAY_GET: {
                Value idx = pop(vm); Value arr = pop(vm);
                if (arr.type != VAL_ARRAY) { fprintf(stderr, "cannot index non-array\n"); return -1; }
                int i = (int)value_to_int(idx);
                if (i < 0 || i >= arr.data.array.len) { fprintf(stderr, "index out of bounds: %d\n", i); return -1; }
                push(vm, arr.data.array.items[i]); break;
            }
            case BC_DUP: {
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
                    fprintf(stderr, "attempt to call non-closure value\n");
                    return -1;
                }
                int func_idx = closure_val.data.closure.func_index;
                FuncInfo *func = &vm->functions[func_idx];
                int n_captures = closure_val.data.closure.capture_count;

                if (vm->frame_count >= MAX_CALL_FRAMES) {
                    fprintf(stderr, "call stack overflow\n");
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
                if (arr.type != VAL_ARRAY) { fprintf(stderr, "cannot index-assign non-array\n"); return -1; }
                int i = (int)value_to_int(idx);
                if (i < 0 || i >= arr.data.array.len) { fprintf(stderr, "index out of bounds: %d\n", i); return -1; }
                arr.data.array.items[i] = val;
                push(vm, arr);
                break;
            }
            case BC_PUSH_ELEM: {
                Value val = pop(vm);
                Value arr = pop(vm);
                if (arr.type != VAL_ARRAY) { fprintf(stderr, "cannot push to non-array\n"); return -1; }
                arr.data.array.items = realloc(arr.data.array.items, (arr.data.array.len + 1) * sizeof(Value));
                arr.data.array.items[arr.data.array.len] = val;
                arr.data.array.len++;
                push(vm, arr);
                break;
            }
            case BC_HALT: return 0;
            default: fprintf(stderr, "unknown opcode %d\n", ins->op); return -1;
        }
    }
    return 0;
}
