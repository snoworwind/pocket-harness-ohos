cmake_minimum_required(VERSION 3.20)
project(iec_wasm_tools LANGUAGES C CXX)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
add_compile_options(-ffunction-sections -fdata-sections -fvisibility=hidden
                    $<$<COMPILE_LANGUAGE:CXX>:-fvisibility-inlines-hidden>)

# Both upstream projects have a BUILD_TOOLS setting. Build the two archives
# only, then link the selected upstream frontends into one IEC command DSO.
foreach(flag BUILD_TOOLS BUILD_TESTS BUILD_SHARED_LIBS BUILD_LLVM_DWARF BUILD_LIBWASM
             ENABLE_WERROR BYN_ENABLE_ASSERTIONS INSTALL_LIBS)
  set(${flag} OFF CACHE BOOL "" FORCE)
endforeach()
set(USE_INTERNAL_SHA256 ON CACHE BOOL "" FORCE)
add_subdirectory(${BINARYEN_SRC} binaryen EXCLUDE_FROM_ALL)
add_subdirectory(${WABT_SRC} wabt EXCLUDE_FROM_ALL)

# Omit the unused wasm2c writer (and thus its PicoSHA2/OpenSSL dependency),
# WABT interpreter, and the C API. No additional submodule checkout required.
get_target_property(sources wabt SOURCES)
list(FILTER sources EXCLUDE REGEX "(src/interp/|src/prebuilt/|src/(c-writer|sha256)\\.cc$)")
set_property(TARGET wabt PROPERTY SOURCES "${sources}")
get_target_property(sources binaryen SOURCES)
# Binaryen 134 still builds the LLVM-dependent outlining pass when DWARF
# is disabled. Use its existing SKIP_OUTLINING guard on the pass registry.
list(FILTER sources EXCLUDE REGEX "(binaryen-c|Outlining|suffix_tree(_node)?)\\.cpp$|tools/fuzzing/")
set_property(TARGET binaryen PROPERTY SOURCES "${sources}")
set_source_files_properties(${BINARYEN_SRC}/src/passes/pass.cpp TARGET_DIRECTORY binaryen
  PROPERTIES COMPILE_DEFINITIONS SKIP_OUTLINING)
target_precompile_headers(binaryen PRIVATE "${BINARYEN_SRC}/src/wasm.h")

add_library(wasmtools SHARED cli.cpp ${WABT_SRC}/src/binary-reader-objdump.cc)
if(CMAKE_CROSSCOMPILING)
  # The SDK libc++_shared.so predates libc++ 22's out-of-line __hash_memory.
  target_sources(wasmtools PRIVATE ../iec/scripts/optional/node-ohos/libcxx_abi_compat.cc)
endif()
foreach(tool wat2wasm wasm2wat wasm-objdump wasm-validate wasm-strip)
  string(REPLACE "-" "_" name ${tool})
  set(source ${WABT_SRC}/src/tools/${tool}.cc)
  set_source_files_properties(${source} PROPERTIES COMPILE_DEFINITIONS
    "main=${name}_main;ProgramMain=${name}_ProgramMain")
  target_sources(wasmtools PRIVATE ${source})
endforeach()
set(opt ${CMAKE_CURRENT_BINARY_DIR}/wasm-opt.cpp)
set_source_files_properties(${opt} PROPERTIES COMPILE_DEFINITIONS main=wasm_opt_main
  COMPILE_OPTIONS -fno-rtti INCLUDE_DIRECTORIES "${BINARYEN_SRC}/src/tools")
target_sources(wasmtools PRIVATE ${opt})
target_include_directories(wasmtools PRIVATE ${BINARYEN_SRC}/src
  ${BINARYEN_SRC}/third_party/FP16/include ${CMAKE_CURRENT_BINARY_DIR}/binaryen)
target_link_libraries(wasmtools PRIVATE wabt binaryen)
target_link_options(wasmtools PRIVATE -Wl,--gc-sections,-z,defs,-z,now,-z,relro,-z,noexecstack
  -Wl,--version-script=${CMAKE_CURRENT_SOURCE_DIR}/exports.map)
set_property(TARGET wasmtools APPEND PROPERTY LINK_DEPENDS ${CMAKE_CURRENT_SOURCE_DIR}/exports.map)
