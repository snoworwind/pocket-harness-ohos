#ifndef POCKET_WASM_NET_H
#define POCKET_WASM_NET_H

#include "wasm_export.h"

/* One zero-initialized context per command. WAMR retains pointers to symbols
 * and their attachments, so the context must outlive wasm_runtime_destroy(). */
typedef struct {
    char host[254];
    uint16_t port;
    uint32_t address; /* network byte order; 0 means unresolved */
} WasmNetGrant;

typedef struct {
    WasmNetGrant grants[16];
    unsigned count;
    unsigned attempts;
    struct { int fd; uint32_t handle; } slots[8];
    NativeSymbol symbols[4];
} WasmNet;

bool wasm_net_grant(WasmNet *net, const char *endpoint);
bool wasm_net_register(WasmNet *net);
bool wasm_net_import(const char *module, const char *name);
void wasm_net_destroy(WasmNet *net);

#endif
