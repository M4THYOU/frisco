#!/bin/bash
# Package only the pinned arm64 helper. Never launch or alter installed Chrome.
set -eu
src="$(cd "$(dirname "$0")" && pwd)"
cache="$FRISCO_CACHE"
zip="$cache/electron-v45.6.1-darwin-arm64.zip"
mkdir -p "$cache" "$1/Contents/Helpers"
if ! test -f "$zip"; then
  curl --fail --location --retry 3 "https://github.com/electron/electron/releases/download/v45.6.1/${zip##*/}" -o "$zip.tmp"
  mv "$zip.tmp" "$zip"
fi
echo "dc75a922132e76691ab5fbbbd35c57faf0f584752ceb047cdb1cd207b3711eec  $zip" | shasum -a 256 -c -
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
ditto -xk "$zip" "$stage"
helper="$stage/Electron.app"
res="$helper/Contents/Resources"
mkdir -p "$res/app"
rm -f "$res/default_app.asar"
cp "$src"/{package.json,main.js,chat-shortcut.js,targets.js,project-server.js,design-session.js,local-design.js,canvas-design.js,design-actions.js,design-source.js,design-dom.js,design-locations.js,design-snippets.js,design-copy.js,continuity.js,page.js,derive.js,portable.js,trail-copy.js,example.html} "$res/app/"
cp -R "$src/carbon" "$res/app/"
cp -R "$src/research" "$res/app/"
# Ship the pinned parser, never a module from the project being edited.
mkdir -p "$res/app/node_modules"
cp -R "$src"/node_modules/{acorn,acorn-jsx} "$res/app/node_modules/"
"$src/prepare-readers.sh" "$res/app/readers"
clang++ -bundle -arch arm64 -std=c++17 -O2 -undefined dynamic_lookup \
  -I"$FRISCO_CACHE/node/include/node" "$src/send_surface.mm" \
  -framework IOSurface -o "$res/app/surface.node"
codesign --force --sign - "$res/app/surface.node"
cp "$stage"/LICENSE* "$res/"
cp "$FRISCO_CACHE/node/bin/node" "$helper/Contents/MacOS/node"
cp "$FRISCO_CACHE/node/LICENSE" "$res/LICENSE.node"
codesign --force --sign - "$helper/Contents/MacOS/node"
plist="$helper/Contents/Info.plist"
plutil -replace LSUIElement -bool true "$plist"
plutil -replace CFBundleIdentifier -string com.github.m4thyou.frisco.preview "$plist"
plutil -replace CFBundleName -string "Frisco Preview" "$plist"
for item in "$helper/Contents/Frameworks/"*; do codesign --force --deep --sign - "$item"; done
codesign --force --sign - "$helper"
dest="$1/Contents/Helpers/Frisco Preview.app"
rm -rf "$dest"
mv "$helper" "$dest"
