#!/bin/bash
set -euo pipefail
src="$(cd "$(dirname "$0")/readers" && pwd)"
dest="${1:?Provide a reader asset destination}"
mkdir -p "$dest"
cp "$src"/{index.html,shell.css,shell.js,host.cjs} "$dest/"
for type in grid structured pdf; do
  mkdir -p "$dest/$type"
  cp "$src/$type/"*.{js,css} "$dest/$type/"
  "$src/$type/prepare.sh" "$dest/$type"
done
