#!/bin/bash
set -e
cd /app

###############################################################################
# Patch common.h - add VAL_CELL type and new opcodes
###############################################################################
python3 << 'PYEOF'
with open('src/common.h') as f:
    s = f.read()

# 1. Add VAL_CELL to ValueType (after VAL_HASHMAP)
s = s.replace('VAL_INT, VAL_STR, VAL_BOOL, VAL_ARRAY, VAL_NULL, VAL_CLOSURE, VAL_HASHMAP',
              'VAL_INT, VAL_STR, VAL_BOOL, VAL_ARRAY, VAL_NULL, VAL_CLOSURE, VAL_HASHMAP, VAL_CELL')

# 2. Add cell pointer to Value union (after hashmap field)
s = s.replace(
    'struct { char **keys; struct Value *values; int len; int cap; } hashmap;',
    'struct { char **keys; struct Value *values; int len; int cap; } hashmap;\n        struct Value *cell;'
)

# 3. Add new opcodes: BC_MAKE_CELL, BC_LOAD_CELL, BC_STORE_CELL
s = s.replace('BC_ITER_PREPARE',
              'BC_ITER_PREPARE, BC_MAKE_CELL, BC_LOAD_CELL, BC_STORE_CELL')

with open('src/common.h', 'w') as f:
    f.write(s)
print('common.h patched')
PYEOF

###############################################################################
# Patch codegen.c - change closure capture to use cells
###############################################################################
python3 << 'PYEOF'
with open('src/codegen.c') as f:
    s = f.read()

# Replace NODE_CLOSURE compilation to use cell-based captures.
# Current: copies all locals as captures, closure body uses them as regular locals.
# New: emit BC_MAKE_CELL for each captured local, closure body uses BC_LOAD_CELL/BC_STORE_CELL.

# The current NODE_CLOSURE case:
old_closure = '''        case NODE_CLOSURE: {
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
        }'''

# New closure: convert captured locals to cells, pass cell references to closure.
# Inside the closure body, captured vars use BC_LOAD_CELL/BC_STORE_CELL.
new_closure = '''        case NODE_CLOSURE: {
            int saved_local_count = c->local_count;
            int saved_scope_depth = c->scope_depth;
            Local saved_locals[MAX_LOCALS];
            memcpy(saved_locals, c->locals, sizeof(Local) * c->local_count);

            int capture_slots[MAX_CAPTURES];
            int n_captures = 0;
            int is_captured[MAX_LOCALS];
            memset(is_captured, 0, sizeof(is_captured));

            // Mark all outer locals as captured
            for (int i = 0; i < saved_local_count; i++) {
                capture_slots[n_captures] = i;
                is_captured[i] = 1;
                n_captures++;
                if (n_captures >= MAX_CAPTURES) break;
            }

            // Convert outer locals to cells (if not already cells)
            for (int i = 0; i < n_captures; i++) {
                emit(c, BC_MAKE_CELL, capture_slots[i], NULL);
            }

            // Set up closure body locals: captures first (as cells), then params
            c->local_count = 0;
            c->scope_depth = 0;

            for (int i = 0; i < saved_local_count; i++) {
                c->locals[c->local_count].scope_depth = 0;
                strncpy(c->locals[c->local_count].name, saved_locals[i].name, MAX_IDENT_LEN);
                c->local_count++;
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

            // Push cell references for captures (use BC_LOAD_CELL = raw load, no deref)
            for (int i = 0; i < n_captures; i++) {
                emit(c, BC_LOAD_CELL, capture_slots[i], NULL);
            }
            emit(c, BC_MAKE_CLOSURE, func_idx, NULL);
            c->code[c->code_count - 1].str_operand = malloc(16);
            sprintf(c->code[c->code_count - 1].str_operand, "%d", n_captures);
            break;
        }'''

s = s.replace(old_closure, new_closure)

# Now change compile_store and compile_expr to use BC_LOAD_CELL/BC_STORE_CELL
# when inside a closure body for captured variables.
# The trick: captured variables are in the first N local slots.
# When the closure is being compiled, locals 0..n_captures-1 are captures (cells).
# We need to detect this. A simple approach: if a local is a cell, use cell ops.
# But we can't know at compile time if it's a cell...
# Actually we CAN: during closure compilation, locals 0..saved_local_count-1 are captures.
# Params start at saved_local_count.
# So any resolve_local that returns < saved_local_count during closure compilation is a cell.
# But saved_local_count isn't available during body compilation...
#
# Simplest approach: make BC_LOAD_LOCAL and BC_STORE_LOCAL cell-aware at runtime.
# If the value at a local slot is VAL_CELL, dereference it automatically.
# This way we don't need BC_LOAD_CELL/BC_STORE_CELL at all!
# BC_LOAD_LOCAL: if slot contains VAL_CELL, return *cell. Else return value.
# BC_STORE_LOCAL: if slot contains VAL_CELL, store into *cell. Else store normally.
#
# This is much simpler! We just need:
# 1. BC_MAKE_CELL to convert a local to a cell
# 2. Modified BC_LOAD_LOCAL to auto-deref cells
# 3. Modified BC_STORE_LOCAL to auto-store-through cells

with open('src/codegen.c', 'w') as f:
    f.write(s)
print('codegen.c patched')
PYEOF

###############################################################################
# Patch vm.c - add cell opcodes and make load/store cell-aware
###############################################################################
python3 << 'PYEOF'
with open('src/vm.c') as f:
    s = f.read()

# 1. Make BC_LOAD_LOCAL cell-aware: if the value is VAL_CELL, push the dereferenced value
old_load_local = '''            case BC_LOAD_LOCAL: {
                int base = (vm->frame_count > 0) ? vm->frames[vm->frame_count-1].local_start : 0;'''

# Check what the full original BC_LOAD_LOCAL looks like
# It was patched in a previous round to use frame_count pattern
# Let's find and replace the whole case

old_load_store = '''            case BC_LOAD_LOCAL: {
                int base = (vm->frame_count > 0) ? vm->frames[vm->frame_count-1].local_start : 0;
                push(vm, vm->stack[base + (int)ins->operand]);
                break;
            }
            case BC_STORE_LOCAL: {
                int base = (vm->frame_count > 0) ? vm->frames[vm->frame_count-1].local_start : 0;
                vm->stack[base + (int)ins->operand] = pop(vm);
                break;
            }'''

new_load_store = '''            case BC_LOAD_LOCAL: {
                int base = (vm->frame_count > 0) ? vm->frames[vm->frame_count-1].local_start : 0;
                Value v = vm->stack[base + (int)ins->operand];
                if (v.type == VAL_CELL) push(vm, *v.data.cell);
                else push(vm, v);
                break;
            }
            case BC_STORE_LOCAL: {
                int base = (vm->frame_count > 0) ? vm->frames[vm->frame_count-1].local_start : 0;
                Value val = pop(vm);
                Value *slot = &vm->stack[base + (int)ins->operand];
                if (slot->type == VAL_CELL) *slot->data.cell = val;
                else *slot = val;
                break;
            }'''

s = s.replace(old_load_store, new_load_store)

# 3. Add BC_MAKE_CELL, BC_LOAD_CELL, BC_STORE_CELL opcodes before BC_HALT
old_halt = '            case BC_HALT: return 0;'
new_cell_ops = '''            case BC_MAKE_CELL: {
                int base = (vm->frame_count > 0) ? vm->frames[vm->frame_count-1].local_start : 0;
                int slot = (int)ins->operand;
                Value *slot_ptr = &vm->stack[base + slot];
                if (slot_ptr->type != VAL_CELL) {
                    Value *heap_val = malloc(sizeof(Value));
                    *heap_val = *slot_ptr;
                    slot_ptr->type = VAL_CELL;
                    slot_ptr->data.cell = heap_val;
                }
                break;
            }
            case BC_LOAD_CELL: {
                int base = (vm->frame_count > 0) ? vm->frames[vm->frame_count-1].local_start : 0;
                push(vm, vm->stack[base + (int)ins->operand]);
                break;
            }
            case BC_STORE_CELL: {
                int base = (vm->frame_count > 0) ? vm->frames[vm->frame_count-1].local_start : 0;
                Value val = pop(vm);
                Value *slot = &vm->stack[base + (int)ins->operand];
                if (slot->type == VAL_CELL) *slot->data.cell = val;
                else *slot = val;
                break;
            }
            case BC_HALT: return 0;'''
s = s.replace(old_halt, new_cell_ops)

# 4. Add VAL_CELL to print handler
old_print_hashmap = '        case VAL_HASHMAP: printf("{...}"); break;'
new_print = '''        case VAL_HASHMAP: printf("{...}"); break;
        case VAL_CELL: { Value cv = *v.data.cell; switch(cv.type) {
            case VAL_INT: printf("%lld", (long long)cv.data.ival); break;
            case VAL_STR: printf("%s", cv.data.sval); break;
            case VAL_BOOL: printf(cv.data.bval ? "true" : "false"); break;
            default: printf("<cell>"); break;
        } break; }'''
s = s.replace(old_print_hashmap, new_print)

# 5. Fix value_truthy for VAL_CELL (dereference)
old_hashmap_truthy = '        case VAL_HASHMAP: return v.data.hashmap.len > 0;'
new_truthy = '        case VAL_HASHMAP: return v.data.hashmap.len > 0;\n        case VAL_CELL: { Value cv = *v.data.cell; return value_truthy(cv); }'
s = s.replace(old_hashmap_truthy, new_truthy)

# 6. Fix value_to_int for VAL_CELL (dereference)
# value_to_int currently handles VAL_INT, VAL_STR, VAL_BOOL
old_vti_end = '    return 0;\n}'
# There may be multiple matches. We need to target the one in value_to_int.
# Let's be more specific:
import re
# Find value_to_int function and add VAL_CELL case
vti_match = re.search(r'(static int64_t value_to_int\(Value v\) \{[^}]*?)(\n    return 0;\n\})', s)
if vti_match:
    old_vti = vti_match.group(0)
    new_vti = vti_match.group(1) + '\n    if (v.type == VAL_CELL) return value_to_int(*v.data.cell);' + vti_match.group(2)
    s = s.replace(old_vti, new_vti)

with open('src/vm.c', 'w') as f:
    f.write(s)
print('vm.c patched')
PYEOF

###############################################################################
# Build and verify
###############################################################################
make clean && make
echo "Build successful"
