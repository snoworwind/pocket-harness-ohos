"""Versioned ARM64 outputs, including the separately staged LibreOffice distribution."""

import hashlib
import json
import os
from pathlib import Path
import re
import subprocess

CATALOG = "scripts/ci/native.json"
LIB_NAME = re.compile(r"lib[A-Za-z0-9_.+-]+\.so(?:\.[0-9]+)*")
HAR_LIBS = {"libc++_shared.so", "libdsh_terminal.so", "libiec_server.so", "libncploader.so"}
# The original v0.2.3.5 native ZIP predates inventory comments. Its group
# of 225 Office names stays valid across byte-identical reuses.
LEGACY_OFFICE = "70f6eeea584c7167151336924fe7110aafdad5d4fbaa3561bcee2bc866b92ae6"
OFFICE_PREFIX = b"pocket-harness-office-v1\n"


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def catalog(raw):
    def unique(pairs):
        require(len(pairs) == len(dict(pairs)), "Duplicate native component")
        return dict(pairs)

    groups = json.loads(raw, object_pairs_hook=unique)
    require(isinstance(groups, dict) and groups, "Expected ARM64 output groups")
    owners = {}
    for component, names in groups.items():
        require(re.fullmatch(r"[a-z][a-z0-9_]*", component) and component != "office"
                and isinstance(names, list) and names, f"Invalid native component: {component}")
        for name in names:
            require(isinstance(name, str) and LIB_NAME.fullmatch(name) and name not in owners,
                    f"Invalid or duplicate native output: {name}")
            owners[name] = component
    require(HAR_LIBS | {"libarchive.so.13"} <= owners.keys(), "Missing required HAR or libarchive output")
    return owners


def classify(previous, current, rebuilt, old_commands=None, commands=None):
    """A rename always has both a removal and a mandatory new build."""
    added = current.keys() - previous.keys()
    removed = previous.keys() - current.keys()
    common = previous.keys() & current.keys()
    renamed = {}
    for cmd, old in (old_commands or {}).items():
        new = (commands or {}).get(cmd)
        if old in removed and new in added:
            renamed.setdefault(old, set()).add(new)
    # Unambiguous one-for-one replacement within one build component.
    claimed = set().union(*renamed.values())
    for owner in set(current.values()) & set(previous.values()):
        src = [n for n in removed if previous[n] == owner]
        dst = [n for n in added if current[n] == owner]
        if len(src) == len(dst) == 1 and src[0] not in renamed and dst[0] not in claimed:
            renamed[src[0]] = {dst[0]}
    # Splits and merges stay visible as additions and removals only.
    pairs = {old: new for old, names in sorted(renamed.items()) if len(names) == 1
             for new in names if sum(new in targets for targets in renamed.values()) == 1}
    return {"added": sorted(added), "removed": sorted(removed),
            "renamed": pairs,
            "modified": sorted(common & rebuilt), "unchanged": sorted(common - rebuilt)}


def exact(names, expected, label):
    require(names == expected, f"{label}: missing {sorted(expected - names)}, unexpected {sorted(names - expected)}")


def office_digest(names):
    return hashlib.sha256(json.dumps(sorted(names), separators=(",", ":")).encode()).hexdigest()


def office_group(z, fixed):
    """Never assign an arbitrary extra library to Office."""
    fixed = set(fixed)
    if z.comment:
        require(z.comment.startswith(OFFICE_PREFIX), "Unknown native ZIP inventory")
        files = json.loads(z.comment[len(OFFICE_PREFIX):])
        require(isinstance(files, list) and all(isinstance(n, str) and LIB_NAME.fullmatch(n) for n in files)
                and files == sorted(set(files)), "Invalid LibreOffice inventory")
        names = set(files)
    else:
        names = set(z.namelist()) - fixed
        require(office_digest(names) == LEGACY_OFFICE, "Unrecognized legacy LibreOffice library set")
    require(not names & fixed and {"libdshoffice.so", "libsofficeapp.so", "libpdfiumlo.so"} <= names,
            "Invalid or overlapping LibreOffice outputs")
    exact(set(z.namelist()), fixed | names, "Native ZIP inventory")
    return names


def office_from_build():
    # Mirror the input tree of stage-libreoffice-ohos.py, independent of entry/libs.
    lo = Path(os.environ.get("LO_WORK", "/build/libreoffice"))
    program = Path(os.environ.get("OFFICE_NATIVE_INSDIR", lo / "src/core/instdir")) / "program"
    require(program.is_dir(), "Missing LibreOffice installation")
    return {"libdshoffice.so"} | {p.name for p in program.iterdir() if p.is_file() and LIB_NAME.fullmatch(p.name)}


def write_office_group(z, names):
    comment = b"" if office_digest(names) == LEGACY_OFFICE else OFFICE_PREFIX + json.dumps(sorted(names)).encode()
    require(len(comment) <= 65535, "LibreOffice inventory exceeds ZIP comment limit")
    z.comment = comment


# System providers used by the published OHOS ARM64 runtime. A new external
# provider must be checked against the minimum supported SDK before adding it.
SYSTEM_LIBS = {"libace_napi.z.so", "libc.so", "libhilog_ndk.z.so", "librawfile.z.so", "libz.so"}


def launchers(commands):
    entries = {}
    for cmd in commands:
        name = cmd["name"]
        require(isinstance(name, str) and re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.+-]*", name)
                and name not in entries, f"Invalid or duplicate launcher: {name}")
        require(isinstance(cmd["library"], str) and LIB_NAME.fullmatch(cmd["library"])
                and isinstance(cmd.get("entry"), str) and re.fullmatch(r"[A-Za-z_]\w*", cmd["entry"], re.ASCII)
                and type(cmd.get("arity", 2)) is int and cmd.get("arity", 2) in (2, 3)
                and cmd.get("elfStub", False) is False, f"Invalid launcher fields: {name}")
        if cmd["entry"] == "iec_bash_main":
            require(cmd.get("arity") == 3, f"Missing envp argument for {name}")
        entries[name] = (cmd["library"], cmd["entry"], cmd.get("arity", 2))
    return entries


def check_dynamic(name, output, shipped, required):
    needed = set(re.findall(r"\(NEEDED\).*?\[([^\]]+)\]", output))
    missing = needed - shipped - SYSTEM_LIBS
    require(not missing, f"{name} needs missing or unapproved libraries: {sorted(missing)}")
    if required:
        # Ignore undefined imports, hidden/local functions, data symbols and
        # non-default symbol versions. dlsym uses the default export.
        exports = set(re.findall(
            r"^\s*\d+:\s+\S+\s+\d+\s+(?:FUNC|IFUNC)\s+(?:GLOBAL|WEAK)\s+"
            r"(?:DEFAULT|PROTECTED)\s+(?:\d+|ABS)\s+(\w+)(?:@@\S+)?[ \t]*$", output, re.M))
        require(required <= exports, f"{name} missing exported functions: {sorted(required - exports)}")


def check_elf(name, data, path, shipped, required):
    # Inspect packaged ELF metadata only. Never run a packaged binary or ldd.
    require(len(data) >= 64 and data[:6] == b"\x7fELF\x02\x01" and data[16:20] == b"\x03\x00\xb7\x00",
            f"Invalid AArch64 shared object: {name}")
    path.write_bytes(data)
    flags = ["--dyn-syms"] if required else []
    output = subprocess.check_output(["readelf", "-Wd", *flags, path], text=True,
                                     errors="replace", env={**os.environ, "LC_ALL": "C"})
    require("(NULL)" in output, f"Missing ELF dynamic section: {name}")
    check_dynamic(name, output, shipped, required)


if __name__ == "__main__":
    owners = catalog(Path(__file__).with_name("native.json").read_bytes())
    print(" ".join(sorted(owners.keys() - HAR_LIBS)))
