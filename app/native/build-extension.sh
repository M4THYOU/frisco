#!/bin/bash
set -euo pipefail
src="$(cd "$(dirname "$0")" && pwd)"
g="$1"
stage="$2"
cd "$src/../../tracking"
source ./core.sh
extra=("$src/Glasses.swift" "$src/DemoRecording.swift" "$src/SceneReader.swift" "$src/CalibrationView.swift")
mkdir -p "$stage/bin"
xcrun swiftc -O -D FRISCO_FIXED_DOTS -emit-library -module-name FriscoGlasses -emit-objc-header-path "$stage/Glasses.h" \
  "${native[@]}" "${core[@]}" TrackingSession.swift CameraStrip.swift Pupil.swift Feed.swift \
  "${extra[@]}" \
  -Xlinker -install_name -Xlinker @rpath/libglasses.dylib -o "$stage/bin/libglasses.dylib"
clang++ -dynamiclib -std=c++17 -fobjc-arc -O2 "$src/session.mm" -I"$stage" \
  -I"$g/include" -I"$g/gen/include" -I"$g/gdextension" "$g/bin/libgodot-cpp.macos.template_release.arm64.a" \
  "$stage/bin/libglasses.dylib" -Wl,-rpath,@loader_path -Wl,-install_name,@rpath/libfrisco.dylib \
  -framework AppKit -framework AVFoundation -framework CoreMedia -framework Accelerate \
  -o "$stage/bin/libfrisco.dylib"
