#include <stdio.h>
#include "inspect.h"
#include "wasm.h"

/* Don't pass control sequences from a module to the user's terminal. */
void print_name(FILE *out, const char *name)
{
    const unsigned char *p = (const unsigned char *)name;
    size_t n = 0;
    for (; *p && n < 256; p++, n++) {
        if (*p >= 32 && *p < 127 && *p != '\\') fputc(*p, out);
        else fprintf(out, "\\x%02x", *p);
    }
    if (*p) fputs("...", out);
}

static const char *value_type(wasm_valkind_t t)
{
    switch (t) {
        case WASM_I32: return "i32";
        case WASM_I64: return "i64";
        case WASM_F32: return "f32";
        case WASM_F64: return "f64";
        case WASM_V128: return "v128";
        case WASM_FUNCREF: return "funcref";
        case WASM_EXTERNREF: return "externref";
        default: return "?";
    }
}

static void signature(wasm_func_type_t f, bool results)
{
    uint32_t n = results ? wasm_func_type_get_result_count(f) : wasm_func_type_get_param_count(f);
    putchar('(');
    for (uint32_t i = 0; i < n && i < 128; i++) {
        if (i) fputs(", ", stdout);
        fputs(value_type(results ? wasm_func_type_get_result_valkind(f, i)
                                 : wasm_func_type_get_param_valkind(f, i)), stdout);
    }
    if (n > 128) fputs(", ...", stdout);
    putchar(')');
}

static void describe_type(const wasm_export_t *item)
{
    switch (item->kind) {
        case WASM_IMPORT_EXPORT_KIND_FUNC:
            fputs(" func ", stdout);
            signature(item->u.func_type, false);
            fputs(" -> ", stdout);
            signature(item->u.func_type, true);
            break;
        case WASM_IMPORT_EXPORT_KIND_MEMORY:
            printf(" memory%s", wasm_memory_type_get_shared(item->u.memory_type) ? " shared" : "");
            break;
        case WASM_IMPORT_EXPORT_KIND_TABLE:
            printf(" table %s", value_type(wasm_table_type_get_elem_kind(item->u.table_type)));
            break;
        case WASM_IMPORT_EXPORT_KIND_GLOBAL:
            printf(" global %s%s", wasm_global_type_get_mutable(item->u.global_type) ? "mut " : "",
                   value_type(wasm_global_type_get_valkind(item->u.global_type)));
            break;
    }
    putchar('\n');
}

/* Only consult loader metadata. Never instantiate (a start section could
 * perform I/O even if the user did not specify a function to invoke). */
int describe_module(wasm_module_t module, enum Inspection mode, uint32_t size)
{
    if (mode == VALIDATE) return 0;
    if (mode == INSPECT || mode == FEATURES) {
        const WASMModule *m = (WASMModule *)module;
        const WASMMemoryType *mem = m->import_memory_count ? &m->import_memories[0].u.memory.mem_type :
                                    m->memory_count ? &m->memories[0] : NULL;
        printf("wasm32 core, %u bytes%s\n", size, m->import_wasi_api ? ", WASI Preview 1 imports" : "");
        printf("Start section: %s\n", m->start_function == UINT32_MAX ? "no" : "yes");
        if (mem) printf("Memory: initial=%u effective-max=%u pages (64 KiB)%s\n",
                        mem->init_page_count, mem->max_page_count,
                        mem->flags & SHARED_MEMORY_FLAG ? " shared" : "");
        printf("Instructions: simd128=%s atomics=%s bulk-memory=%s\n",
               m->pocket_simd ? "yes" : "no", m->pocket_atomics ? "yes" : "no",
               m->pocket_bulk ? "yes" : "no");
        if (mode == FEATURES) return ferror(stdout) ? 1 : 0;
    }
    if (mode != EXPORTS) {
        int32_t count = wasm_runtime_get_import_count(module);
        printf("Imports (%d):\n", count);
        for (int32_t i = 0; i < count; i++) {
            wasm_import_t imp = {0};
            wasm_runtime_get_import_type(module, i, &imp);
            fputs("  ", stdout);
            print_name(stdout, imp.module_name);
            putchar('.');
            print_name(stdout, imp.name);
            wasm_export_t item = { .kind = imp.kind };
            switch (imp.kind) {
                case WASM_IMPORT_EXPORT_KIND_FUNC: item.u.func_type = imp.u.func_type; break;
                case WASM_IMPORT_EXPORT_KIND_TABLE: item.u.table_type = imp.u.table_type; break;
                case WASM_IMPORT_EXPORT_KIND_MEMORY: item.u.memory_type = imp.u.memory_type; break;
                case WASM_IMPORT_EXPORT_KIND_GLOBAL: item.u.global_type = imp.u.global_type; break;
            }
            describe_type(&item);
        }
    }
    if (mode != IMPORTS) {
        int32_t count = wasm_runtime_get_export_count(module);
        printf("Exports (%d):\n", count);
        for (int32_t i = 0; i < count; i++) {
            wasm_export_t item = {0};
            wasm_runtime_get_export_type(module, i, &item);
            fputs("  ", stdout);
            print_name(stdout, item.name);
            describe_type(&item);
        }
    }
    return ferror(stdout) ? 1 : 0;
}
