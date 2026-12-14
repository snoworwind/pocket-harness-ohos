#!/usr/bin/env python3
"""Normalize ownership metadata (uid/gid/uname/gname) in an uncompressed TAR stream.

Usage:
  python3 scripts/normalize-tar.py <input.tar> <output.tar>

Rewrites every TAR member header to uid=0, gid=0, uname="", gname="" and strips
PAX uname/gname/uid/gid headers while preserving member order, permissions,
symlinks, hardlinks and file contents.
"""

import copy
import sys
import tarfile


def normalize_tar(src_path: str, dst_path: str) -> int:
    count = 0
    with tarfile.open(src_path, "r:") as reader, tarfile.open(dst_path, "w:") as writer:
        for member in reader:
            info = copy.copy(member)
            info.uid = 0
            info.gid = 0
            info.uname = ""
            info.gname = ""
            if info.pax_headers:
                info.pax_headers = {
                    k: v
                    for k, v in info.pax_headers.items()
                    if k not in ("uname", "gname", "uid", "gid")
                }
            fileobj = reader.extractfile(member) if member.isfile() else None
            writer.addfile(info, fileobj)
            count += 1
    return count


def main() -> int:
    if len(sys.argv) != 3:
        sys.stderr.write("Usage: normalize-tar.py <input.tar> <output.tar>\n")
        return 2
    normalize_tar(sys.argv[1], sys.argv[2])
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
