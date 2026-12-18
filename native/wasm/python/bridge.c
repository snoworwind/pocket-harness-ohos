/* Private, versioned ABI for pocket_wasm.py. Run in the calling CPython
 * thread with its GIL held (PyDLL). No JIT/libffi callback closures, static
 * libpython dependency, or references to Python objects between calls. */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "wasm_runtime.h"

#define MAX_VALUES 128
#define ERROR_SIZE 512
#define MODULE_LIMIT (64u << 20)

typedef struct _object PyObject;
typedef struct {
    PyObject *(*call)(PyObject *, const char *, ...);
    PyObject *(*bytes)(const char *, intptr_t);
    unsigned long long (*as_bits)(PyObject *);
    void (*release)(PyObject *);
    PyObject *dispatch;
    const char **names;
    uint32_t count;
} Callbacks;

typedef struct {
    char params[MAX_VALUES + 1], results[MAX_VALUES + 1];
} Signature;

typedef struct Instance Instance;
typedef struct {
    Instance *owner;
    const char *name;
    Signature sig;
} Binding;

struct Instance {
    Instance *next;
    uint64_t id;
    uint8_t *bytes;
    wasm_module_t module;
    wasm_module_inst_t inst;
    Binding *bindings;
    const Callbacks *active;
    bool exports_memory;
};

/* Tokens, not host pointers: a concurrent close between two Python bytecodes
 * cannot turn a stale reference into a native use-after-free. */
static Instance *instances;
static uint64_t next_id;
static size_t users;

static Instance *lookup(uint64_t id)
{
    for (Instance *p = instances; p; p = p->next)
        if (p->id == id) return p;
    return NULL;
}

static int fail(char *err, const char *message)
{
    snprintf(err, ERROR_SIZE, "%s", message);
    return 0;
}

static int signature(const WASMFuncType *type, Signature *sig, char *err)
{
    if (type->param_count > MAX_VALUES || type->result_count > MAX_VALUES)
        return fail(err, "too many parameters or results");
    memset(sig, 0, sizeof(*sig));
    for (unsigned i = 0; i < type->param_count + type->result_count; i++) {
        char *slot = i < type->param_count ? &sig->params[i]
                                           : &sig->results[i - type->param_count];
        switch (type->types[i]) {
            case VALUE_TYPE_I32: *slot = 'i'; break;
            case VALUE_TYPE_I64: *slot = 'q'; break;
            case VALUE_TYPE_F32: *slot = 'f'; break;
            case VALUE_TYPE_F64: *slot = 'd'; break;
            default: return fail(err, "expected i32, i64, f32 or f64");
        }
    }
    return 1;
}

static void invoke_python(wasm_exec_env_t env, uint64_t *args)
{
    const Binding *binding = wasm_runtime_get_function_attachment(env);
    const Callbacks *cb = binding->owner->active;
    const Signature *sig = &binding->sig;
    /* Raw WAMR arguments are eight-byte slots. Never expose padding. */
    size_t n = strlen(sig->params);
    for (size_t i = 0; i < n; i++)
        if (sig->params[i] == 'i' || sig->params[i] == 'f') args[i] &= UINT32_MAX;
    PyObject *raw = cb->bytes((const char *)args, (intptr_t)(n * 8));
    PyObject *ret = raw ? cb->call(cb->dispatch, "sssN", binding->name, sig->params,
                                   sig->results, raw) : NULL;
    if (!ret) {
        /* Keep the original Python exception set for PyDLL to propagate. */
        wasm_runtime_set_exception(wasm_runtime_get_module_inst(env), "Python callback failed");
        return;
    }
    args[0] = cb->as_bits(ret);
    cb->release(ret);
}

static int bind_callbacks(Instance *p, const Callbacks *cb, char *err)
{
    WASMModule *m = (WASMModule *)p->module;
    if (m->import_count != m->import_function_count)
        return fail(err, "only explicitly bound env functions can be imported");
    if (m->memory_count && wasm_memory_type_get_shared(&m->memories[0]))
        return fail(err, "shared memory is not supported by pocket_wasm");
    /* In single-memory builds wasm_runtime_lookup_memory ignores its name. */
    for (unsigned i = 0; i < m->export_count; i++) {
        WASMExport *e = &m->exports[i];
        if (e->kind == EXPORT_KIND_MEMORY && !strcmp(e->name, "memory"))
            p->exports_memory = true;
    }
    if (!m->import_count) return 1;
    if (m->import_count > 1024) return fail(err, "too many imported functions");
    p->bindings = calloc(m->import_count, sizeof(Binding));
    if (!p->bindings) return fail(err, "out of memory");
    /* WAMR 2.4.6: link the individual import directly, not the process-wide
     * native symbol list (which also permits implicit underscore aliases). */
    for (unsigned i = 0; i < m->import_count; i++) {
        WASMFunctionImport *f = &m->import_functions[i].u.function;
        unsigned j = 0;
        while (j < cb->count && strcmp(f->field_name, cb->names[j])) j++;
        if (strcmp(f->module_name, "env") || j == cb->count) {
            snprintf(err, ERROR_SIZE, "unsupported import: %.128s.%.128s",
                     f->module_name, f->field_name);
            return 0;
        }
        Binding *b = &p->bindings[i];
        b->name = f->field_name;
        b->owner = p;
        if (f->func_type->result_count > 1)
            return fail(err, "a Python callback can return at most one value");
        if (!signature(f->func_type, &b->sig, err)) return 0;
        f->func_ptr_linked = invoke_python;
        f->attachment = b;
        f->call_conv_raw = true;
    }
    /* WAMR treats post-instantiation hooks as locally defined functions. */
    for (unsigned i = 0; i < m->export_count; i++) {
        WASMExport *e = &m->exports[i];
        if (e->kind == EXPORT_KIND_FUNC && e->index < m->import_count &&
            (!strcmp(e->name, "__post_instantiate") || !strcmp(e->name, "__wasm_call_ctors")))
            return fail(err, "cannot re-export callbacks as initialization hooks");
    }
    if (m->start_function < m->import_count)
        return fail(err, "cannot use an imported function as the start section");
    return 1;
}

static void destroy(Instance *p)
{
    if (p->inst) wasm_runtime_deinstantiate(p->inst);
    if (p->module) {
#if WASM_ENABLE_MULTI_MODULE != 0
        /* wasm_runtime_unload is a no-op in this configuration. Our unnamed
         * modules never import each other; no other instance depends on p. */
        wasm_runtime_unregister_module(p->module);
        wasm_unload((WASMModule *)p->module);
#else
        wasm_runtime_unload(p->module);
#endif
    }
    free(p->bytes);
    free(p->bindings);
    free(p);
    if (--users == 0) wasm_runtime_destroy();
}

static int drop(uint64_t id)
{
    Instance **link = &instances;
    while (*link && (*link)->id != id) link = &(*link)->next;
    Instance *p = *link;
    if (p) {
        if (p->active) return 0;
        *link = p->next;
        destroy(p);
    }
    return 1;
}

static uint64_t create(const uint8_t *bytes, uint32_t len, const Callbacks *cb, char *err)
{
    if (len < 8 || len > MODULE_LIMIT || memcmp(bytes, "\0asm\1\0\0\0", 8))
        return fail(err, "expected a wasm32 core module up to 64 MiB");
    Instance *p = calloc(1, sizeof(*p));
    if (!p) return fail(err, "out of memory");
    if (!users && !wasm_runtime_init()) {
        free(p);
        return fail(err, "WAMR initialization failed");
    }
    users++;
    wasm_runtime_set_log_level(WASM_LOG_LEVEL_FATAL);
    /* WAMR modifies the input and borrows it for the module lifetime. */
    p->bytes = malloc(len);
    if (!p->bytes) {
        fail(err, "out of memory");
        goto error;
    }
    memcpy(p->bytes, bytes, len);
    LoadArgs args = { .name = "", .no_resolve = true };
    p->module = wasm_runtime_load_ex(p->bytes, len, &args, err, ERROR_SIZE);
    if (!p->module || !bind_callbacks(p, cb, err)) goto error;
    InstantiationArgs limits = { .default_stack_size = 512 * 1024,
                                 .max_memory_pages = IEC_WASM_MAX_PAGES };
    p->active = cb; /* A start section can invoke callbacks. */
    p->inst = wasm_runtime_instantiate_ex(p->module, &limits, err, ERROR_SIZE);
    p->active = NULL;
    if (!p->inst) goto error;
    p->id = ++next_id;
    p->next = instances;
    instances = p;
    return p->id;
error:
    destroy(p);
    return 0;
}

/* NULL cells queries the signature; otherwise use packed 32-bit Wasm cells.
 * The Python side always supplies room for 128 double-width values. */
static int invoke(uint64_t id, const char *name, Signature *sig, uint32_t *cells,
                  const Callbacks *cb, char *err)
{
    Instance *p = lookup(id);
    if (!p || p->active) return fail(err, "instance closed or already executing");
    wasm_function_inst_t f = wasm_runtime_lookup_function(p->inst, name);
    if (!f) return fail(err, "no such exported function");
    WASMFuncType *type = wasm_runtime_get_function_type(f, Wasm_Module_Bytecode);
    if (!cells) return signature(type, sig, err);
    if (type->param_cell_num > 2 * MAX_VALUES || type->ret_cell_num > 2 * MAX_VALUES)
        return fail(err, "too many parameters or results");
    wasm_exec_env_t env = wasm_runtime_get_exec_env_singleton(p->inst);
    if (!env) return fail(err, "cannot create execution environment");
    p->active = cb;
    bool ok = wasm_runtime_call_wasm(env, f, type->param_cell_num, cells);
    p->active = NULL;
    if (!ok) {
        const char *exception = wasm_runtime_get_exception(p->inst);
        fail(err, exception ? exception : "execution failed");
        wasm_runtime_clear_exception(p->inst);
    }
    return ok;
}

/* Never hand out a view into re-allocatable guest memory. Only an exported
 * memory named "memory" is accessible, including from Python callbacks. */
static int64_t memory(uint64_t id, uint32_t offset, uint32_t len, void *data, int write)
{
    Instance *p = lookup(id);
    if (!p || !p->exports_memory) return -1;
    wasm_memory_inst_t m = wasm_runtime_lookup_memory(p->inst, "memory");
    if (!m) return -1;
    uint64_t size = (uint64_t)wasm_memory_get_bytes_per_page(m)
                    * wasm_memory_get_cur_page_count(m);
    if (offset > size || len > size - offset) return -2;
    if (len) {
        uint8_t *ptr = wasm_memory_get_base_address(m);
        if (!ptr) return -1;
        if (write) memcpy(ptr + offset, data, len);
        else memcpy(data, ptr + offset, len);
    }
    return (int64_t)size;
}

typedef struct {
    __typeof__(&create) create;
    __typeof__(&drop) drop;
    __typeof__(&invoke) invoke;
    __typeof__(&memory) memory;
} PythonAPI;

__attribute__((visibility("default"))) const PythonAPI *iec_wasm_python_v1(void)
{
    static const PythonAPI api = { create, drop, invoke, memory };
    return &api;
}
