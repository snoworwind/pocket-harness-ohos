"""Adapt the pinned Binaryen frontend without building its fuzzer or popen path."""
import sys
from pathlib import Path

source, output = map(Path, sys.argv[1:])
text = source.read_text()
for start, end in (
    ('#include "execution-results.h"', '#include "optimization-options.h"'),
    ('#include "shell-interface.h"', '#include "support/command-line.h"'),
    ('#include "wasm-interpreter.h"', '#include "wasm-io.h"'),
    ('#include "wasm2c-wrapper.h"', '#define DEBUG_TYPE'),
    ('// runs a command', 'static bool\nwillRemoveDebugInfo'),
    ('  bool fuzzExecBefore', '  std::string inputSourceMapFilename'),
    ('    .add(\n      "--fuzz-exec-before"', '    .add("--input-source-map"'),
    ('  // In normal (non-translate-to-fuzz)', '    ModuleReader reader;'),
    ('  if (translateToFuzz) {', '  bool translateToExnref'),
    ('  if (fuzzExecAfter)', '  if (options.passOptions.printStackIR)'),
    ('  if (extraFuzzCommand.size()', '  flush_and_quick_exit(0);'),
):
    left = text.index(start)
    right = text.index(end, left)
    replacement = '  {\n    auto inputFile = options.extra["infile"];\n' if end == '    ModuleReader reader;' else ''
    text = text[:left] + replacement + text[right:]
text = '// Pocket Harness: omit fuzzing, wrapper generation and external commands.\n' + text
if not output.exists() or output.read_text() != text:
    output.write_text(text)
