# Sourced from modules.sh. Each HTTP parser bundles a different llhttp.
# Localize implementation symbols before linking them into the interpreter.
isolate_parser() {
  local module=$1
  shift
  compile "$module" cc "$@"
  "$OHOS_SDK/native/llvm/bin/llvm-objcopy" --keep-global-symbol="PyInit_$module" "objects/$module.o"
}
isolate_parser _http_parser -DLLHTTP_STRICT_MODE=0 -Iaiohttp/vendor/llhttp/build \
  aiohttp/aiohttp/{_http_parser,_find_header}.c aiohttp/vendor/llhttp/{build/c/llhttp,src/native/api,src/native/http}.c
compile aiohttp cc aiohttp/aiohttp/{_http_writer,_websocket/mask,_websocket/reader_c}.c
isolate_parser parser -Ihttptools/vendor/llhttp/{include,src} \
  httptools/httptools/parser/parser.c httptools/vendor/llhttp/src/{api,http,llhttp}.c
isolate_parser url_parser -Ihttptools/vendor/http-parser \
  httptools/httptools/parser/url_parser.c httptools/vendor/http-parser/http_parser.c

compile multidict cc multidict/multidict/_multidict.c
cython -3 --cplus -o frozenlist/_frozenlist.cpp frozenlist/frozenlist/_frozenlist.pyx
compile frozenlist cxx -std=c++17 frozenlist/_frozenlist.cpp
for file in yarl/yarl/_quoting_c propcache/src/propcache/_helpers_c; do
  cython -3 -o "$file.c" "$file.pyx"
  compile "${file##*/}" cc "$file.c"
done
compile websockets cc websockets/src/websockets/speedups.c
compile markupsafe cc markupsafe/src/markupsafe/_speedups.c
compile wrapt cc wrapt/src/wrapt/_wrappers.c

# PyNaCl ships a pinned copy of libsodium. Generate CFFI's C source only
# on the host, then compile the binding and sodium for the same OHOS ABI.
(
  root=$PWD
  cd pynacl/src/libsodium
  CC="$root/cc" AR="$OHOS_SDK/native/llvm/bin/llvm-ar" RANLIB="$OHOS_SDK/native/llvm/bin/llvm-ranlib" \
    CFLAGS="-Os -fPIC -ffunction-sections -fdata-sections" \
    ./configure --host=aarch64-linux-musl --build=x86_64-linux-gnu \
      --disable-shared --enable-static --disable-pie --prefix="$root/prefix"
  make -j"$JOBS"
  make install
)
PYNACL_SODIUM_STATIC=1 "$HOST_PYTHON" -c \
  'import runpy; runpy.run_path("pynacl/src/bindings/build.py")["ffi"].emit_c_code("pynacl/_sodium.c")'
./cc "${incs[@]}" -Iprefix/include -c pynacl/_sodium.c -o objs/sodium.o
ld.lld-22 -r --gc-sections --force-group-allocation -u PyInit__sodium objs/sodium.o prefix/lib/libsodium.a -o objects/sodium.o
"$OHOS_SDK/native/llvm/bin/llvm-objcopy" --keep-global-symbol=PyInit__sodium objects/sodium.o
