"""Run with the bundled Python 3.12, without network access or pip."""

import sys
from importlib.metadata import version

import ahocorasick
import brotli
import lz4.block
import lz4.frame
import lz4.stream
import msgspec
import regex
import xxhash


def main():
    for name in ("ahocorasick", "_brotli", "lz4._version", "lz4.block._block",
                 "lz4.frame._frame", "lz4.stream._stream", "msgspec._core",
                 "regex._regex", "xxhash._xxhash"):
        assert name in sys.builtin_module_names, name

    assert regex.findall(r"\p{Han}+", "鸿蒙 OS 6") == ["鸿蒙"]
    index = ahocorasick.Automaton()
    for word in ("鸿蒙", "蒙"):
        index.add_word(word, word)
    index.make_automaton()
    assert sorted(index.iter("鸿蒙")) == [(1, "蒙"), (1, "鸿蒙")]

    value = {"中文": [1, 2, 3]}
    for codec in (msgspec.json, msgspec.msgpack):
        assert codec.decode(codec.encode(value), type=dict[str, list[int]]) == value

    data = b"\0" + msgspec.json.encode(value) * 100
    for codec in (brotli, lz4.block, lz4.frame):
        assert codec.decompress(codec.compress(data)) == data
    assert xxhash.xxh64(b"").hexdigest() == "ef46db3751d8e999"
    assert xxhash.xxh3_64(b"").hexdigest() == "2d06800538d394c2"

    for package in ("regex", "pyahocorasick", "msgspec", "xxhash", "brotli", "lz4"):
        print(package, version(package), "OK")


def check_runtime_imports():
    import ensurepip
    import json
    from lxml import etree
    import numpy.testing as npt
    import matplotlib.pylab as mpl_pylab
    import pylab
    from lib2to3.refactor import RefactoringTool
    from wheel.util import urlsafe_b64decode, urlsafe_b64encode

    for value in (b"", b"a", b"ab", b"abc", b"\xfb\xff"):
        encoded = urlsafe_b64encode(value)
        assert b"=" not in encoded and urlsafe_b64decode(encoded) == value

    assert ensurepip.version() == version("pip")
    assert json.loads(msgspec.json.encode({"n": 4})) == {"n": 4}
    assert etree.HTML("<p>hello</p>").xpath("string(//p)") == "hello"
    sheet = etree.XML(b'<xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform">'
                      b'<xsl:template match="/"><ok/></xsl:template></xsl:stylesheet>')
    assert etree.XSLT(sheet)(etree.XML(b"<root/>")).getroot().tag == "ok"
    npt.assert_array_equal(mpl_pylab.arange(3), [0, 1, 2])
    npt.assert_allclose(pylab.sqrt([4, 9]), [2, 3])
    tool = RefactoringTool(["lib2to3.fixes.fix_print"])
    assert str(tool.refactor_string("print 42\n", "example.py")) == "print(42)\n"


def check_extended_modules():
    import io

    for name in ("_cffi_backend", "jiter", "pydantic_core._pydantic_core",
                 "cryptography.hazmat.bindings._rust",
                 "ormsgpack.ormsgpack", "msgpack._cmsgpack", "tiktoken._tiktoken",
                 "psutil._psutil_linux", "greenlet._greenlet", "zstandard.backend_c",
                 "rapidfuzz.fuzz_cpp", "yaml._yaml", "numpy._core._multiarray_umath",
                 "matplotlib.backends._backend_agg", "contourpy._contourpy", "kiwisolver._cext"):
        assert name in sys.builtin_module_names, name

    import cffi
    import greenlet
    import jiter
    import msgpack
    import ormsgpack
    import psutil
    import tiktoken
    import yaml
    import zstandard
    from cryptography.fernet import Fernet
    from pydantic_core import SchemaValidator
    from rapidfuzz import fuzz

    assert SchemaValidator({"type": "int"}).validate_json(b'"42"') == 42
    assert jiter.from_json(msgspec.json.encode({"n": 4})) == {"n": 4}
    assert msgpack.unpackb(ormsgpack.packb(["中文", 42])) == ["中文", 42]
    assert ormsgpack.unpackb(msgpack.packb({"ok": True})) == {"ok": True}
    ffi = cffi.FFI()
    assert ffi.new("int *", 42)[0] == 42
    box = Fernet(Fernet.generate_key())
    assert box.decrypt(box.encrypt(b"hello")) == b"hello"
    assert greenlet.greenlet(lambda: 42).switch() == 42
    assert psutil.Process().memory_info().rss > 0
    assert fuzz.ratio("鸿蒙", "鸿蒙") == 100
    assert yaml.load("a: 42", Loader=yaml.CSafeLoader) == {"a": 42}
    data = zstandard.ZstdCompressor().compress(b"test")
    assert zstandard.ZstdDecompressor().decompress(data) == b"test"
    ranks = {bytes([i]): i for i in range(256)}
    enc = tiktoken.Encoding("offline", pat_str=r".", mergeable_ranks=ranks, special_tokens={})
    assert enc.decode(enc.encode("鸿蒙")) == "鸿蒙"
    assert "cl100k_base" in tiktoken.list_encoding_names()

    import numpy as np
    import matplotlib.pyplot as plt

    assert np.allclose(np.linalg.solve([[2, 0], [0, 4]], [2, 8]), [1, 2])
    assert np.fft.fft([1, 0]).tolist() == [1, 1]
    assert np.random.default_rng(1).integers(3, 4) == 3
    fig, ax = plt.subplots()
    ax.contour([[1, 2], [3, 4]])
    buf = io.BytesIO()
    fig.savefig(buf, format="png")
    plt.close(fig)
    assert buf.getvalue().startswith(b"\x89PNG")
    print("Native Python libraries OK")


def check_network_extensions():
    import asyncio
    import importlib
    import tempfile
    from pathlib import Path

    import aiohttp
    from aiohttp import web
    import bcrypt
    from frozenlist import FrozenList
    import httptools
    from markupsafe import escape
    from multidict import CIMultiDict
    from nacl.signing import SigningKey
    from propcache import cached_property
    from watchfiles import Change, watch
    from websockets.speedups import apply_mask
    import wrapt
    from yarl import URL

    for name in ("aiohttp._http_parser", "aiohttp._http_writer", "aiohttp._websocket.mask",
                 "aiohttp._websocket.reader_c", "multidict._multidict", "yarl._quoting_c",
                 "frozenlist._frozenlist", "propcache._helpers_c", "bcrypt._bcrypt",
                 "nacl._sodium", "watchfiles._rust_notify", "httptools.parser.parser",
                 "httptools.parser.url_parser", "websockets.speedups", "markupsafe._speedups",
                 "wrapt._wrappers"):
        assert name in sys.builtin_module_names, name
        importlib.import_module(name)

    class Counter:
        @cached_property
        def token(self):
            return object()

    counter = Counter()
    assert counter.token is counter.token
    frozen = FrozenList(["ok"])
    frozen.freeze()
    assert frozen.frozen
    assert CIMultiDict([("A", "b"), ("a", "c")]).getall("A") == ["b", "c"]
    assert URL("https://example.org/中文").raw_path == "/%E4%B8%AD%E6%96%87"
    assert escape("<p>") == "&lt;p&gt;"
    assert str(wrapt.ObjectProxy("abc")) == "abc"
    assert apply_mask(b"test", b"test") == bytes(4)
    digest = bcrypt.hashpw(b"example", bcrypt.gensalt(rounds=4))
    assert bcrypt.checkpw(b"example", digest) and not bcrypt.checkpw(b"other", digest)
    signing_key = SigningKey.generate()
    assert signing_key.verify_key.verify(signing_key.sign(b"data")) == b"data"

    class Request:
        def on_url(self, url):
            self.path = url

    request = Request()
    httptools.HttpRequestParser(request).feed_data(b"GET /ok HTTP/1.1\r\nHost: localhost\r\n\r\n")
    assert httptools.parse_url(request.path).path == b"/ok"

    async def loopback():
        async def echo(request):
            return web.json_response(await request.json())

        app = web.Application()
        app.router.add_post("/echo", echo)
        runner = web.AppRunner(app)
        await runner.setup()
        try:
            await web.TCPSite(runner, "127.0.0.1", 0).start()
            url = f"http://127.0.0.1:{runner.addresses[0][1]}/echo"
            async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=10)) as session:
                async with session.post(url, json={"hello": "鸿蒙"}) as response:
                    assert await response.json() == {"hello": "鸿蒙"}
        finally:
            await runner.cleanup()

    asyncio.run(loopback())
    with tempfile.TemporaryDirectory() as folder:
        events = watch(folder, force_polling=True, poll_delay_ms=50, rust_timeout=500,
                       yield_on_timeout=True, debounce=100, step=25)
        try:
            next(events)  # Start the watcher before creating the file.
            path = Path(folder) / "sample.txt"
            path.write_text("ok")
            assert any(any(kind == Change.added and Path(f).name == path.name
                           for kind, f in next(events)) for _ in range(5))
        finally:
            events.close()
    print("Network, authentication and file watching OK")


def check_document_codecs():
    from io import BytesIO
    from PIL import Image, features
    from pypdf import PdfReader, PdfWriter

    pdf = BytesIO()
    writer = PdfWriter()
    writer.add_blank_page(width=144, height=72)
    writer.add_metadata({"/Title": "鸿蒙"})
    writer.write(pdf)
    pdf.seek(0)
    reader = PdfReader(pdf)
    assert len(reader.pages) == 1 and reader.pages[0].mediabox.width == 144
    assert reader.metadata.title == "鸿蒙"

    jpeg = BytesIO()
    Image.new("RGB", (16, 8), "red").save(jpeg, format="JPEG")
    jpeg.seek(0)
    with Image.open(jpeg) as decoded:
        assert decoded.size == (16, 8) and decoded.getpixel((0, 0))[0] > 240
    assert features.check_feature("libjpeg_turbo")
    print("pypdf", version("pypdf"), "libjpeg-turbo", features.version_feature("libjpeg_turbo"), "OK")


def check_pandas():
    import io
    import pandas as pd

    frame = pd.read_csv(io.StringIO("group,value\na,1\nb,3\na,2\n"))
    assert frame.groupby("group")["value"].sum().to_dict() == {"a": 3, "b": 3}
    assert frame["value"].rolling(2).sum().iloc[-1] == 5
    assert pd.to_datetime("2026-12-19").year == 2026
    stream = io.BytesIO()
    frame.to_excel(stream, engine="openpyxl", index=False)
    stream.seek(0)
    assert pd.read_excel(stream).equals(frame)
    print("pandas", pd.__version__, "OK")


if __name__ == "__main__":
    main()
    check_runtime_imports()
    check_extended_modules()
    check_network_extensions()
    check_document_codecs()
    check_pandas()
