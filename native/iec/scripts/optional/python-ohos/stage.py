"""Stage runtime Python files only. Native code is linked into libpython.so."""
from pathlib import Path
import shutil
from email.parser import BytesParser

site = Path("site")
for package, folder in {
    "cffi": "src/cffi", "cryptography": "src/cryptography",
    "pydantic_core": "python/pydantic_core", "jiter": None,
    "orjson": "pysrc/orjson", "ormsgpack": "python/ormsgpack",
    "msgpack": "msgpack", "tiktoken": "tiktoken", "psutil": "psutil",
    "greenlet": "src/greenlet", "zstandard": "zstandard", "pyyaml": "lib/yaml",
    "rapidfuzz": "src/rapidfuzz", "contourpy": "lib/contourpy",
    "kiwisolver": "py/kiwisolver", "numpy": None, "matplotlib": None, "pandas": None,
    "aiohttp": "aiohttp", "multidict": "multidict", "frozenlist": "frozenlist",
    "yarl": "yarl", "propcache": "src/propcache", "httptools": "httptools",
    "websockets": "src/websockets", "markupsafe": "src/markupsafe", "wrapt": "src/wrapt",
    "pynacl": "src/nacl", "bcrypt": "src/bcrypt", "watchfiles": "watchfiles",
}.items():
    root = Path(package)
    meta = (root / "PKG-INFO").read_bytes()
    version = BytesParser().parsebytes(meta, headersonly=True)["Version"]
    info = site / f"{package}-{version}.dist-info"
    info.mkdir(parents=True, exist_ok=True)
    (info / "METADATA").write_bytes(meta)
    if folder:
        src = root / folder
        for file in src.rglob("*.py"):
            relative = file.relative_to(src.parent)
            if {"tests", "__pyinstaller", "_pyinstaller"} & set(relative.parts):
                continue
            dest = site / relative
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(file, dest)

shutil.copytree("tiktoken/tiktoken_ext", site / "tiktoken_ext", dirs_exist_ok=True)
for tree in ("np-install", "mpl-install", "pd-install"):
    for file in Path(tree).rglob("*"):
        if not file.is_file():
            continue
        parts = file.parts
        if "dist-packages" not in parts and "site-packages" not in parts:
            continue
        start = next(i for i, item in enumerate(parts) if item in ("site-packages", "dist-packages"))
        rel = Path(*parts[start+1:])
        if {"tests", "test", "__pycache__", "sample_data", "images", "web_backend", "afm", "pdfcorefonts"} & set(rel.parts):
            continue
        if file.suffix != ".py" and "mpl-data" not in rel.parts:
            continue
        if file.suffix == ".ttf" and not file.name.startswith("DejaVu"):
            continue
        target = site / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(file, target)

# numpy.testing imports pd_NA here at runtime, including via matplotlib.pylab.
# Keep this helper from the pinned source without shipping NumPy's test suite.
helper = Path("numpy/_core/tests/_natype.py")
target = site / helper
target.parent.mkdir(parents=True, exist_ok=True)
shutil.copyfile(Path("numpy") / helper, target)

with (site / "matplotlib/mpl-data/matplotlibrc").open("a") as f:
    f.write("\nbackend: Agg\n")

# Meson records the cross compiler's absolute path separately from CFLAGS.
config = site / "numpy/__config__.py"
config.write_text(config.read_text().replace(str(Path.cwd()), "/build/py"))
