# Source from the tracking directory.
core=(Shape.swift Rig.swift Geometry.swift Candidates.swift Screen.swift Motion.swift Vision.swift TemporalGaze.swift EyeCorner.swift ReflectionGaze.swift SessionGaze.swift)
native=(-import-objc-header Tags.h .build/libmarkers.a .build/Iris.o .build/Surface.o -lc++)
if [[ ! -f .build/libmarkers.a || Tags.c -nt .build/libmarkers.a || Tags.h -nt .build/libmarkers.a || tags.sh -nt .build/libmarkers.a ]]; then
  bash tags.sh
fi
for unit in Iris Surface; do
  obj=".build/$unit.o"
  if [[ ! -f "$obj" || "$unit.cpp" -nt "$obj" || Vision.h -nt "$obj" ||
        ( "$unit" == Iris && DayIris.inc -nt "$obj" ) ||
        ( "$unit" == Surface && ( DisplayTracker.inc -nt "$obj" || PartialBorder.inc -nt "$obj" || FixedRows.inc -nt "$obj" ) ) || core.sh -nt "$obj" ]]; then
    xcrun clang++ -std=c++17 -O3 -Wall -Wextra -c "$unit.cpp" -o "$obj"
  fi
done
