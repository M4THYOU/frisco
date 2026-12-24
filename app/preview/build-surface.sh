#!/bin/bash
# Build the Metal Canvas bridge with the same Godot headers as the native app.
set -eu
src="$(cd "$(dirname "$0")" && pwd)"
g="$1"
stage="$2"
mkdir -p "$stage/bin"
clang++ -dynamiclib -arch arm64 -std=c++17 -fobjc-arc -O2 "$src/metal_surface.mm" \
  -I"$g/include" -I"$g/gen/include" -I"$g/gdextension" "$g/bin/libgodot-cpp.macos.template_release.arm64.a" \
  -framework Foundation -framework Metal -framework IOSurface \
  -Wl,-install_name,@rpath/libpreview_surface.dylib -o "$stage/bin/libpreview_surface.dylib"
cat > "$stage/preview_surface.gdextension" <<'GDEXT'
[configuration]
entry_symbol = "preview_surface_init"
compatibility_minimum = "4.5"
[libraries]
macos.arm64 = "res://bin/libpreview_surface.dylib"
GDEXT
