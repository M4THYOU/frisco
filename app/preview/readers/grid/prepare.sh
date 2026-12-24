#!/bin/bash
# Install browser modules from the official SheetJS distribution. The obsolete
# npm xlsx package is not used. No network requests are made by the reader.
set -eu
dest="${1:?Pass the prepared grid directory}"
cache="$FRISCO_CACHE"
pkg="$cache/xlsx-0.20.3.tgz"
sha=8dc73fc3b00203e72d176e85b50938627c7b086e607c682e8d3c22c02bb99fe8
mkdir -p "$cache" "$dest"
verify() { printf '%s  %s\n' "$sha" "$1" | shasum -a 256 -c -s; }
if [ ! -f "$pkg" ] || ! verify "$pkg"; then
  tmp=$(mktemp "$pkg.XXXXXX")
  trap 'rm -f "$tmp"' EXIT
  curl -fLsS --retry 3 https://cdn.sheetjs.com/xlsx-0.20.3/xlsx-0.20.3.tgz -o "$tmp"
  verify "$tmp"
  mv "$tmp" "$pkg"
fi
tar xOf "$pkg" package/xlsx.mjs > "$dest/xlsx.js"
tar xOf "$pkg" package/dist/cpexcel.full.mjs > "$dest/cpexcel.js"
tar xOf "$pkg" package/LICENSE > "$dest/SheetJS-LICENSE.txt"
