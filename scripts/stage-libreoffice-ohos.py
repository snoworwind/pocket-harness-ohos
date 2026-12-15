#!/usr/bin/env python3
"""Separate LibreOffice's HAP libraries from its extracted runtime data."""

import argparse
import filecmp
import os
from pathlib import Path, PurePosixPath
import re
import shutil


DESKTOP_LAUNCH_FILES = {
    "gdbtrace", "gengal", "intro-highres.png", "intro.png",
    "soffice", "uno", "unoinfo", "unopkg",
}


def is_desktop_resource(path):
    if path.parent == PurePosixPath("program"):
        return (
            path.name in DESKTOP_LAUNCH_FILES
            or path.name.startswith("pagein-")
            or path.name.endswith("-gdb.py")
        )
    if path.parts[:2] == ("share", "xdg"):
        return path.suffix == ".desktop"
    if path == PurePosixPath("share/glade/libreoffice-catalog.xml"):
        return True
    if path.parent == PurePosixPath("share/config"):
        # Keep the default light and dark Colibre variants used by VCL.
        return (
            path.match("images_*.zip")
            and not path.match("images_colibre*.zip")
        )
    return False


def elf_header(path):
    with path.open("rb") as file:
        return file.read(20)


def sanitize_host_metadata(runtime_dir):
    """Scrub build-host usernames and home paths from LibreOffice text configs."""
    candidates = [
        runtime_dir / "program" / "versionrc",
        runtime_dir / "share" / "registry" / "main.xcd",
    ]
    home_names = set()
    for val in (os.environ.get("USER"), os.environ.get("LOGNAME"), Path.home().name):
        if val and len(val) >= 3 and val.lower() not in {"root", "builder", "user", "runner"}:
            home_names.add(val)
    for target in candidates:
        if not target.is_file():
            continue
        text = target.read_text(encoding="utf-8", errors="surrogateescape")
        updated = re.sub(r"/(?:home|Users)/(?!builder\b)[A-Za-z0-9._-]+", "/build/home", text)
        for name in sorted(home_names, key=len, reverse=True):
            updated = re.sub(
                r"(?<![A-Za-z0-9_])" + re.escape(name) + r"(?![A-Za-z0-9_])",
                "builder",
                updated,
            )
        if updated != text:
            target.write_text(updated, encoding="utf-8", errors="surrogateescape")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("instdir", "worker", "runtime", "libraries"):
        parser.add_argument(name, type=Path)
    parser.add_argument("--fonts-dir", type=Path, default=None,
                        help="optional directory of bundled truetype/opentype fonts to stage into share/fonts/truetype")
    args = parser.parse_args()
    program = args.instdir / "program"
    share = args.instdir / "share"

    required = (program / name for name in (
        "libsofficeapp.so", "bootstraprc", "fundamentalrc", "lounorc", "sofficerc",
        "unorc", "types.rdb", "services.rdb",
    ))
    if not all(path.is_file() for path in required) or not (share / "registry").is_dir():
        parser.error("expected a complete unmerged headless LibreOffice instdir")
    if args.runtime.exists():
        parser.error("expected a new LibreOffice runtime staging directory")

    libraries = {"libdshoffice.so": args.worker}
    resources = []
    install_root = args.instdir.resolve()
    for directory in (program, share):
        if directory.is_symlink():
            parser.error(f"expected an installation directory: {directory}")
        for path in sorted(directory.rglob("*")):
            if path.is_symlink() and install_root not in path.resolve().parents:
                parser.error(f"LibreOffice installation link escapes its root: {path}")
            if not path.is_file():
                continue
            if re.fullmatch(r"lib[A-Za-z0-9+_.-]+\.so(?:\.[0-9]+)*", path.name):
                if path.name in libraries or path.parent != program:
                    parser.error(f"unexpected shared library location: {path}")
                libraries[path.name] = path
            elif (
                not is_desktop_resource(PurePosixPath(path.relative_to(args.instdir).as_posix()))
                and not elf_header(path).startswith(b"\x7fELF")
            ):
                resources.append(path)
    for name in ("LICENSE", "LICENSE.html", "NOTICE", "NOTICE.html"):
        notice = args.instdir / name
        if notice.is_file():
            resources.append(notice)

    if "libsofficeapp.so" not in libraries:
        parser.error("LibreOffice must provide a real libsofficeapp.so shared object")
    for name, path in libraries.items():
        header = elf_header(path)
        if header[:6] != b"\x7fELF\x02\x01" or header[16:20] != b"\x03\x00\xb7\x00":
            parser.error(f"expected an AArch64 ELF shared object: {path}")
        destination = args.libraries / name
        if name != "libdshoffice.so" and destination.exists() and not filecmp.cmp(path, destination, shallow=False):
            parser.error(f"LibreOffice library conflicts with an existing HAP library: {destination}")

    configs = {}
    for name, key in (("fundamentalrc", "LO_LIB_DIR"), ("unorc", "URE_INTERNAL_LIB_DIR")):
        config = (program / name).read_text(encoding="utf-8")
        config, count = re.subn(rf"^{key}=.*$", f"{key}=$POCKET_HARNESS_LO_LIBRARY_URL",
                                config, flags=re.MULTILINE)
        if count != 1:
            parser.error(f"expected one {key} in LibreOffice {name}")
        configs[name] = config.encode("utf-8")

    args.libraries.mkdir(parents=True, exist_ok=True)
    for name, path in libraries.items():
        shutil.copy2(path, args.libraries / name)
    for path in resources:
        destination = args.runtime / path.relative_to(args.instdir)
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, destination)
    for name, config in configs.items():
        (args.runtime / "program" / name).write_bytes(config)
    sanitize_host_metadata(args.runtime)
    font_count = 0
    fonts_dest = args.runtime / "share" / "fonts" / "truetype"
    if args.fonts_dir is not None:
        if not args.fonts_dir.is_dir():
            parser.error(f"expected a fonts directory: {args.fonts_dir}")
        fonts_dest.mkdir(parents=True, exist_ok=True)
        for path in sorted(args.fonts_dir.iterdir()):
            if not path.is_file():
                continue
            if path.suffix.lower() in {".ttf", ".otf", ".ttc"} or path.name.upper().startswith(("LICENSE", "COPYING", "OFL")):
                shutil.copy2(path, fonts_dest / path.name)
                if path.suffix.lower() in {".ttf", ".otf", ".ttc"}:
                    font_count += 1
    opensymbol = args.instdir.parent / "extras" / "source" / "truetype" / "symbol" / "opens___.ttf"
    if opensymbol.is_file() and not (fonts_dest / "opens___.ttf").exists():
        fonts_dest.mkdir(parents=True, exist_ok=True)
        shutil.copy2(opensymbol, fonts_dest / "opens___.ttf")
        font_count += 1
    print(f"Staged LibreOffice with {len(libraries)} libraries, {len(resources)} resource files, and {font_count} font files.")


if __name__ == "__main__":
    main()
