#ifndef POCKET_WASM_INSPECT_H
#define POCKET_WASM_INSPECT_H
#include <stdio.h>
#include "wasm_export.h"
enum Inspection { RUN, INSPECT, IMPORTS, EXPORTS, FEATURES, VALIDATE };
int describe_module(wasm_module_t module, enum Inspection mode, uint32_t size);
void print_name(FILE *out, const char *name);
#endif
