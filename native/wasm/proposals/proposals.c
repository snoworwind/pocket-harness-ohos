#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "proposals.h"
/* WAMR 2.4.6's public import descriptor only reports native links, not
 * bytecode links. Inspect the pinned loader's resolution and memory flags. */
#include "wasm.h"

extern uint8_t *read_module(const char *path, uint32_t *size);

static const WasmLibrary *find_library(const WasmProposals *p, const char *name)
{
    for (unsigned i = 0; i < p->count; i++)
        if (!strcmp(name, p->libraries[i].name)) return &p->libraries[i];
    return NULL;
}

int proposals_parse(WasmProposals *p, const char *arg)
{
    if (!strncmp(arg, "--threads=", 10)) {
        if (p->threads || p->count || arg[10] < '1' || arg[10] > '8' || arg[11]) return -1;
        p->threads = (unsigned)(arg[10] - '0');
        return 1;
    }
    if (strncmp(arg, "--link=", 7)) return 0;
    const char *name = arg + 7, *eq = strchr(name, '=');
    if (!eq || eq == name || !eq[1] || p->threads || p->count == WASM_MAX_LIBRARIES) return -1;
    size_t len = (size_t)(eq - name);
    WasmLibrary *lib = &p->libraries[p->count];
    if (len >= sizeof(lib->name) || len != strspn(name,
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")) return -1;
    memcpy(lib->name, name, len);
    lib->name[len] = '\0';
    if (!strcmp(lib->name, "env") || !strcmp(lib->name, "wasi") ||
        !strcmp(lib->name, "wasi_unstable") || !strcmp(lib->name, "wasi_snapshot_preview1") ||
        find_library(p, lib->name)) return -1;
    lib->path = eq + 1;
    p->count++;
    return 1;
}

static bool shared_memory(const WASMModule *m)
{
    return (m->import_memory_count &&
            (m->import_memories[0].u.memory.mem_type.flags & SHARED_MEMORY_FLAG)) ||
           (m->memory_count && (m->memories[0].flags & SHARED_MEMORY_FLAG));
}

bool proposals_prepare(WasmProposals *p)
{
    if (p->threads) wasm_runtime_set_max_thread_num(p->threads);
    /* No module reader: implicit imports must never trigger filesystem I/O.
     * Libraries are leaves, so no capability inheritance or recursive graphs. */
    for (unsigned i = 0; i < p->count; i++) {
        WasmLibrary *lib = &p->libraries[i];
        uint32_t size;
        char error[384] = {0};
        lib->bytes = read_module(lib->path, &size);
        if (!lib->bytes) return false;
        lib->module = wasm_runtime_load(lib->bytes, size, error, sizeof(error));
        WASMModule *m = (WASMModule *)lib->module;
        if (m && (m->import_count || shared_memory(m) || m->start_function != UINT32_MAX)) {
            fprintf(stderr, "wasm: --link=%s: imports, shared memory and start sections are forbidden\n",
                    lib->name);
            return false;
        }
        if (!m || !wasm_runtime_register_module(lib->name, lib->module, error, sizeof(error))) {
            fprintf(stderr, "wasm: --link=%s: %s\n", lib->name, error);
            return false;
        }
    }
    return true;
}

bool proposals_check(const WasmProposals *p, wasm_module_t module)
{
    WASMModule *m = (WASMModule *)module;
    if (m->start_function < m->import_function_count) {
        fputs("wasm: imported start functions are unsupported\n", stderr);
        return false;
    }
    bool shared = shared_memory(m);
    if (shared && !p->threads) {
        fputs("wasm: shared memory requires --threads=N\n", stderr);
        return false;
    }
    for (uint32_t i = 0; i < m->import_function_count; i++) {
        const WASMFunctionImport *fn = &m->import_functions[i].u.function;
        if (!strcmp(fn->module_name, "wasi") && !strcmp(fn->field_name, "thread-spawn")) {
            if (!p->threads || !shared) {
                fputs("wasm: wasi.thread-spawn requires --threads=N and shared memory\n", stderr);
                return false;
            }
        }
        const WasmLibrary *lib = find_library(p, fn->module_name);
        if (!lib) continue;
        if (!fn->import_func_linked || fn->import_module != (WASMModule *)lib->module ||
            fn->func_ptr_linked) {
            fprintf(stderr, "wasm: unresolved or incompatible import: %s.%.128s\n",
                    lib->name, fn->field_name);
            return false;
        }
        const WASMFuncType *type = fn->func_type;
        for (unsigned j = 0; j < type->param_count + type->result_count; j++) {
            if (type->types[j] < VALUE_TYPE_F64 || type->types[j] > VALUE_TYPE_I32) {
                fputs("wasm: --link supports only numeric function signatures\n", stderr);
                return false;
            }
        }
    }
    return true;
}

bool proposals_allows(const WasmProposals *p, const wasm_import_t *item)
{
    if (item->kind == WASM_IMPORT_EXPORT_KIND_FUNC) {
        return find_library(p, item->module_name) != NULL ||
               (p->threads && item->linked && !strcmp(item->module_name, "wasi") &&
                !strcmp(item->name, "thread-spawn"));
    }
    return p->threads && item->kind == WASM_IMPORT_EXPORT_KIND_MEMORY &&
           !strcmp(item->module_name, "env") && !strcmp(item->name, "memory") &&
           (item->u.memory_type->flags & SHARED_MEMORY_FLAG);
}

void proposals_finish(const WasmProposals *p, wasm_module_inst_t inst)
{
    /* As for WAMR's wasm_application_execute_main: a normal return from
     * _start ends workers too. Deinstantiation joins the cluster. */
    if (p->threads && !wasm_runtime_get_exception(inst))
        wasm_runtime_set_exception(inst, "wasi proc exit");
}

void proposals_release(WasmProposals *p)
{
    /* Multi-module WAMR owns the module objects until runtime_destroy. */
    for (unsigned i = 0; i < p->count; i++) {
        free(p->libraries[i].bytes);
        p->libraries[i].bytes = NULL;
    }
}
