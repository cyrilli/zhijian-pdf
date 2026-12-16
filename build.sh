#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
out="${1:-$root/../纸间 PDF.app}"
[[ "$out" = /* && "$out" = *.app ]] || { echo "请指定绝对的 .app 路径"; exit 1; }
if [[ -e "$out" ]] && [[ ! -e "$out/Contents/MacOS/ZhiJianPDF" ]]; then
    echo "目标已有其他文件，未覆盖"
    exit 1
fi
stage="$(mktemp -d "${TMPDIR:-/tmp}/ZJBuild.XXXXXXXX")"
app="$stage/纸间 PDF.app"
res="$app/Contents/Resources"
mkdir -p "$res" "$app/Contents/MacOS"
cp "$root/Info.plist" "$app/Contents/"
cp "$root/Artwork/AppIcon.icns" "$root/Artwork/Sample.pdf" "$res/"
if [[ -n "${HELPER_CACHE:-}" && -x "$HELPER_CACHE/pdf-engine" ]]; then
    cp -R "$HELPER_CACHE" "$res/helper"
    cp "$root/engine/editor.py" "$res/helper/"
    bash "$root/copy-fonts.sh" "$res/helper"
else
    bash "$root/build-helper.sh" "$res/helper"
fi
swiftc -swift-version 5 -target arm64-apple-macosx14.0 \
    -file-prefix-map "$root=." \
    -module-cache-path "${SWIFT_CACHE:-$stage/SwiftCache}" \
    "${SWIFT_OPT:--O}" "$root"/Sources/*.swift -o "$app/Contents/MacOS/ZhiJianPDF"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
mkdir -p "$(dirname "$out")"
if [[ -e "$out" ]]; then
    mv "$out" "$stage/previous.bundle-backup"
    echo "旧版备份 $stage/previous.bundle-backup"
fi
mv "$app" "$out"
codesign --verify --deep --strict "$out"
echo "已生成 $out"
