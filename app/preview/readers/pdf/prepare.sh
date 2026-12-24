#!/bin/bash
# Build-time only. The installed reader must work entirely offline.
set -euo pipefail
src="$(cd "$(dirname "$0")" && pwd)"
dest="${1:?PDF reader destination required}"
cache="$FRISCO_CACHE"
version=6.5.438
archive="$cache/pdfjs-dist-$version.tgz"
sha=7461aefcd27c4ef0dd76f9ca5760f09466eb6b3f934432670c12132e7b3d6faa
mkdir -p "$cache" "$dest/vendor"
verify() { printf '%s  %s\n' "$sha" "$1" | shasum -a 256 -c - --status; }
if ! test -f "$archive" || ! verify "$archive"; then
  part="$(mktemp "$archive.XXXXXXXX")"
  trap 'rm -f "$part"' EXIT
  curl --fail --location --retry 3 "https://registry.npmjs.org/pdfjs-dist/-/pdfjs-dist-$version.tgz" -o "$part"
  verify "$part"
  mv "$part" "$archive"
fi
# Include bundled font, CMap, ICC and codec license files. Exclude the PDF
# action interpreter and viewer UI. The reader never executes embedded scripts.
tar -xzf "$archive" --strip-components 1 -C "$dest/vendor" \
  package/LICENSE package/build/pdf.min.mjs package/build/pdf.worker.min.mjs \
  package/cmaps package/standard_fonts package/iccs \
  package/wasm/jbig2.wasm package/wasm/jbig2_nowasm_fallback.js \
  package/wasm/openjpeg.wasm package/wasm/openjpeg_nowasm_fallback.js \
  package/wasm/qcms_bg.wasm package/wasm/LICENSE_{JBIG2,PDFJS_JBIG2,OPENJPEG,PDFJS_OPENJPEG,QCMS,PDFJS_QCMS}
swiftc -O -target arm64-apple-macosx13.0 "$src/ocr.swift" -o "$dest/pdf-ocr"
codesign --force --sign - "$dest/pdf-ocr"
