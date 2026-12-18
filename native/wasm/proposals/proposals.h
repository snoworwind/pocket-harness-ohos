#ifndef IEC_WASM_PROPOSALS_H
#define IEC_WASM_PROPOSALS_H

#include "wasm_export.h"

#define WASM_MAX_LIBRARIES 8

typedef struct {
    char name[64];
    const char *path;
    uint8_t *bytes;
    wasm_module_t module;
} WasmLibrary;

typedef struct {
    WasmLibrary libraries[WASM_MAX_LIBRARIES];
    unsigned count;
    unsigned threads;
} WasmProposals;

/* Return 1 if handled, 0 for unrelated options, -1 for invalid options. */
int proposals_parse(WasmProposals *p, const char *arg);
bool proposals_prepare(WasmProposals *p);
bool proposals_check(const WasmProposals *p, wasm_module_t module);
bool proposals_allows(const WasmProposals *p, const wasm_import_t *item);
void proposals_finish(const WasmProposals *p, wasm_module_inst_t inst);
void proposals_release(WasmProposals *p);

#endif
