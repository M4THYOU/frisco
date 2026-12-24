#!/bin/bash
# Build-time only. Extract ESM source and licenses without executing package scripts.
set -euo pipefail
dest="${1:?reader destination required}/vendor"
cache="$FRISCO_CACHE/structured"
mkdir -p "$cache" "$dest"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
install_reader_module() {
  local name="$1" version="$2" digest="$3"
  local archive="$cache/$name-$version.tgz"
  if ! test -f "$archive" || ! echo "$digest  $archive" | shasum -a 256 -c -s; then
    curl -fsSL --retry 3 "https://registry.npmjs.org/$name/-/$name-$version.tgz" -o "$tmp/$name.tgz"
    echo "$digest  $tmp/$name.tgz" | shasum -a 256 -c -s
    mv "$tmp/$name.tgz" "$archive"
  fi
  echo "$digest  $archive" | shasum -a 256 -c -s
  tar -xOf "$archive" package/LICENSE > "$dest/$name.LICENSE"
  if [[ "$name" == marked ]]; then
    tar -xOf "$archive" package/lib/marked.esm.js > "$dest/marked.js"
  else
    mkdir -p "$dest/$name" "$tmp/$name"
    tar -xf "$archive" -C "$tmp/$name" package/dist
    (cd "$tmp/$name/package/dist" && find . -name '*.js' -type f -print0 | tar -cf - --null -T -) | tar -xf - -C "$dest/$name"
  fi
}
install_reader_module marked 18.4.1 1fff39e398ee8031cdb36acf7e9573885641553c69ffc60e40fc100924aeaad0
install_reader_module parse5 8.1.1 d5de6c6b89fb1bd6574cb236d19a19f6635a6630e41f127a88b72c177f6ca321
install_reader_module entities 9.0.0 f93f36ae30dbc07243b5ca8e060dee3713fc60968a9475715606c54fa48b48d9
# Resolve the two package imports as relative paths in a native Chromium module.
for name in tokenizer serializer; do
  path="$dest/parse5/$name/index.js"
  sed -E "s@from 'entities/(decode|escape)'@from '../../entities/\\1.js'@" "$path" > "$tmp/index.js"
  mv "$tmp/index.js" "$path"
done
