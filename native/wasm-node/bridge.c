/* Private WAMR 2.4.6 bridge. Interpreter-only; never register native symbols.
 * A fresh mutable module per instance isolates import bindings, including when
 * JS recursively instantiates the same WebAssembly.Module from a callback. */
#include <node_api.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include "wasm_export.h"
#include "wasm_runtime.h"

#define MAX_VALUES 128
#define MAX_PAGES 4096
#define MAX_BYTES (64 * 1024 * 1024)
#define CHECK(expr) do { if ((expr) != napi_ok) return fail(env, "invalid bridge argument"); } while (0)

typedef struct Instance Instance;
typedef struct {
    Instance *owner;
    WASMFuncType *type;
    uint32_t index;
} Binding;

struct Instance {
    napi_env env;
    uint8_t *bytes;
    WASMModule *module;
    WASMModuleInstance *inst;
    Binding *bindings;
    Instance *memory_owner;
    /* Borrowed only during a synchronous call; no persistent cycle through JS. */
    napi_value callbacks;
    unsigned refs;
};

static const napi_type_tag tag = { 0xb9e062d20ba934cd, 0x80b1462ba1c1365d };
static pthread_once_t init_once = PTHREAD_ONCE_INIT;
static bool initialized;

static void init_engine(void)
{
    initialized = wasm_runtime_init();
    if (initialized) wasm_runtime_set_log_level(WASM_LOG_LEVEL_FATAL);
}

static napi_value fail(napi_env env, const char *msg)
{
    bool pending = false;
    napi_is_exception_pending(env, &pending);
    if (!pending) napi_throw_error(env, "ERR_WAMR", msg);
    return NULL;
}

static napi_value number(napi_env env, uint32_t n)
{
    napi_value v;
    CHECK(napi_create_uint32(env, n, &v));
    return v;
}

static napi_value text(napi_env env, const char *s)
{
    napi_value v;
    CHECK(napi_create_string_utf8(env, s, NAPI_AUTO_LENGTH, &v));
    return v;
}

/* The handle and each external ArrayBuffer independently own the instance.
 * Fixed-address mappings (wasm-node.patch) also keep views safe across grow. */
static void release(napi_env env, void *data, void *hint)
{
    Instance *s = hint;
    if (--s->refs) return;
    if (s->inst) wasm_runtime_deinstantiate((wasm_module_inst_t)s->inst);
    if (s->module) wasm_runtime_unload((wasm_module_t)s->module);
    if (s->memory_owner) release(env, NULL, s->memory_owner);
    free(s->bindings);
    free(s->bytes);
    free(s);
}

static bool numeric(uint8_t type)
{
    return type == VALUE_TYPE_I32 || type == VALUE_TYPE_I64 ||
           type == VALUE_TYPE_F32 || type == VALUE_TYPE_F64;
}

static bool read_num(napi_env env, napi_value v, uint8_t type, void *out)
{
    bool lossless;
    if (type == VALUE_TYPE_I64) {
        int64_t i;
        if (napi_get_value_bigint_int64(env, v, &i, &lossless) != napi_ok) return false;
        memcpy(out, &i, sizeof i);
        return true;
    }
    napi_value n;
    if (napi_coerce_to_number(env, v, &n) != napi_ok) return false;
    if (type == VALUE_TYPE_I32) {
        int32_t i;
        if (napi_get_value_int32(env, n, &i) != napi_ok) return false;
        memcpy(out, &i, sizeof i);
        return true;
    }
    double d;
    if (napi_get_value_double(env, n, &d) != napi_ok) return false;
    if (type == VALUE_TYPE_F32) {
        float f = (float)d;
        memcpy(out, &f, sizeof f);
    } else if (type == VALUE_TYPE_F64) memcpy(out, &d, sizeof d);
    else return false;
    return true;
}

static napi_value write_num(napi_env env, uint8_t type, const void *p)
{
    napi_value v;
    int32_t i; int64_t l; float f; double d;
    switch (type) {
        case VALUE_TYPE_I32: memcpy(&i, p, sizeof i); CHECK(napi_create_int32(env, i, &v)); break;
        case VALUE_TYPE_I64: memcpy(&l, p, sizeof l); CHECK(napi_create_bigint_int64(env, l, &v)); break;
        case VALUE_TYPE_F32: memcpy(&f, p, sizeof f); CHECK(napi_create_double(env, f, &v)); break;
        case VALUE_TYPE_F64: memcpy(&d, p, sizeof d); CHECK(napi_create_double(env, d, &v)); break;
        default: return fail(env, "unsupported numeric type");
    }
    return v;
}

static void call_js(wasm_exec_env_t exec, uint64_t *cells)
{
    Binding *b = wasm_runtime_get_function_attachment(exec);
    napi_env env = b->owner->env;
    napi_handle_scope scope = NULL;
    napi_value fn, receiver, args[MAX_VALUES], result;
    WASMFuncType *t = b->type;
    if (napi_open_handle_scope(env, &scope) != napi_ok ||
        napi_get_element(env, b->owner->callbacks, b->index, &fn) != napi_ok ||
        napi_get_undefined(env, &receiver) != napi_ok) goto trap;
    for (uint32_t i = 0; i < t->param_count; i++) {
        args[i] = write_num(env, t->types[i], &cells[i]);
        if (!args[i]) goto trap;
    }
    if (napi_call_function(env, receiver, fn, t->param_count, args, &result) != napi_ok) goto trap;
    if (t->result_count && !read_num(env, result, t->types[t->param_count], cells)) goto trap;
    napi_close_handle_scope(env, scope);
    return;
trap:
    if (scope) napi_close_handle_scope(env, scope);
    wasm_runtime_set_exception(wasm_runtime_get_module_inst(exec), "JS import failed");
}

static napi_value describe(napi_env env, WASMModule *m)
{
    static const char *kinds[] = { "function", "table", "memory", "global" };
    napi_value meta;
    CHECK(napi_create_object(env, &meta));
    for (int imports = 0; imports <= 1; imports++) {
        napi_value list;
        uint32_t count = imports ? m->import_count : m->export_count;
        CHECK(napi_create_array_with_length(env, count, &list));
        for (uint32_t i = 0; i < count; i++) {
            napi_value item;
            CHECK(napi_create_object(env, &item));
            uint8_t kind = imports ? m->imports[i].kind : m->exports[i].kind;
            if (kind > 3) return fail(env, "unsupported import/export");
            const char *name = imports ? m->imports[i].u.names.field_name : m->exports[i].name;
            CHECK(napi_set_named_property(env, item, "kind", text(env, kinds[kind])));
            CHECK(napi_set_named_property(env, item, "name", text(env, name)));
            if (imports) {
                CHECK(napi_set_named_property(env, item, "module", text(env, m->imports[i].u.names.module_name)));
            } else {
                CHECK(napi_set_named_property(env, item, "index", number(env, m->exports[i].index)));
            }
            CHECK(napi_set_element(env, list, i, item));
        }
        CHECK(napi_set_named_property(env, meta, imports ? "imports" : "exports", list));
    }
    return meta;
}

static bool bind_imports(Instance *s, char *error, size_t cap)
{
    WASMModule *m = s->module;
    if (m->import_count) {
        s->bindings = calloc(m->import_count, sizeof(Binding));
        if (!s->bindings) return false;
    }
    for (uint32_t i = 0; i < m->import_count; i++) {
        WASMImport *im = &m->imports[i];
        napi_value value;
        napi_valuetype kind;
        if (napi_get_element(s->env, s->callbacks, i, &value) != napi_ok ||
            napi_typeof(s->env, value, &kind) != napi_ok) return false;
        if (im->kind == IMPORT_KIND_FUNC && kind == napi_function) {
            WASMFunctionImport *fn = &im->u.function;
            WASMFuncType *t = fn->func_type;
            if (t->param_count > MAX_VALUES || t->result_count > 1) goto unsupported;
            for (uint32_t j = 0; j < t->param_count + t->result_count; j++)
                if (!numeric(t->types[j])) goto unsupported;
            s->bindings[i] = (Binding){ s, t, i };
            fn->func_ptr_linked = (void *)call_js;
            fn->signature = NULL;
            fn->attachment = &s->bindings[i];
            fn->call_conv_raw = true;
        } else if (im->kind == IMPORT_KIND_MEMORY && !s->memory_owner) {
            Instance *owner;
            bool valid;
            if (napi_check_object_type_tag(s->env, value, &tag, &valid) != napi_ok || !valid ||
                napi_unwrap(s->env, value, (void **)&owner) != napi_ok || !owner->inst->memory_count)
                goto unsupported;
            WASMMemoryInstance *mem = owner->inst->memories[0];
            if (mem->cur_page_count < im->u.memory.mem_type.init_page_count ||
                mem->max_page_count > im->u.memory.mem_type.max_page_count) goto unsupported;
            im->u.memory.node_memory = mem;
            /* Retain the original allocation, never a chain of re-exports. */
            s->memory_owner = owner->memory_owner ? owner->memory_owner : owner;
            s->memory_owner->refs++;
        } else if (im->kind == IMPORT_KIND_GLOBAL && !im->u.global.type.is_mutable &&
                   (kind == napi_number || kind == napi_bigint) &&
                   read_num(s->env, value, im->u.global.type.val_type, &im->u.global.global_data_linked)) {
            im->u.global.is_linked = true;
        } else {
unsupported:
            snprintf(error, cap, "missing or unsupported import %.120s.%.120s",
                     im->u.names.module_name, im->u.names.field_name);
            return false;
        }
    }
    return true;
}

/* load(bytes) validates and inspects without running the start section.
 * load(bytes, callbacks) links and instantiates a private copy. */
static napi_value load(napi_env env, napi_callback_info info)
{
    size_t argc = 2, length;
    napi_value argv[2], out;
    void *bytes;
    CHECK(napi_get_cb_info(env, info, &argc, argv, NULL, NULL));
    if (!argc || napi_get_arraybuffer_info(env, argv[0], &bytes, &length) != napi_ok ||
        length < 8 || length > MAX_BYTES) return fail(env, "expected 8 bytes to 64 MiB of wasm32");
    Instance *s = calloc(1, sizeof(Instance));
    if (!s) return fail(env, "allocation failed");
    s->refs = 1;
    s->env = env;
    char error[512] = "WAMR allocation failed";
    if (!(s->bytes = malloc(length))) goto bad;
    memcpy(s->bytes, bytes, length);
    s->module = (WASMModule *)wasm_runtime_load(s->bytes, (uint32_t)length, error, sizeof error);
    if (!s->module) goto bad;
    if (s->module->memory_count && s->module->memories[0].init_page_count > MAX_PAGES) {
        strcpy(error, "initial memory exceeds 256 MiB");
        goto bad;
    }
    if (argc == 1) {
        out = describe(env, s->module);
        release(env, NULL, s);
        return out;
    }
    /* This WAMR version silently skips an imported start function. */
    if (s->module->start_function < s->module->import_function_count) {
        strcpy(error, "imported start function is unsupported");
        goto bad;
    }
    s->callbacks = argv[1];
    if (!bind_imports(s, error, sizeof error)) goto bad;
    InstantiationArgs limits = { .default_stack_size = 512 * 1024, .max_memory_pages = MAX_PAGES };
    s->inst = (WASMModuleInstance *)wasm_runtime_instantiate_ex((wasm_module_t)s->module,
                                                               &limits, error, sizeof error);
    s->callbacks = NULL;
    if (!s->inst) goto bad;
    if (napi_create_object(env, &out) != napi_ok || napi_type_tag_object(env, out, &tag) != napi_ok ||
        napi_wrap(env, out, s, release, s, NULL) != napi_ok) goto bad;
    return out;
bad:
    release(env, NULL, s);
    return fail(env, error);
}

static napi_value invoke(napi_env env, Instance *s, uint32_t idx, napi_value callbacks, napi_value values)
{
    if (idx >= s->module->import_function_count + s->module->function_count)
        return fail(env, "unknown function index");
    WASMFunctionInstance *fn = &s->inst->e->functions[idx];
    WASMFuncType *t = fn->is_import_func ? fn->u.func_import->func_type : fn->u.func->func_type;
    if (t->param_count > MAX_VALUES || t->result_count > MAX_VALUES)
        return fail(env, "too many arguments or results");
    wasm_val_t args[MAX_VALUES], results[MAX_VALUES];
    for (uint32_t i = 0; i < t->param_count + t->result_count; i++) {
        if (!numeric(t->types[i])) return fail(env, "expected numeric function");
        if (i < t->param_count) {
            napi_value v;
            CHECK(napi_get_element(env, values, i, &v));
            args[i].kind = wasm_func_type_get_param_valkind(t, i);
            if (!read_num(env, v, t->types[i], &args[i].of)) return fail(env, "invalid numeric argument");
        }
    }
    wasm_module_inst_t inst = (wasm_module_inst_t)s->inst;
    wasm_exec_env_t exec = wasm_runtime_get_exec_env_singleton(inst);
    if (!exec) return fail(env, "no execution environment");
    napi_value previous = s->callbacks;
    s->callbacks = callbacks;
    bool ok = wasm_runtime_call_wasm_a(exec, fn, t->result_count, results, t->param_count, args);
    s->callbacks = previous;
    if (!ok) {
        const char *error = wasm_runtime_get_exception(inst);
        fail(env, error ? error : "execution failed");
        wasm_runtime_clear_exception(inst);
        return NULL;
    }
    napi_value out;
    if (!t->result_count) CHECK(napi_get_undefined(env, &out));
    else if (t->result_count == 1) return write_num(env, t->types[t->param_count], &results[0].of);
    else {
        CHECK(napi_create_array_with_length(env, t->result_count, &out));
        for (uint32_t i = 0; i < t->result_count; i++) {
            napi_value v = write_num(env, t->types[t->param_count + i], &results[i].of);
            CHECK(napi_set_element(env, out, i, v));
        }
    }
    return out;
}

/* Validates the opaque receiver and every index even for callers requiring
 * the .node file directly. No JS-supplied pointers or native code addresses. */
static napi_value access_instance(napi_env env, napi_callback_info info)
{
    napi_value argv[5], out;
    size_t argc = 5;
    bool valid;
    uint32_t op, idx;
    Instance *s;
    CHECK(napi_get_cb_info(env, info, &argc, argv, NULL, NULL));
    if (argc < 3 || napi_check_object_type_tag(env, argv[0], &tag, &valid) != napi_ok || !valid)
        return fail(env, "invalid instance");
    CHECK(napi_unwrap(env, argv[0], (void **)&s));
    CHECK(napi_get_value_uint32(env, argv[1], &op));
    CHECK(napi_get_value_uint32(env, argv[2], &idx));
    if (op == 0 && argc == 5) return invoke(env, s, idx, argv[3], argv[4]);
    if (op == 1 && s->inst->memory_count) {
        WASMMemoryInstance *mem = s->inst->memories[0];
        if (argc == 4) {
            uint32_t delta;
            CHECK(napi_get_value_uint32(env, argv[3], &delta));
            if (!wasm_memory_enlarge(mem, delta)) return fail(env, "memory growth failed");
        }
        if (idx == 0) return number(env, mem->cur_page_count);
        if (!mem->memory_data_size) {
            CHECK(napi_create_arraybuffer(env, 0, NULL, &out));
        } else {
            CHECK(napi_create_external_arraybuffer(env, mem->memory_data, mem->memory_data_size, release, s, &out));
            s->refs++;
        }
        return out;
    }
    if (op == 2 && idx < s->module->global_count + s->module->import_global_count) {
        WASMGlobalInstance *g = &s->inst->e->globals[idx];
        void *data = s->inst->global_data + g->data_offset;
        if (argc == 4 && (!g->is_mutable || !read_num(env, argv[3], g->type, data)))
            return fail(env, "immutable or invalid global");
        return write_num(env, g->type, data);
    }
    if (op == 3 && idx < s->inst->table_count) {
        WASMTableInstance *table = s->inst->tables[idx];
        if (table->elem_type != VALUE_TYPE_FUNCREF) return fail(env, "unsupported table type");
        if (argc == 3) return number(env, table->cur_size);
        uint32_t pos;
        CHECK(napi_get_value_uint32(env, argv[3], &pos));
        if (pos >= table->cur_size) return fail(env, "table index out of bounds");
        return number(env, table->elems[pos]);
    }
    if (op == 4 && argc == 4) {
        CHECK(napi_detach_arraybuffer(env, argv[3]));
        CHECK(napi_get_undefined(env, &out));
        return out;
    }
    return fail(env, "invalid operation");
}

NAPI_MODULE_INIT()
{
    pthread_once(&init_once, init_engine);
    if (!initialized || !wasm_runtime_init_thread_env()) return fail(env, "WAMR initialization failed");
    napi_value fn;
    CHECK(napi_create_function(env, "load", NAPI_AUTO_LENGTH, load, NULL, &fn));
    CHECK(napi_set_named_property(env, exports, "load", fn));
    CHECK(napi_create_function(env, "access", NAPI_AUTO_LENGTH, access_instance, NULL, &fn));
    CHECK(napi_set_named_property(env, exports, "access", fn));
    return exports;
}
