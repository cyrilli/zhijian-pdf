#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
app="${1:-$root/../纸间 PDF.app}"
codesign --verify --deep --strict "$app"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/ZJMultiTest.XXXXXXXX")"
ln -s "$app/Contents/Resources/helper" "$tmp/helper"
python3 -B "$root/Tests/test_bulk_app.py" --make-fixtures "$tmp/files"
swiftc -swift-version 5 -target arm64-apple-macosx14.0 \
   -module-cache-path "${SWIFT_CACHE:-$tmp/cache}" \
   "$root"/Sources/{Document,Bulk}.swift "$root/Tests/BulkSmoke.swift" -o "$tmp/check"
"$tmp/check" "$tmp/files"
