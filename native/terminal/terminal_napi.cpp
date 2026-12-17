// terminal_napi.cpp — libghostty-vt 原生终端内核的 NAPI 入口。
//
// 对 ArkTS 保持与 libvterm 版本一致的交付约定：
//   - 屏幕以定长 cell 缓冲交付，每 cell 16 字节（chars u32 / fg u32 / bg u32 /
//     attrs u8 / width u8 / pad u16）；
//   - 颜色是 0xRRGGBB，0xFFFFFFFF 表示默认色（由 ArkTS 侧映射主题）；
//   - 句柄 0 表示创建失败；所有调用必须在同一线程（当前是 UI 线程）。
#include <napi/native_api.h>

#include <cstdint>
#include <mutex>
#include <string>

#include "terminal_core.h"

#define DSH_MAX_COLS 1024
#define DSH_MAX_ROWS 1024
#define DSH_MAX_HANDLES 256

typedef struct {
    DshTerminalCore* term;
    uint32_t generation;
} DshHandleSlot;

static std::mutex g_handles_mu;
static DshHandleSlot g_handles[DSH_MAX_HANDLES];

static bool DshDecodeHandle(napi_env env, napi_value value, uint32_t* out_slot, uint32_t* out_gen) {
    double raw = 0;
    if (napi_get_value_double(env, value, &raw) != napi_ok) return false;
    if (!(raw > 0.0) || raw > 9007199254740991.0) return false;
    uint64_t packed = (uint64_t)raw;
    if ((double)packed != raw) return false;
    uint64_t slot = packed & 0xFFFFu;
    uint64_t gen = packed >> 16;
    if (slot >= DSH_MAX_HANDLES || gen == 0 || gen > 0xFFFFFFFFu) return false;
    *out_slot = (uint32_t)slot;
    *out_gen = (uint32_t)gen;
    return true;
}

static DshTerminalCore* DshLookupLocked(napi_env env, napi_value value) {
    uint32_t slot = 0;
    uint32_t gen = 0;
    if (!DshDecodeHandle(env, value, &slot, &gen)) return NULL;
    if (g_handles[slot].term == NULL || g_handles[slot].generation != gen) return NULL;
    return g_handles[slot].term;
}

static uint64_t DshRegisterHandle(DshTerminalCore* term) {
    std::lock_guard<std::mutex> lock(g_handles_mu);
    for (uint32_t i = 0; i < DSH_MAX_HANDLES; i++) {
        if (g_handles[i].term == NULL) {
            uint32_t gen = g_handles[i].generation + 1u;
            if (gen == 0u) gen = 1u;
            g_handles[i].generation = gen;
            g_handles[i].term = term;
            return ((uint64_t)gen << 16) | (uint64_t)i;
        }
    }
    return 0;
}

static DshTerminalCore* DshReleaseHandle(napi_env env, napi_value value) {
    uint32_t slot = 0;
    uint32_t gen = 0;
    if (!DshDecodeHandle(env, value, &slot, &gen)) return NULL;
    std::lock_guard<std::mutex> lock(g_handles_mu);
    if (g_handles[slot].term == NULL || g_handles[slot].generation != gen) return NULL;
    DshTerminalCore* term = g_handles[slot].term;
    g_handles[slot].term = NULL;
    uint32_t next_gen = g_handles[slot].generation + 1u;
    if (next_gen == 0u) next_gen = 1u;
    g_handles[slot].generation = next_gen;
    return term;
}

static napi_value MakeInt(napi_env env, int value) {
    napi_value out = NULL;
    napi_create_int32(env, value, &out);
    return out;
}

// 句柄为 48 位不透明 ID（(generation << 16) | slot），精确落在 JS number 安全整数范围内，
// 避免向 JS 暴露裸指针（防止 UAF / 双重释放 / ARM64 高位指针截断）。
static napi_value MakeHandle(napi_env env, uint64_t handle_id) {
    napi_value out = NULL;
    napi_create_double(env, (double)handle_id, &out);
    return out;
}

static napi_value Create(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {NULL, NULL};
    napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
    int32_t cols = 0;
    int32_t rows = 0;
    if (argc < 2 || napi_get_value_int32(env, argv[0], &cols) != napi_ok ||
        napi_get_value_int32(env, argv[1], &rows) != napi_ok) {
        return MakeInt(env, 0);
    }
    if (cols < 2 || cols > DSH_MAX_COLS || rows < 1 || rows > DSH_MAX_ROWS) return MakeInt(env, 0);
    DshTerminalCore* term = dsh_terminal_core_create((int)cols, (int)rows);
    if (term == NULL) return MakeInt(env, 0);
    uint64_t handle_id = DshRegisterHandle(term);
    if (handle_id == 0) {
        dsh_terminal_core_destroy(term);
        return MakeInt(env, 0);
    }
    return MakeHandle(env, handle_id);
}

static napi_value Destroy(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {NULL};
    napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
    DshTerminalCore* term = argc > 0 ? DshReleaseHandle(env, argv[0]) : NULL;
    napi_value out = NULL;
    napi_get_undefined(env, &out);
    if (term == NULL) return out;
    dsh_terminal_core_destroy(term);
    return out;
}

// input(handle, Uint8Array | ArrayBuffer)
static napi_value Input(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {NULL, NULL};
    napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
    napi_value out = NULL;
    napi_get_undefined(env, &out);
    if (argc < 2) return out;

    bool isTyped = false;
    napi_is_typedarray(env, argv[1], &isTyped);
    unsigned char* data = NULL;
    size_t length = 0;
    if (isTyped) {
        napi_typedarray_type type;
        napi_value buffer = NULL;
        size_t offset = 0;
        void* raw = NULL;
        if (napi_get_typedarray_info(env, argv[1], &type, &length, &raw, &buffer, &offset) !=
                napi_ok ||
            raw == NULL) {
            return out;
        }
        if (type != napi_uint8_array && type != napi_uint8_clamped_array) return out;
        data = (unsigned char*)raw;
    } else {
        void* raw = NULL;
        if (napi_get_arraybuffer_info(env, argv[1], &raw, &length) != napi_ok || raw == NULL) {
            return out;
        }
        data = (unsigned char*)raw;
    }
    std::lock_guard<std::mutex> lock(g_handles_mu);
    DshTerminalCore* term = DshLookupLocked(env, argv[0]);
    if (term != NULL && data != NULL && length > 0) {
        dsh_terminal_core_input(term, data, length);
    }
    return out;
}

static napi_value Resize(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value argv[3] = {NULL, NULL, NULL};
    napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
    napi_value out = NULL;
    napi_get_undefined(env, &out);
    if (argc < 3) return out;
    int32_t cols = 0;
    int32_t rows = 0;
    if (napi_get_value_int32(env, argv[1], &cols) != napi_ok ||
        napi_get_value_int32(env, argv[2], &rows) != napi_ok) {
        return out;
    }
    if (cols < 2 || cols > DSH_MAX_COLS || rows < 1 || rows > DSH_MAX_ROWS) return out;
    std::lock_guard<std::mutex> lock(g_handles_mu);
    DshTerminalCore* term = DshLookupLocked(env, argv[0]);
    if (term != NULL) dsh_terminal_core_resize(term, (int)cols, (int)rows);
    return out;
}

static napi_value CopyScreen(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {NULL, NULL};
    napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
    if (argc < 2) return MakeInt(env, -1);
    void* raw = NULL;
    size_t length = 0;
    if (napi_get_arraybuffer_info(env, argv[1], &raw, &length) != napi_ok || raw == NULL) {
        return MakeInt(env, -1);
    }
    std::lock_guard<std::mutex> lock(g_handles_mu);
    DshTerminalCore* term = DshLookupLocked(env, argv[0]);
    if (term == NULL) return MakeInt(env, -1);
    return MakeInt(env, dsh_terminal_core_copy_screen(term, (unsigned char*)raw, length));
}

static napi_value ScrollbackCount(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {NULL};
    napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
    if (argc < 1) return MakeInt(env, 0);
    std::lock_guard<std::mutex> lock(g_handles_mu);
    DshTerminalCore* term = DshLookupLocked(env, argv[0]);
    return MakeInt(env, term == NULL ? 0 : dsh_terminal_core_scrollback_count(term));
}

static napi_value CopyScrollback(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value argv[3] = {NULL, NULL, NULL};
    napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
    if (argc < 3) return MakeInt(env, -1);
    int32_t index = 0;
    if (napi_get_value_int32(env, argv[1], &index) != napi_ok) return MakeInt(env, -1);
    void* raw = NULL;
    size_t length = 0;
    if (napi_get_arraybuffer_info(env, argv[2], &raw, &length) != napi_ok || raw == NULL) {
        return MakeInt(env, -1);
    }
    std::lock_guard<std::mutex> lock(g_handles_mu);
    DshTerminalCore* term = DshLookupLocked(env, argv[0]);
    if (term == NULL) return MakeInt(env, -1);
    return MakeInt(env, dsh_terminal_core_copy_scrollback(term, (int)index, (unsigned char*)raw,
                                                         length));
}

static napi_value Cursor(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {NULL};
    napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
    if (argc < 1) return MakeInt(env, 0);
    std::lock_guard<std::mutex> lock(g_handles_mu);
    DshTerminalCore* term = DshLookupLocked(env, argv[0]);
    if (term == NULL) return MakeInt(env, 0);
    return MakeInt(env, (int32_t)dsh_terminal_core_cursor(term));
}

static napi_value ReadOutput(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {NULL};
    napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
    std::string output;
    if (argc > 0) {
        std::lock_guard<std::mutex> lock(g_handles_mu);
        DshTerminalCore* term = DshLookupLocked(env, argv[0]);
        if (term != NULL) output = dsh_terminal_core_take_output(term);
    }
    napi_value result = NULL;
    napi_create_string_utf8(env, output.data(), output.size(), &result);
    return result;
}

static napi_value CellBytes(napi_env env, napi_callback_info info) {
    (void)info;
    return MakeInt(env, DSH_TERMINAL_CELL_BYTES);
}

static napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"create", NULL, Create, NULL, NULL, NULL, napi_default, NULL},
        {"destroy", NULL, Destroy, NULL, NULL, NULL, napi_default, NULL},
        {"input", NULL, Input, NULL, NULL, NULL, napi_default, NULL},
        {"resize", NULL, Resize, NULL, NULL, NULL, napi_default, NULL},
        {"copyScreen", NULL, CopyScreen, NULL, NULL, NULL, napi_default, NULL},
        {"scrollbackCount", NULL, ScrollbackCount, NULL, NULL, NULL, napi_default, NULL},
        {"copyScrollback", NULL, CopyScrollback, NULL, NULL, NULL, napi_default, NULL},
        {"cursor", NULL, Cursor, NULL, NULL, NULL, napi_default, NULL},
        {"cellBytes", NULL, CellBytes, NULL, NULL, NULL, napi_default, NULL},
        {"readOutput", NULL, ReadOutput, NULL, NULL, NULL, napi_default, NULL},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}

static napi_module g_terminal_module = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = NULL,
    .nm_register_func = Init,
    .nm_modname = "dsh_terminal",
    .nm_priv = NULL,
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterDshTerminalModule(void) {
    napi_module_register(&g_terminal_module);
}
