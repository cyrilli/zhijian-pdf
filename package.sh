#!/bin/bash
# Produce a fresh, locally signed Apple Silicon build and a checksummed ZIP.
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
out="$root/dist"
version="$(plutil -extract CFBundleShortVersionString raw -o - "$root/Info.plist")"
archive="ZhiJianPDF-$version-macOS-arm64.zip"
work="$(mktemp -d "${TMPDIR:-/tmp}/ZJPackage.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT

unset HELPER_CACHE PDF_ENTRY
export COPYFILE_DISABLE=1
bash "$root/build.sh" "$work/纸间 PDF.app"
(
    cd "$work"
    # Mark the Chinese bundle name as UTF-8, preserve executable bits, and
    # omit Finder metadata and extended attributes.
    python3 -B - "$archive" <<'PY'
from pathlib import Path
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_DEFLATED) as z:
    for path in sorted(Path("纸间 PDF.app").rglob("*")):
        if path.is_symlink():
            raise ValueError(f"Unexpected symlink in application: {path}")
        if path.is_file() and path.name != ".DS_Store" and not path.name.startswith("._"):
            z.write(path)
PY
    mkdir check
    /usr/bin/ditto -x -k "$archive" check
    codesign --verify --deep --strict "check/纸间 PDF.app"
    shasum -a 256 "$archive" > "$archive.sha256"
)
mkdir -p "$out"
mv "$work/$archive" "$work/$archive.sha256" "$out/"
echo "已生成 $out/$archive"
