"""Relink Meson's extension objects into isolated builtins for libpython."""
import json
import os
from pathlib import Path
import shlex
import subprocess

objcopy = Path(os.environ["OHOS_SDK"]) / "native/llvm/bin/llvm-objcopy"
for build in map(Path, ["np-build", "mpl-build", "pd-build"]):
    plan = json.loads((build / "meson-info/intro-install_plan.json").read_text())
    commands = subprocess.check_output(["ninja", "-C", build, "-t", "commands"], text=True)
    targets = {}
    for line in commands.splitlines():
        if " -shared " not in line or " -o " not in line:
            continue
        args = shlex.split(line)
        targets[args[args.index("-o") + 1]] = args
    for file, spec in plan["targets"].items():
        if not file.endswith(".so"):
            continue
        module = spec["destination"].split("/", 1)[1].split(".", 1)[0].replace("/", ".")
        name = module.rsplit(".", 1)[1]
        if name.endswith("_tests") or name in ("_simd", "_tkagg"):
            continue
        args = targets[os.path.relpath(file, build)]
        inputs = [a for a in args if a.endswith((".o", ".a")) and not a.startswith("/")]
        symbol = "PyInit_" + name
        subprocess.run(["ld.lld-22", "-r", "--force-group-allocation", "--gc-sections",
                        "-u", symbol, *inputs, "-o", "module.o"], cwd=build, check=True)
        subprocess.run([objcopy, "--keep-global-symbol=" + symbol, build / "module.o",
                        f"objects/{module}.o"], check=True)
        print(module)
