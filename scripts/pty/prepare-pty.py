"""Patch a build copy only. Do not unwind C++ exceptions through OHOS addon frames."""
import re
import sys
from pathlib import Path

source = Path(sys.argv[1]).read_text(encoding='utf-8')


def replace_once(old, new):
    global source
    if source.count(old) != 1:
        raise SystemExit(f'node-pty source changed; review patch for {old}')
    source = source.replace(old, new)


# Keep errno across restoration of the signal mask. Report both the syscall
# and errno to JS even when the runtime cannot unwind a Napi::Error.
replace_once('if (!pid) {\n    // remove all signal handler',
             'const int fork_error = errno;\n  if (!pid) {\n    // remove all signal handler')
for call, env, number in [('forkpty', 'napiEnv', 'fork_error'), ('openpty', 'env', 'errno')]:
    replace_once(f'throw Napi::Error::New({env}, "{call}(3) failed.");', f'''{{
        const int saved = {number};
        auto error = Napi::Error::New({env}, std::string("{call}(3) failed: ") + strerror(saved));
        error.Value().Set("errno", saved);
        error.Value().Set("syscall", "{call}");
        error.ThrowAsJavaScriptException();
        return {env}.Undefined();
      }}''')

# The other callbacks (including resize) use the same throw convention.
source = re.sub(r'throw Napi::Error::New\((\w+), ([^;]+)\);',
                r'{ Napi::Error::New(\1, \2).ThrowAsJavaScriptException(); return \1.Undefined(); }', source)
if 'throw Napi::' in source:
    raise SystemExit('unconverted node-pty exception')
Path(sys.argv[2]).write_text(source, encoding='utf-8')
