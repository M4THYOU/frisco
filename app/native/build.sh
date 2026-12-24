#!/bin/bash
# Build the glasses and microphone bridge for the editor and packaged app.
set -euo pipefail
if [[ "$(uname -sm)" != "Darwin arm64" ]]; then
  echo "The native tracker build currently targets Apple Silicon macOS." >&2
  exit 1
fi
src="$(cd "$(dirname "$0")" && pwd)"
source "$src/../../scripts/tools.sh"
project="$(dirname "$src")"
d="$NATIVE_BUILD_DIR"
mkdir -p "$d"
fetch "$d/godot-cpp.tgz" https://codeload.github.com/godotengine/godot-cpp/tar.gz/refs/tags/godot-4.5-stable ac78539c0042554c494ea419549d2de88758d448721aeb0e5d41129aa87e339c
g="$d/godot-cpp-godot-4.5-stable"
[[ -d "$g" ]] || tar xzf "$d/godot-cpp.tgz" -C "$d"
[[ -x "$d/env/bin/python" ]] || uv venv --python 3.11 "$d/env"
uv pip install --python "$d/env/bin/python" scons==4.11.1
export PATH="$d/env/bin:$PATH"
echo '{"enabled_classes":["OS","RefCounted","Image","ImageTexture","FileAccess","WorkerThreadPool","XMLParser","EditorPlugin","ClassDB"]}' > "$d/godot-profile.json"
(cd "$g" && scons platform=macos arch=arm64 target=template_release build_profile="$d/godot-profile.json" -j6)
stage="$(mktemp -d "$d/glasses.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
name=Frisco
app="$stage/$name.app"
mkdir -p "$stage/views" "$stage/icons" "$stage/bin"
cp "$project"/*.gd "$project"/*.tscn "$project"/app_icon.svg "$project"/project.godot "$stage/"
cp "$project/folder.gdextension" "$stage/"
clang++ -dynamiclib -std=c++17 -O2 "$src/folder.cpp" -I"$g/include" -I"$g/gen/include" -I"$g/gdextension" \
  "$g/bin/libgodot-cpp.macos.template_release.arm64.a" -Wl,-install_name,@rpath/libfolder.dylib -o "$stage/bin/libfolder.dylib"
cp -R "$project/views/." "$stage/views/"
cp -R "$project/icons/." "$stage/icons/"
# This build provides asynchronous microphone input via AVFoundation. Avoid
# opening a CoreAudio output unit at startup, even when no user wants audio.
sed -i '' 's|^driver/enable_input=true$|driver/driver="Dummy"|' "$stage/project.godot"
cp "$project/export_presets.cfg" "$stage/"
printf '\ncustom_template/release="%s/macos.zip"\n' "$FRISCO_CACHE" >> "$stage/export_presets.cfg"
"$src/build-extension.sh" "$g" "$stage"
"$project/preview/build-surface.sh" "$g" "$stage"
cat >"$stage/native.gdextension" <<'GDEXT'
[configuration]
entry_symbol = "frisco_init"
compatibility_minimum = "4.5"
[libraries]
macos.arm64 = "res://bin/libfrisco.dylib"
[dependencies]
macos.arm64 = {"res://bin/libglasses.dylib":""}
GDEXT
# Register the extension before the initial import so Godot loads it on startup.
register_extension() {
  local index="$1/.godot/extension_list.cfg"
  mkdir -p "$(dirname "$index")"
  for entry in res://native.gdextension res://preview_surface.gdextension res://folder.gdextension; do
    grep -Fxq "$entry" "$index" 2>/dev/null || echo "$entry" >> "$index"
  done
}
register_extension "$stage"
godot="$GODOT"
# Godot can exit successfully after a GDScript parse error.
check_godot() {
  "$godot" --headless "$@" 2>&1 | tee "$stage/godot.log"
  if grep -Eq '^(SCRIPT ERROR|ERROR):' "$stage/godot.log"; then exit 1; fi
}
(cd "$stage" && check_godot --import && check_godot --export-release macOS "$app")
binary="$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$app/Contents/Info.plist")"
lipo "$app/Contents/MacOS/$binary" -thin arm64 -output "$app/Contents/MacOS/$binary.thin"
mv "$app/Contents/MacOS/$binary.thin" "$app/Contents/MacOS/$binary"
"$project/../scanning/stage_look.sh" "$app/Contents/Resources/Look"
licenses="$app/Contents/Resources/licenses"
mkdir -p "$licenses"
cp "$root/LICENSE" "$root/THIRD_PARTY_NOTICES.md" "$src/LICENSE-Godot" "$root/tracking/LICENSE-AprilTag" "$project/icons/LICENSE" "$licenses/"
cp "$g/LICENSE.md" "$licenses/godot-cpp"
"$project/preview/install.sh" "$app"
codesign --force --sign - --preserve-metadata=entitlements "$app"
codesign --verify --deep "$app"
mkdir -p "$project/build"
# The editor must never write import metadata inside a signed app.
touch "$project/build/.gdignore"
dest="$project/build/$name.app"
if [[ -d "$dest" ]]; then mv "$dest" "$stage/previous.app"; fi
mv "$app" "$dest"
app="$dest"
(
  # Editor launches use the same extension and native resources.
  mkdir -p "$project/bin"
  # Replace signed images by rename. Overwriting a mapped dylib in place
  # can leave macOS validating new pages against the old code signature.
  for lib in "$stage/bin/"*.dylib; do
    mv -f "$lib" "$project/bin/"
  done
  cp "$stage"/{native,preview_surface}.gdextension "$project/"
  # Replace this directory as a unit. Merging leaves retired Python
  # modules in the editor that cannot be imported by the shipped app.
  ditto "$app/Contents/Resources/Look" "$stage/Look"
  if [[ -d "$project/bin/Look" ]]; then mv "$project/bin/Look" "$stage/previous-look"; fi
  mv "$stage/Look" "$project/bin/Look"
  register_extension "$project"
  (cd "$project" && check_godot --import)
)
codesign --verify --deep "$app"
printf 'Native app: %s\n' "$app"
