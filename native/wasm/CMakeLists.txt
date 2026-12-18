cmake_minimum_required(VERSION 3.16)
project(wasmcmd C ASM)

# The same interpreter and WASI implementation run on Linux and OHOS/musl.
# No native code generation, signal-based memory checks or dynamic modules.
set(WAMR_BUILD_PLATFORM linux)
set(WAMR_BUILD_INTERP 1)
set(WAMR_BUILD_FAST_INTERP 1)
set(WAMR_BUILD_AOT 0)
set(WAMR_BUILD_JIT 0)
set(WAMR_BUILD_FAST_JIT 0)
set(WAMR_BUILD_LIBC_BUILTIN 0)
set(WAMR_BUILD_LIBC_WASI 1)
set(WAMR_BUILD_REF_TYPES 1)
set(WAMR_BUILD_BULK_MEMORY 1)
set(WAMR_BUILD_SHRUNK_MEMORY 0)
set(WAMR_DISABLE_HW_BOUND_CHECK 1)
set(WAMR_DISABLE_WRITE_GS_BASE 1)
set(WAMR_DISABLE_WAKEUP_BLOCKING_OP 1)
set(WAMR_DISABLE_APP_ENTRY 1)
set(WAMR_BUILD_INSTRUCTION_METERING 1)
set(WAMR_BUILD_DUMP_CALL_STACK 1)
set(WAMR_BUILD_CUSTOM_NAME_SECTION 1)
include("${CMAKE_CURRENT_SOURCE_DIR}/proposals/config.cmake")
include("${WAMR_ROOT_DIR}/build-scripts/runtime_lib.cmake")

# IEC starts the command with cwd and file descriptors already installed. Do
# not wrap WASI's openat/realpath with the IEC simulated symlink resolver:
# guest file operations must stay relative to their directory capabilities.
add_library(wasmcmd SHARED wasm_cli.c budget.c inspect.c proposals/proposals.c
    network/wasm_net.c python/bridge.c ${WAMR_RUNTIME_LIB_SOURCE})
target_compile_definitions(wasmcmd PRIVATE IEC_WASM_MAX_PAGES=4096)
target_compile_options(wasmcmd PRIVATE
    $<$<COMPILE_LANGUAGE:C>:-fno-strict-aliasing;-fvisibility=hidden>
    $<$<COMPILE_LANG_AND_ID:ASM,Clang>:-Wno-unused-command-line-argument>)
# Removing socket support leaves three of the pinned wrapper's inline helpers unused.
set_source_files_properties("${WAMR_ROOT_DIR}/core/iwasm/libraries/libc-wasi/libc_wasi_wrapper.c"
    PROPERTIES COMPILE_OPTIONS -Wno-unused-function)
target_link_options(wasmcmd PRIVATE -Wl,--gc-sections,-z,defs,-z,relro,-z,now,-z,noexecstack
    -Wl,--version-script=${CMAKE_CURRENT_SOURCE_DIR}/exports.map)
set_property(TARGET wasmcmd APPEND PROPERTY LINK_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/exports.map")
target_link_libraries(wasmcmd PRIVATE m pthread dl)

if(WASM_HOST_TEST)
    add_executable(wasm host_main.c)
    target_link_libraries(wasm PRIVATE wasmcmd)
endif()
