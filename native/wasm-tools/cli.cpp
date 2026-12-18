// IEC runs each command in a dedicated process. Upstream owns option state,
// stdio and process exit; these are not reentrant library APIs.
#include <cstdlib>
#include <vector>

#define IEC_ENTRY(name) extern "C" __attribute__((visibility("default"))) \
    int iec_##name##_main(int argc, char **argv)
#define WABT_ENTRY(name) \
    int name##_main(int, char **); \
    IEC_ENTRY(name) { return name##_main(argc, argv); }

WABT_ENTRY(wat2wasm)
WABT_ENTRY(wasm2wat)
WABT_ENTRY(wasm_objdump)
WABT_ENTRY(wasm_validate)
WABT_ENTRY(wasm_strip)

int wasm_opt_main(int, const char **);
IEC_ENTRY(wasm_opt) {
    // Don't fan out across every core of a phone by default.
    setenv("BINARYEN_CORES", "1", 0);
    std::vector<const char *> args(argv, argv + argc);
    args.push_back(nullptr);
    return wasm_opt_main(argc, args.data());
}
