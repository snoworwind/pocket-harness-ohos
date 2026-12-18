# WAMR 2.4.6 implements fixed-width SIMD in the fast interpreter via SIMDe.
# Never let its default FetchContent recipe clone a moving git repository.
if (NOT WAMR_BUILD_FAST_INTERP OR NOT WAMR_BUILD_INTERP OR WAMR_BUILD_JIT
    OR WAMR_BUILD_FAST_JIT OR WAMR_BUILD_AOT)
    message(FATAL_ERROR "Pocket Wasm requires the fast interpreter only")
endif ()
set(FETCHCONTENT_SOURCE_DIR_SIMDE "${WAMR_ROOT_DIR}/simde")
if (NOT EXISTS "${FETCHCONTENT_SOURCE_DIR_SIMDE}/simde/wasm/simd128.h")
    message(FATAL_ERROR "Missing SIMDe headers: use build_wasm.sh")
endif ()
set(WAMR_BUILD_SIMD 1)
set(WAMR_BUILD_LIB_WASI_THREADS 1)
set(WAMR_BUILD_MULTI_MODULE 1)
