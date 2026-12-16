#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
app="${1:-$root/../纸间 PDF.app}"
codesign --verify --deep --strict "$app"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/ZJBatchTest.XXXXXXXX")"
ln -s "$app/Contents/Resources/helper" "$tmp/helper"
python3 -B "$root/Tests/make_address.py" "$tmp/虚构地址.01 示例.PDF"
swiftc -swift-version 5 -target arm64-apple-macosx14.0 \
   -module-cache-path "${SWIFT_CACHE:-$tmp/cache}" \
   "$root"/Sources/{Document,Workspace,Batch,Inspector,Bulk}.swift "$root/Tests/BatchSmoke.swift" -o "$tmp/check"
"$tmp/check" "$tmp/虚构地址.01 示例.PDF"
