# shellcheck shell=bash
# Sourced by build_python.sh. pack-native.sh also uses the module names to
# check that the installed libpython.so matches the Python archive.
PY_EXT_MODULES=(regex._regex ahocorasick msgspec._core xxhash._xxhash _brotli
                lz4._version lz4.block._block lz4.frame._frame lz4.stream._stream
  _cffi_backend jiter pydantic_core._pydantic_core cryptography.hazmat.bindings._rust
  orjson.orjson ormsgpack.ormsgpack msgpack._cmsgpack tiktoken._tiktoken
  psutil._psutil_linux greenlet._greenlet zstandard.backend_c yaml._yaml
  rapidfuzz.utils_cpp rapidfuzz.fuzz_cpp
  rapidfuzz.process_cpp_impl rapidfuzz.distance._initialize_cpp rapidfuzz.distance.metrics_cpp
  contourpy._contourpy kiwisolver._cext
  numpy._core._multiarray_umath numpy.fft._pocketfft_umath
  numpy.linalg.lapack_lite numpy.linalg._umath_linalg
  numpy.random._bounded_integers numpy.random._common numpy.random._mt19937 numpy.random._philox
  numpy.random._pcg64 numpy.random._sfc64 numpy.random.bit_generator numpy.random._generator numpy.random.mtrand
  matplotlib.backends._backend_agg matplotlib._c_internal_utils matplotlib.ft2font
  matplotlib._image matplotlib._path matplotlib._qhull matplotlib._tri matplotlib._ttconv
  aiohttp._http_parser aiohttp._http_writer aiohttp._websocket.{mask,reader_c}
  multidict._multidict frozenlist._frozenlist yarl._quoting_c propcache._helpers_c
  httptools.parser.{parser,url_parser} websockets.speedups markupsafe._speedups wrapt._wrappers
  nacl._sodium bcrypt._bcrypt watchfiles._rust_notify
  pandas._libs.{_cyutility,algos,arrays,groupby,hashing,hashtable,index,indexing,internals,interval,join,lib,missing,pandas_datetime}
  pandas._libs.{pandas_parser,parsers,_ujson,ops,ops_dispatch,properties,reshape,sas,byteswap,sparse,tslib,testing,writers}
  pandas._libs.tslibs.{base,ccalendar,dtypes,conversion,fields,nattype,np_datetime,offsets}
  pandas._libs.tslibs.{parsing,period,strptime,timedeltas,timestamps,timezones,tzconversion,vectorized}
  pandas._libs.window.{aggregations,indexers})

python_ext_source() {
	local name="$1" ver="$2" path="$3" sha="$4"
	local archive="$name-$ver.tar.gz" src="$PY_EXT_DIR/$name"
	iec_fetch_verified "https://files.pythonhosted.org/packages/$path/$archive" \
		"$SOURCE_CACHE/$archive" "$sha" "$name $ver"
	mkdir -p "$src"
	tar -xzf "$SOURCE_CACHE/$archive" -C "$src" --strip-components=1
	mkdir -p "$PY_EXT_SITE/$name-$ver.dist-info"
	cp "$src/PKG-INFO" "$PY_EXT_SITE/$name-$ver.dist-info/METADATA"
}

# Include the relative path in object names (both Brotli codecs have static_init.c).
python_ext_compile() {
	local pkg="$1" file obj
	shift
	local flags=()
	while [[ "$1" == -* ]]; do flags+=("$1"); shift; done
	for file in "$@"; do
		file="${file#"$PY_EXT_DIR/$pkg/"}"
		obj="$PY_EXT_DIR/${pkg}_${file//\//_}.o"
		$CC_TARGET $PY_CFLAGS -DNDEBUG -I"$PY_SRC/Include" -I"$BLD" "${flags[@]}" \
			-c "$PY_EXT_DIR/$pkg/$file" -o "$obj"
		PY_EXT_OBJS+=("$obj")
	done
}

build_python_extensions() {
	PY_EXT_DIR="$BUILD/python-extensions"
	PY_EXT_SITE="$PY_EXT_DIR/site-packages"
	PY_EXT_OBJS=()
	rm -rf "$PY_EXT_DIR"
	mkdir -p "$PY_EXT_SITE"
	python_ext_source regex 2026.12.19 d9/ba/c90ca0c8ab62bd547a9d200c2402c19147c2247f5deb4e21701474398be0 \
		"$(iec_sha_or IEC_REGEX_SHA256 a37cc60c211acc3964e62acea22188636f90c6d4a017e0b1adf171219f7ae724)"
	python_ext_source pyahocorasick 2.3.1 b0/3c/dc9e31a0f004eabe2ef5d31456766555a02e2af29e159daa31266934af79 \
		"$(iec_sha_or IEC_PYAHOCORASICK_SHA256 9d0f6bb522237ed7f111ed59c9e8baea7d1e75813587b6773babd43bda35db9f)"
	python_ext_source msgspec 0.23.0 7b/72/c9d89595763e54800d2c136efadfb65c8ae789bc85b8a0c890358f967667 \
		"$(iec_sha_or IEC_MSGSPEC_SHA256 a0d57d3ca7734542eb6861e72d974ab051e6cf73ea6b01b263f77170593362be)"
	python_ext_source xxhash 4.1.0 c9/b5/3d11d3830ace56d67ea83136c24385c3b07da5a9bc62b73b0b94ac096da3 \
		"$(iec_sha_or IEC_XXHASH_SHA256 c9b288e4c1f5dae54417bc8a05e6f6daf505783d916b4783f4dd2f2e7d5db486)"
	python_ext_source brotli 1.2.1 cf/81/1546c983678a9b4e77cb4718eaedd1b2caf24a6cdbf1eb8775938d22aff7 \
		"$(iec_sha_or IEC_BROTLI_SHA256 02b2f7b5a83485efe448a44ddf7983def05c3bb1dcf917d4f7154070260e13de)"
	python_ext_source lz4 4.4.5 57/51/f1b86d93029f418033dddf9b9f79c8d2641e7454080478ee2aab5123173e \
		"$(iec_sha_or IEC_LZ4_SHA256 5f0b9e53c1e82e88c10d7c180069363980136b9d7a8306c4dca4f760d60c39f0)"

	python_ext_compile regex src/_regex.c src/_regex_unicode.c
	python_ext_compile pyahocorasick -DAHOCORASICK_UNICODE src/pyahocorasick.c
	python_ext_compile msgspec src/msgspec/_core.c
	# LZ4 vendors an older xxHash. Keep the Python binding's symbols separate.
	python_ext_compile xxhash -DXXH_NAMESPACE=PyXXH_ -I"$PY_EXT_DIR/xxhash/deps/xxhash" \
		src/_xxhash.c deps/xxhash/xxhash.c
	python_ext_compile brotli -I"$PY_EXT_DIR/brotli/c/include" python/_brotli.c \
		"$PY_EXT_DIR"/brotli/c/{common,dec,enc}/*.c
	python_ext_compile lz4 -I"$PY_EXT_DIR/lz4/lz4libs" lz4libs/{lz4,lz4hc,lz4frame,xxhash}.c \
		lz4/_version.c lz4/block/_block.c lz4/frame/_frame.c lz4/stream/_stream.c

	local pkg
	for pkg in regex xxhash lz4; do
		mkdir -p "$PY_EXT_SITE/$pkg"
		cp "$PY_EXT_DIR/$pkg/$pkg/"*.py "$PY_EXT_SITE/$pkg/"
	done
	for pkg in block frame stream; do
		mkdir -p "$PY_EXT_SITE/lz4/$pkg"
		cp "$PY_EXT_DIR/lz4/lz4/$pkg/"*.py "$PY_EXT_SITE/lz4/$pkg/"
	done
	mkdir -p "$PY_EXT_SITE/msgspec"
	cp "$PY_EXT_DIR/msgspec/src/msgspec/"*.py "$PY_EXT_SITE/msgspec/"
	cp "$PY_EXT_DIR/brotli/python/brotli.py" "$PY_EXT_SITE/"

	# Build the mixed Rust/C/C++ packages with the same CPython configuration.
	mkdir -p "$PY_EXT_DIR/packages"
	(
		cd "$PY_EXT_DIR/packages"
		export PY_SRC BLD SOURCE_CACHE HOST_PYTHON="$HOST_PY" IEC_OPENSSL_DIR="$OPENSSL_DIR"
		bash "$IEC_ROOT/scripts/optional/python-ohos/packages.sh"
	)
	PY_EXT_OBJS+=("$PY_EXT_DIR/packages/objects/"*.o)
	cp -a "$PY_EXT_DIR/packages/site/." "$PY_EXT_SITE/"
}
