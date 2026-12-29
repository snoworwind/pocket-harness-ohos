"""Apply verified JS fixes to disposable, already-pruned runtime trees."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import shutil
import tarfile
import tempfile
import urllib.request

PINS = json.loads(Path(__file__).with_suffix(".json").read_text())
PRIVATE = {
    "glob": ["path-scurry"],
    "minimatch": ["@isaacs/nonrecursive-glob-match", "brace-expansion"],
    "brace-expansion": ["balanced-match"],
}


def install(root, name, old, cache, lock=None):
    pin = PINS[name]
    version = pin["version"]
    dest = root / "node_modules" / name
    if old:
        meta = json.loads((dest / "package.json").read_text())
        if (meta["name"], meta["version"]) != (name, old):
            raise ValueError(f"review security pins for {dest}: {meta.get('version')}")
    filename = f"{name.split('/')[-1]}-{version}.tgz"
    url = f"https://registry.npmjs.org/{name}/-/{filename}"
    path = cache / f"{name.replace('/', '_')}-{version}.tgz"
    if not path.exists():
        data = urllib.request.urlopen(url, timeout=90).read()
        if hashlib.sha512(data).hexdigest() != pin["sha512"]:
            raise ValueError(url)
        path.write_bytes(data)
    if hashlib.sha512(path.read_bytes()).hexdigest() != pin["sha512"]:
        raise ValueError(f"SHA512 mismatch: {path}")
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
        with tarfile.open(path, "r:gz") as archive:
            for member in archive:
                if member.isdir():
                    continue
                rel = Path(member.name).relative_to("package")
                if not member.isfile() or ".." in rel.parts or rel.suffix in (".node", ".so", ".exe", ".dll", ".dylib"):
                    raise ValueError(member.name)
                if rel.suffix in (".map", ".ts", ".mts", ".cts"):
                    continue
                target = tmp / rel
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(archive.extractfile(member).read())
                target.chmod(0o755 if member.mode & 0o111 else 0o644)
        meta = json.loads((Path(tmp) / "package.json").read_text())
        if (meta["name"], meta["version"]) != (name, version):
            raise ValueError(path)
        if old:
            shutil.rmtree(dest)
        Path(tmp).rename(dest)
    if lock is not None:
        key = dest.relative_to(root).as_posix()
        for stale in list(lock):
            if stale.startswith(key + "/node_modules/"):
                del lock[stale]
        lock[key] = {k: meta[k] for k in ("version", "license", "engines", "dependencies",
                     "peerDependencies", "optionalDependencies", "bin") if k in meta}
        lock[key].update(resolved=url, integrity="sha512-" + base64.b64encode(
            bytes.fromhex(pin["sha512"])).decode())
    for child in PRIVATE.get(name, []):
        install(dest, child, None, cache)


def edit(path, *changes):
    source = path.read_text()
    for old, new in changes:
        if source.count(old) != 1:
            raise ValueError(f"Review tar API change in {path}: {old}")
        source = source.replace(old, new)
    path.write_text(source)


def adapt_tar(root, npm):
    # tar 8 uses Web streams and asynchronous iteration. Preserve the callers'
    # filters, link exclusions, integrity checking and error propagation.
    modules = root / "node_modules"
    edit(modules / "node-gyp/lib/install.js",
         ("tar.extract({\n                strip:", "async input => tar.extract({ input,\n                strip:"))
    if not npm:
        return
    edit(root / "lib/utils/tar.js",
         ("const stream = tar.t({", "await tar.t({ input: tarball,"),
         ("  stream.end(tarball)", ""))
    stage = root / "lib/commands/stage/download.js"
    source = stage.read_text()
    edit(stage, (source[source.index("    const stream = tar.t("):source.index("    if (!manifestJson)")],
                 """    await tar.t({ input: tarballData, async onEntry (entry) {
      if (entry.path === 'package/package.json') {
        manifestJson = JSON.parse(await entry.text())
      }
    } })
"""))
    edit(modules / "pacote/lib/dir.js",
         ("tar.c(tarCreateOptions(this.package), files)",
          "require('node:stream').Readable.fromWeb(tar.c(tarCreateOptions(this.package), files))"))
    fetcher = modules / "pacote/lib/fetcher.js"
    source = fetcher.read_text()
    edit(fetcher, (source[source.index("  #extract (dest, tarball)"):source.index("  // always ensure that entries")],
                   """  async #extract (dest, tarball) {
    await tar.x({ ...this.#tarxOptions({ cwd: dest }), input: tarball })
    return {
      resolved: this.resolved,
      integrity: this.integrity && String(this.integrity),
      from: this.from,
    }
  }

"""))
    edit(modules / "libnpmdiff/lib/tarball.js",
         ("tar.c(tarCreateOptions(manifest), files).concat()",
          "require('node:stream/consumers').buffer(tar.c(tarCreateOptions(manifest), files))"))
    diff = modules / "libnpmdiff/lib/untar.js"
    source = diff.read_text()
    edit(diff, ("const untar = (", "const untar = async ("), ("    untar({", "    await untar({"),
         ("tar.list({\n    filter: (path, entry) => {",
          "await tar.list({ input: item,\n    onEntry: async entry => {\n      const { path } = entry"),
         ("entry.concat()", "Buffer.from(await entry.arrayBuffer())"),
         (source[source.index("    .on('error'"):source.index("    .end(item)") + len("    .end(item)")], ""))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("kind", choices=["engine", "npm"])
    parser.add_argument("root", type=Path)
    parser.add_argument("cache", type=Path)
    args = parser.parse_args()
    root, cache = args.root, args.cache
    cache.mkdir(parents=True, exist_ok=True)
    npm = args.kind == "npm"
    if not npm:
        path = root / "package-lock.json"
        lock = json.loads(path.read_text()) if path.exists() else {"packages": {}}
        for component in ("client", "server", "core"):
            install(root, "@modelcontextprotocol/" + component, "2.2.0", cache, lock["packages"])
        install(root, "tar", "7.5.24", cache, lock["packages"])
        kit = root / "node_modules/@deepseek-ai/libreoffice-kit"
        install(kit, "fflate", "0.8.2", cache)
        if path.exists():
            path.write_text(json.dumps(lock, indent=2, ensure_ascii=False) + "\n")
        root = root / "node_modules/pnpm/dist"
        install(root, "cross-spawn", "7.1.2", cache)
        install(root, "semver", "7.8.6", cache)
    install(root, "glob", "13.0.6" if npm else "10.5.0", cache)
    install(root, "minimatch", "10.2.5" if npm else "9.0.9", cache)
    install(root, "tar", "7.5.22" if npm else "7.5.24", cache)
    adapt_tar(root, npm)


if __name__ == "__main__":
    main()
