#!/bin/bash
set -eu
cd "$(dirname "$0")"
mkdir -p .build
cd .build
if [[ ! -f tags.tgz ]]; then
  curl -fLsS https://codeload.github.com/AprilRobotics/apriltag/tar.gz/refs/tags/v3.4.3 -o tags.download
  mv tags.download tags.tgz
fi
echo 'a5f890a1406469fde4dabf92042072cac68b38db9b4aaf78316aca7c5fc2c9d8  tags.tgz' | shasum -a 256 -c -
tar -xzf tags.tgz
cd apriltag-3.4.3
xcrun clang -I. -O3 -DNDEBUG -c apriltag.c apriltag_quad_thresh.c common/*.c tag16h5.c ../../Tags.c
xcrun libtool -static -o ../libmarkers.a ./*.o
