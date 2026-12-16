#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
src="$root/engine/fonts/Inter"
dest="${1:?Expected a helper directory}/fonts/Inter"
mkdir -p "$dest"
cp "$src/LICENSE.txt" "$src/SOURCE.txt" "$dest/"
for family in Inter InterDisplay; do
    for style in Regular Italic {Thin,ExtraLight,Light,Medium,SemiBold,Bold,ExtraBold,Black}{,Italic}; do
        cp "$src/$family-$style.ttf" "$dest/"
    done
done
