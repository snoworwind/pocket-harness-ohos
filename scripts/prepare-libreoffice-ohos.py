#!/usr/bin/env python3
"""Prepare pinned LibreOffice sources for the OHOS ARM64 DeepSeek worker."""

import argparse
from pathlib import Path
import subprocess


CORE_REVISION = "4f8889f928840ed79f608083640e178becc96292"
AIRWORD_REVISION = "3c4c0a9a2b79879704d6f7ba1b40c3b05ad6a93c"
KIT_REVISION = "103dba4b8ac104f1fed096b6adc534057419f56a"
ARM64_BRIDGE = "bridges/source/cpp_uno/gcc3_linux_aarch64"
CPP_TO_UNO = f"{ARM64_BRIDGE}/cpp2uno.cxx"
ASSEMBLY = f"{ARM64_BRIDGE}/vtablesnippets.s"
VTABLE_FACTORY = "bridges/source/cpp_uno/shared/vtablefactory.cxx"
PMR_SOURCES = (
    "include/o3tl/lru_map.hxx",
    "include/vcl/dropcache.hxx",
    "include/vcl/glyphitemcache.hxx",
    "sc/source/ui/view/spellcheckcontext.cxx",
    "vcl/inc/TextLayoutCache.hxx",
    "vcl/inc/svcache.hxx",
    "vcl/source/app/svcache.cxx",
    "vcl/source/app/svdata.cxx",
    "vcl/source/outdev/textline.cxx",
    "vcl/source/text/TextLayoutCache.cxx",
    "vcl/unx/generic/font/fontconfig.cxx",
    "vcl/unx/generic/gdi/cairotextrender.cxx",
)


def pmr_fallback_sources(core):
    # The bundled SDK library lacks PMR symbols despite the newer headers.
    condition = b"#if defined __cpp_lib_memory_resource\n"
    sources = {}
    for name in PMR_SOURCES:
        path = core / name
        contents = path.read_bytes()
        if condition not in contents:
            raise ValueError(f"missing expected PMR condition in {path}")
        sources[path] = contents.replace(
            condition, b"#if defined __cpp_lib_memory_resource && !defined(__OHOS__)\n"
        )
    return sources


def split_install_sources(core):
    # HAP native libraries and extracted UNO registries live in separate trees.
    kit = core / "include/LibreOfficeKit/LibreOfficeKitInit.h"
    paths = core / "cppuhelper/source/paths.cxx"
    kit_source = kit.read_text(encoding="utf-8")
    paths_source = paths.read_text(encoding="utf-8")
    load_anchor = "    // allocate large enough buffer\n"
    uno_anchor = "OUString cppu::getUnoIniUri() {\n"
    if kit_source.count(load_anchor) != 1 or paths_source.count(uno_anchor) != 1:
        raise ValueError("LibreOffice library and UNO resource lookup sites do not match")
    return {
        kit: kit_source.replace(load_anchor, """\
#if defined(__OHOS__)
    if (setenv("POCKET_HARNESS_LO_PROGRAM_DIR", install_path, 1) != 0)
        return NULL;

    dlhandle = lok_loadlib(SOFFICEAPP_LIB);
    if (!dlhandle)
    {
        fprintf(stderr, "failed to load %s: %s\\n", SOFFICEAPP_LIB, lok_dlerror());
        return NULL;
    }
    *_imp_lib = strdup(SOFFICEAPP_LIB);
    if (!*_imp_lib)
    {
        lok_dlclose(dlhandle);
        return NULL;
    }
    return dlhandle;
#endif

""" + load_anchor),
        paths: paths_source.replace("#include <cassert>", "#include <cassert>\n#include <cstdlib>").replace(
            uno_anchor, uno_anchor + """\
#if defined(__OHOS__)
    if (const char* programDir = std::getenv("POCKET_HARNESS_LO_PROGRAM_DIR"))
    {
        OUString programUrl;
        if (osl::FileBase::getFileURLFromSystemPath(OUString::fromUtf8(programDir), programUrl)
            != osl::FileBase::E_None)
            throw css::uno::DeploymentException("Invalid LibreOffice program directory");
        return programUrl + "/" SAL_CONFIGFILE("uno");
    }
#endif
"""),
    }


def git(tree, *args, **kwargs):
    return subprocess.run(["git", "-C", str(tree), "-c", "core.autocrlf=false", *args],
                          check=True, **kwargs)


def read_patch(tree, path):
    return git(tree, "show", f"HEAD:{path}",
               capture_output=True).stdout.replace(b"\r\n", b"\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("core", type=Path, help="clean checkout of LibreOffice/core")
    parser.add_argument("airword", type=Path, help="checkout of Andy88/Harmony-LibreOffice")
    parser.add_argument("kit", type=Path, help="checkout of deepseek-ai/dsh-libreoffice-kit")
    parser.add_argument("--core-revision", default=CORE_REVISION,
                        help="override the expected LibreOffice commit (tarball checkouts)")
    parser.add_argument("--airword-revision", default=AIRWORD_REVISION,
                        help="override the expected Harmony-LibreOffice commit")
    parser.add_argument("--kit-revision", default=KIT_REVISION,
                        help="override the expected dsh-libreoffice-kit commit")
    parser.add_argument("--extra-patches", type=Path, action="append", default=[],
                        help="additional patch applied after the bundled ones (repeatable)")
    args = parser.parse_args()

    # Tarball checkouts have no git metadata; the caller is responsible for the
    # revision when they pass --core-revision/--kit-revision.
    for tree, revision in ((args.core, args.core_revision),
                           (args.airword, args.airword_revision),
                           (args.kit, args.kit_revision)):
        if not (tree / ".git").exists():
            continue
        head = git(tree, "rev-parse", "HEAD", capture_output=True, text=True).stdout.strip()
        if head != revision:
            parser.error(f"{tree} is at {head}; expected {revision}")

    if (args.core / ".git").exists() and git(
            args.core, "status", "--porcelain", "--untracked-files=no",
            capture_output=True).stdout:
        parser.error("use a clean LibreOffice checkout")
    if (args.core / ASSEMBLY).exists():
        parser.error("use a clean LibreOffice checkout")

    static_patch = read_patch(args.airword, "patches/core/0044-bridges-aarch64-static-vtable-snippets.patch")
    static_patch = static_patch.split(b"\n=== ", 1)[0]
    static_patch = static_patch.replace(b"--- a_lib_cpp_uno.mk", b"--- a/bridges/Library_cpp_uno.mk")
    static_patch = static_patch.replace(b"+++ b_lib_cpp_uno.mk", b"+++ b/bridges/Library_cpp_uno.mk")
    office_patches = b"\n".join(read_patch(tree, path) for tree, path in (
        (args.airword, "patches/core/0015-ohos-no-libintl-bindtextdomain.patch"),
        (args.airword, "patches/core/0016-ohos-musl-no-nl-paper.patch"),
        (args.airword, "patches/core/0025-argon2-cross-kernel-name.patch"),
        (args.airword, "patches/core/0026-fontconfig-cross-va-copy.patch"),
        (args.kit, "engine/native/patches/0001-disable-external-updates.patch"),
        (args.kit, "engine/native/patches/0005-disable-optional-curl.patch"),
        (args.kit, "engine/native/patches/0007-guard-crypto-timestamp-curl.patch"),
        (args.kit, "engine/native/patches/0028-synchronous-workbook-calculation.patch"),
    ))
    factory = args.core / VTABLE_FACTORY
    factory_source = factory.read_text(encoding="utf-8")
    allocation = "    // Try non-doublemmaped allocation first:"
    release = "    //if the double-map failed we were allocated on the arena"
    if factory_source.count(allocation) != 1 or factory_source.count(release) != 1:
        parser.error("the upstream vtable allocation sites do not match the pinned source")

    # Rebase the final RW allocation directly onto upstream. The intermediate
    # AirWord diffs contain abandoned executable-memory experiments.
    factory_source = factory_source.replace(allocation, """\
#ifdef __OHOS__
    block.start = mmap(nullptr, block.size, PROT_READ | PROT_WRITE,
                       MAP_PRIVATE | MAP_ANON, -1, 0);
    if (block.start == MAP_FAILED) {
        block.start = block.exec = nullptr;
        return false;
    }
    block.exec = block.start;
    return true;
#endif

""" + allocation)
    factory_source = factory_source.replace(release, """\
#ifdef __OHOS__
    munmap(block.start, block.size);
    return;
#endif

""" + release)

    # The published patch omits the generated table. Keep each entry 12 bytes,
    # with the same [function index][vtable offset / 8] layout as cpp2uno.cxx.
    assembly = """\
    .text
    .p2align 2
    .global __vtableSnippetBase
    .hidden __vtableSnippetBase
__vtableSnippetBase:
    .set function_index, 0
    .rept 512
      .set vtable_offset, 0
      .rept 64
        movz x9, #function_index
        movz x10, #vtable_offset
        b vtableSlotCall
        .set vtable_offset, vtable_offset + 8
      .endr
      .set function_index, function_index + 1
    .endr
    .section .note.GNU-stack,"",%progbits
"""
    source_updates = pmr_fallback_sources(args.core)
    split_sources = split_install_sources(args.core)
    options = (f"--include={CPP_TO_UNO}", "--include=bridges/Library_cpp_uno.mk")
    git(args.core, "apply", "--check", *options, input=static_patch)
    git(args.core, "apply", "--check", input=office_patches)
    git(args.core, "apply", *options, input=static_patch)
    git(args.core, "apply", input=office_patches)
    for patch in args.extra_patches:
        data = patch.read_bytes().replace(b"\r\n", b"\n")
        git(args.core, "apply", "--check", input=data)
        git(args.core, "apply", input=data)
    bridge = args.core / CPP_TO_UNO
    bridge_source = bridge.read_bytes()
    bridge_source = bridge_source.replace(b"#include <cstdlib>", b"#include <cstdio>\n#include <cstdlib>", 1)
    # The OHOS branch writes data pointers only, so it never flushes code.
    flush_start = b"#if !defined ANDROID && !defined MACOSX\n    static void (*clear_cache)"
    bridge_source = bridge_source.replace(flush_start, b"""\
#if defined(__OHOS__)
    (void)begin;
    (void)end;
#elif !defined ANDROID && !defined MACOSX
    static void (*clear_cache)""", 1)
    bridge.write_bytes(bridge_source)
    factory.write_bytes(factory_source.encode("utf-8"))
    (args.core / ASSEMBLY).write_bytes(assembly.encode("ascii"))
    for path, contents in source_updates.items():
        path.write_bytes(contents)
    for path, contents in split_sources.items():
        path.write_bytes(contents.encode("utf-8"))
    print("Prepared the OHOS ARM64 UNO bridge, musl fixes, and DeepSeek worker API patches.")


if __name__ == "__main__":
    main()
