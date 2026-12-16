#!/bin/bash
# Build on Apple Silicon with Xcode Command Line Tools, uv's managed CPython
# 3.12 and the macOS arm64 abi3 PyMuPDF 1.26.5 wheel. No network or system
# Python is needed at runtime. To prepare a clean build machine:
#   uv python install 3.12
#   uv pip install --target /tmp/pdf-deps 'pymupdf==1.26.5'
#   PDF_DEPS=/tmp/pdf-deps bash build-helper.sh /tmp/pdf-helper
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
out="${1:?Expected an absolute path for the helper directory}"
entry="${PDF_ENTRY:-$root/engine/editor.py}"
[[ "$out" = /* && "$out" != "/" && -f "$entry" ]] || {
    echo "Check the absolute output directory and engine script: $entry" >&2
    exit 1
}
py="${PDF_PYTHON:-$(uv --no-cache python find --managed-python --offline 3.12)}"
prefix="$("$py" -ISB -c 'import sys; assert sys.version_info[:2] == (3,12) and "zlib" in sys.builtin_module_names; print(sys.base_prefix)')"
deps="${PDF_DEPS:-$(python3 -B -c 'import importlib.metadata; print(importlib.metadata.distribution("PyMuPDF").locate_file(""))')}"
[[ -f "$deps/pymupdf-1.26.5.dist-info/COPYING" ]] || {
    echo "Set PDF_DEPS to the directory containing the PyMuPDF 1.26.5 wheel contents." >&2
    exit 1
}

mkdir -p "$out"/{notices,pymupdf,fitz}
cp "$entry" "$out/editor.py"
bash "$root/copy-fonts.sh" "$out"
cp "$root"/helper-notices/*.txt "$out/notices/"
cp "$prefix/lib/python3.12/LICENSE.txt" "$out/notices/Python-LICENSE.txt"
cp "$deps/pymupdf-1.26.5.dist-info/COPYING" "$out/notices/PyMuPDF-COPYING.txt"
cp "$deps"/fitz/*.py "$out/fitz/"
cp "$deps"/pymupdf/*.{py,so,dylib} "$out/pymupdf/"
cp "$prefix/lib/libpython3.12.dylib" "$out/"
# Avoid references to the build machine's absolute install names.
for lib in "$out"/libpython3.12.dylib "$out"/pymupdf/*.{so,dylib}; do
    chmod u+w "$lib"
    codesign --remove-signature "$lib" 2>/dev/null || true
    install_name_tool -id "@rpath/$(basename "$lib")" "$lib"
    strip -x "$lib"
    codesign --force --sign - --timestamp=none "$lib"
done

# The managed Python distribution has builtin zlib and all C extensions
# required here. Keep the standard library in a compressed, read-only archive.
"$py" -ISB - "$out" <<'PY'
import compileall
import pathlib
import py_compile
import sys
import tempfile
import zipfile

out = pathlib.Path(sys.argv[1])
stdlib = pathlib.Path(sys.base_prefix) / 'lib/python3.12'
exclude = {'idlelib', 'ensurepip', 'site-packages', 'test', 'tests', 'lib2to3',
           'tkinter', 'turtledemo', 'turtle.py', 'venv', 'config-3.12-darwin'}
with tempfile.TemporaryDirectory() as tmp, zipfile.ZipFile(
        out/'python312.zip', 'w', compression=zipfile.ZIP_DEFLATED) as z:
    for source in sorted(stdlib.rglob('*.py')):
        rel = source.relative_to(stdlib)
        # uv rewrites this build-only module with the local Python install
        # path. The embedded interpreter never compiles extension modules.
        if not exclude.intersection(rel.parts) and not rel.name.startswith('_sysconfigdata_'):
            pyc = py_compile.compile(str(source), f'{tmp}/module.pyc',
                                     dfile=rel.as_posix(), doraise=True)
            z.write(pyc, rel.with_suffix('.pyc').as_posix())
for package in ('pymupdf', 'fitz'):
    if not compileall.compile_dir(out/package, quiet=1, force=True, stripdir=out,
                                invalidation_mode=py_compile.PycInvalidationMode.CHECKED_HASH):
        raise RuntimeError(f'Could not compile {package}')
PY

# PyConfig isolates the engine from PYTHONPATH, the working directory and
# user-installed packages. Resolve paths relative to this executable only.
clang -arch arm64 -mmacosx-version-min=11.0 -Os -Wall -Wextra \
    -I"$prefix/include/python3.12" -L"$out" -lpython3.12 \
    -Wl,-rpath,@executable_path -o "$out/pdf-engine" -x c - <<'C'
#define PY_SSIZE_T_CLEAN
#include <Python.h>
#include <mach-o/dyld.h>
#include <limits.h>

static void check(PyStatus result) {
    if (PyStatus_Exception(result)) Py_ExitStatusException(result);
}
static void append_path(PyConfig *cfg, const char *path) {
    wchar_t *s = Py_DecodeLocale(path, NULL);
    if (!s) Py_ExitStatusException(PyStatus_NoMemory());
    check(PyWideStringList_Append(&cfg->module_search_paths, s));
    PyMem_RawFree(s);
}

int main(void) {
    char exe[PATH_MAX], dir[PATH_MAX], script[PATH_MAX], zip[PATH_MAX];
    uint32_t size = sizeof(exe);
    if (_NSGetExecutablePath(exe, &size) != 0 || !realpath(exe, dir)) return 1;
    char *slash = strrchr(dir, '/');
    if (!slash) return 1;
    *slash = 0;
    if (snprintf(script, PATH_MAX, "%s/editor.py", dir) >= PATH_MAX ||
        snprintf(zip, PATH_MAX, "%s/python312.zip", dir) >= PATH_MAX) return 1;
    PyPreConfig pre;
    PyPreConfig_InitIsolatedConfig(&pre);
    pre.utf8_mode = 1;
    check(Py_PreInitialize(&pre));

    PyConfig cfg;
    PyConfig_InitIsolatedConfig(&cfg);
    cfg.site_import = 0;
    cfg.write_bytecode = 0;
    cfg.module_search_paths_set = 1;
    append_path(&cfg, zip);
    append_path(&cfg, dir);
    check(PyConfig_SetBytesString(&cfg, &cfg.home, dir));
    check(PyConfig_SetBytesString(&cfg, &cfg.executable, exe));
    check(PyConfig_SetBytesString(&cfg, &cfg.run_filename, script));
    char *args[] = {script};
    check(PyConfig_SetBytesArgv(&cfg, 1, args));
    check(Py_InitializeFromConfig(&cfg));
    PyConfig_Clear(&cfg);
    return Py_RunMain();
}
C
codesign --force --sign - --timestamp=none "$out/pdf-engine"
