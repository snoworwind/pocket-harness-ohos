"""Call numeric wasm32 exports in process. Use only with trusted modules.

    with load('math.wasm') as m:
        print(m.exports.add(10, 20))

See docs/WASM-PYTHON.md for memory, callbacks and isolation limits.
"""

import ctypes as _c
from functools import partial as _partial
import os as _os
import struct as _struct
import weakref as _weakref

__all__ = ['WasmError', 'Instance', 'load', 'loads']
_MAX_FILE = 64 << 20
_MAX_MEMORY = 256 << 20
_MAX_VALUES = 128
_U32, _U64, _Ptr = _c.c_uint32, _c.c_uint64, _c.c_void_p
_function = _c.PYFUNCTYPE  # Native calls with GIL; never builds executable callback thunks.


class WasmError(RuntimeError):
    """Invalid module, unsupported import/export, trap or closed instance."""


class _Callbacks(_c.Structure):
    _fields_ = [('call', _Ptr), ('bytes', _Ptr), ('as_bits', _Ptr), ('release', _Ptr),
                ('dispatch', _c.py_object), ('names', _c.POINTER(_c.c_char_p)),
                ('count', _U32)]


class _Signature(_c.Structure):
    _fields_ = [('params', _c.c_char * (_MAX_VALUES + 1)),
                ('results', _c.c_char * (_MAX_VALUES + 1))]


class _API(_c.Structure):
    _fields_ = [
        ('create', _function(_U64, _c.c_char_p, _U32, _c.POINTER(_Callbacks), _Ptr)),
        ('drop', _function(_c.c_int, _U64)),
        ('invoke', _function(_c.c_int, _U64, _c.c_char_p, _c.POINTER(_Signature),
                             _Ptr, _c.POINTER(_Callbacks), _Ptr)),
        ('memory', _function(_c.c_int64, _U64, _U32, _U32, _Ptr, _c.c_int)),
    ]


_api = None


def _library_path():
    # exec_so loads libpython.so RTLD_GLOBAL. Derive the sibling HAP library
    # from its actual address, not cwd, PYTHONHOME, PATH or a user launcher.
    class DlInfo(_c.Structure):
        _fields_ = [('path', _c.c_char_p), ('base', _Ptr), ('name', _Ptr), ('addr', _Ptr)]

    info = DlInfo()
    dladdr = _c.CDLL(None).dladdr
    dladdr.argtypes = [_Ptr, _c.POINTER(DlInfo)]
    if not dladdr(_c.pythonapi.Py_BytesMain, _c.byref(info)) or not info.path:
        raise ImportError('cannot locate bundled libpython.so')
    path = _os.fsdecode(info.path)
    if not _os.path.isabs(path) or _os.path.basename(path) != 'libpython.so':
        raise ImportError('pocket_wasm requires the bundled Pocket Harness Python')
    return _os.path.join(_os.path.dirname(path), 'libwasmcmd.so')


def _bind(path):
    library = _c.PyDLL(path)
    get_api = library.iec_wasm_python_v1
    get_api.argtypes = []
    get_api.restype = _c.POINTER(_API)
    api = get_api().contents
    api.library = library
    return api


def _name(text):
    if not isinstance(text, str) or '\0' in text:
        raise ValueError('expected a string without NUL')
    return str.encode(text, 'utf-8')


def _callbacks(imports):
    funcs = {} if imports is None else dict(imports)
    if not all(callable(f) for f in funcs.values()):
        raise TypeError('imports must map env function names to Python callables')
    names = (_c.c_char_p * len(funcs))(*map(_name, funcs))

    def dispatch(name, params, result, raw):
        args = [_struct.unpack_from('<' + fmt, raw, i * 8)[0] for i, fmt in enumerate(params)]
        value = funcs[name](*args)
        if result:
            return int.from_bytes(_struct.pack('<' + result, value), 'little')
        if value is not None:
            raise TypeError('void callback must return None')
        return 0

    py = _c.pythonapi
    return _Callbacks(_c.cast(py.PyObject_CallFunction, _Ptr),
                      _c.cast(py.PyBytes_FromStringAndSize, _Ptr),
                      _c.cast(py.PyLong_AsUnsignedLongLong, _Ptr),
                      _c.cast(py.Py_DecRef, _Ptr), dispatch, names, len(funcs))


def _error(buf):
    return WasmError(buf.value.decode('utf-8', 'replace') or 'WAMR operation failed')


class _Exports:
    def __init__(self, instance):
        self._instance = instance

    def __getitem__(self, name):
        return _partial(self._instance.call, name)

    def __getattr__(self, name):
        if name.startswith('_'):
            raise AttributeError(name)
        return self[name]


class Instance:
    """Reusable instance; access its exported `memory` through read/write."""

    def __init__(self, data, *, imports=None):
        global _api
        if hasattr(self, '_id'):
            raise WasmError('already initialized')
        if _api is None:
            _api = _bind(_library_path())
        self._api = _api
        self._cb = _callbacks(imports)
        with memoryview(data) as view:
            if not 8 <= view.nbytes <= _MAX_FILE:
                raise WasmError('expected a wasm32 core module up to 64 MiB')
            raw = data if type(data) is bytes else view.tobytes()
        err = _c.create_string_buffer(512)
        token = self._api.create(raw, len(raw), self._cb, err)
        if not token:
            raise _error(err)
        self._id = token
        self._finalize = _weakref.finalize(self, self._api.drop, token)

    @property
    def exports(self):
        return _Exports(self)

    def call(self, name, *args):
        """Return None, one number, or a tuple for multiple results."""
        key, sig, err = _name(name), _Signature(), _c.create_string_buffer(512)
        invoke = self._api.invoke
        if not invoke(self._id, key, sig, None, self._cb, err):
            raise _error(err)
        if len(args) != len(sig.params):
            raise TypeError(f'{name} expects {len(sig.params)} arguments, got {len(args)}')
        cells = (_U32 * (2 * _MAX_VALUES))()
        _struct.pack_into('<' + sig.params.decode(), cells, 0, *args)
        if not invoke(self._id, key, sig, cells, self._cb, err):
            raise _error(err)
        values = _struct.unpack_from('<' + sig.results.decode(), cells)
        return values if len(values) > 1 else (values[0] if values else None)

    @property
    def memory_size(self):
        """Current size of the exported memory, in bytes."""
        size = self._api.memory(self._id, 0, 0, None, 0)
        if size < 0:
            raise WasmError('instance closed or no exported memory named memory')
        return size

    def _bounds(self, offset, length):
        if type(offset) is not int or type(length) is not int:
            raise TypeError('offset and length must be integers')
        if offset < 0 or length < 0 or offset + length > min(self.memory_size, _MAX_MEMORY):
            raise IndexError('memory access out of bounds')

    def read(self, offset, length):
        """Copy a byte range out of guest memory."""
        self._bounds(offset, length)
        buf = _c.create_string_buffer(length)
        if self._api.memory(self._id, offset, length, buf, 0) < 0:
            raise WasmError('memory unavailable')
        return buf.raw

    def write(self, offset, data):
        """Copy a bytes-like object to guest memory at offset."""
        with memoryview(data) as view:
            self._bounds(offset, view.nbytes)
            raw = data if type(data) is bytes else view.tobytes()
        if self._api.memory(self._id, offset, len(raw), raw, 1) < 0:
            raise WasmError('memory unavailable')

    def close(self):
        if not self._api.drop(self._id):
            raise WasmError('cannot close a running instance')
        self._finalize.detach()
        self._cb = None

    def __enter__(self):
        if not self._finalize.alive:
            raise WasmError('instance closed')
        return self

    def __exit__(self, *exc):
        self.close()


def loads(data, *, imports=None):
    """Instantiate a bytes-like wasm32 core module, not a WASI program."""
    return Instance(data, imports=imports)


def load(path, *, imports=None):
    """Read a .wasm file and create one reusable instance."""
    with open(_os.fspath(path), 'rb') as stream:
        return loads(stream.read(_MAX_FILE + 1), imports=imports)
