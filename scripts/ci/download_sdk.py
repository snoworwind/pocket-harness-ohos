"""Fetch private Release assets on the runner. Only the verified ZIP enters Docker."""

import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time

from hap import TOOLCHAIN, require, sha


def download(directory, name, digest=None):
    path = directory / name
    for attempt in range(3):
        try:
            subprocess.run(["gh", "release", "download", TOOLCHAIN["tools"], "--repo", TOOLCHAIN["repository"],
                            "--pattern", name, "--output", path, "--clobber"],
                           check=True, timeout=300, stderr=subprocess.DEVNULL)
            break
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            if attempt == 2:
                # Do not expose GitHub's temporary signed asset URLs in public logs.
                raise SystemExit(f"Cannot download {name}. Check private Release and HARMONY_SDK_TOKEN access.") from None
            time.sleep(2 ** attempt)
    if digest:
        require(sha(path) == digest, f"SDK checksum mismatch: {name}")
    return path


def assemble(directory, archive):
    name = f"commandline-tools-linux-x64-{TOOLCHAIN['tools']}.zip"
    manifest = download(directory, "PARTS.sha256", TOOLCHAIN["partsSha256"])
    lines = manifest.read_text("ascii").splitlines()
    require(len(lines) == TOOLCHAIN["parts"], "Incomplete SDK part list")
    with archive.open("xb") as target:
        for i, line in enumerate(lines):
            digest, _, filename = line.partition("  ")
            require(filename == f"{name}.part{i:03d}" and re.fullmatch("[0-9a-f]{64}", digest),
                    f"Invalid SDK part {i}")
            part = download(directory, filename, digest)
            with part.open("rb") as source:
                shutil.copyfileobj(source, target, 1024 * 1024)
            part.unlink()
    require(sha(archive) == TOOLCHAIN["sha256"], "SDK ZIP checksum mismatch")
    key = download(directory, "huawei-software-signing.gpg", TOOLCHAIN["keySha256"])
    signature = download(directory, name + ".asc")
    status = subprocess.check_output(["gpgv", "--keyring", key.resolve(), "--status-fd", "1",
                                      signature, archive], text=True, env={"PATH": os.environ["PATH"]})
    require(any(line.startswith(f"[GNUPG:] VALIDSIG {TOOLCHAIN['fingerprint']} ")
                for line in status.splitlines()), "Unexpected Huawei signing key")
    print(f"Verified {name}, SHA-256 {TOOLCHAIN['sha256']}, signer {TOOLCHAIN['fingerprint']}")


def main():
    require(os.environ.get("GH_TOKEN"), "Set HARMONY_SDK_TOKEN in the harmony-sdk environment")
    root = Path(os.environ["RUNNER_TEMP"])
    dest = root / "sdk-download"
    dest.mkdir(mode=0o700)
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        archive = Path(tmp) / "cli.zip"
        assemble(Path(tmp), archive)
        archive.rename(dest / archive.name)


if __name__ == "__main__":
    main()
