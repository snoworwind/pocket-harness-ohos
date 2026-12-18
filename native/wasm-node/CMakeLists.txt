cmake_minimum_required(VERSION 3.16)
project(harmony_wasm C ASM)

# A private interpreter per addon library. No automatic libc or WASI imports:
# the JS caller must provide every import explicitly.
set(WAMR_BUILD_PLATFORM linux)
set(WAMR_BUILD_INTERP 1)
set(WAMR_BUILD_FAST_INTERP 1)
set(WAMR_BUILD_AOT 0)
set(WAMR_BUILD_JIT 0)
set(WAMR_BUILD_FAST_JIT 0)
set(WAMR_BUILD_LIBC_BUILTIN 0)
set(WAMR_BUILD_LIBC_WASI 0)
set(WAMR_BUILD_MULTI_MODULE 0)
set(WAMR_BUILD_SIMD 0)
set(WAMR_BUILD_REF_TYPES 1)
set(WAMR_BUILD_BULK_MEMORY 1)
set(WAMR_BUILD_SHRUNK_MEMORY 0)
set(WAMR_DISABLE_HW_BOUND_CHECK 1)
set(WAMR_DISABLE_WRITE_GS_BASE 1)
set(WAMR_DISABLE_WAKEUP_BLOCKING_OP 1)
set(WAMR_DISABLE_APP_ENTRY 1)
include("${WAMR_ROOT_DIR}/build-scripts/runtime_lib.cmake")

add_library(harmony_wasm MODULE bridge.c ${WAMR_RUNTIME_LIB_SOURCE})
set_target_properties(harmony_wasm PROPERTIES PREFIX "" SUFFIX ".node")
target_include_directories(harmony_wasm PRIVATE "${NODE_SRC}/src")
target_compile_definitions(harmony_wasm PRIVATE NAPI_VERSION=9)
target_compile_options(harmony_wasm PRIVATE
    $<$<COMPILE_LANGUAGE:C>:-fno-strict-aliasing;-fvisibility=hidden>
    $<$<COMPILE_LANG_AND_ID:ASM,Clang>:-Wno-unused-command-line-argument>)
target_link_options(harmony_wasm PRIVATE -Wl,--gc-sections,-z,relro,-z,now,-z,noexecstack
    -Wl,--version-script=${CMAKE_CURRENT_SOURCE_DIR}/exports.map)
target_link_libraries(harmony_wasm PRIVATE m pthread dl)
configure_file(wasm-node.cjs wasm-node.cjs COPYONLY)
