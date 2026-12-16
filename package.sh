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
    /usr/bin/zip -q -X -r "$archive" "纸间 PDF.app"
    mkdir check
    /usr/bin/ditto -x -k "$archive" check
    codesign --verify --deep --strict "check/纸间 PDF.app"
    shasum -a 256 "$archive" > "$archive.sha256"
)
mkdir -p "$out"
mv "$work/$archive" "$work/$archive.sha256" "$out/"
echo "已生成 $out/$archive"
