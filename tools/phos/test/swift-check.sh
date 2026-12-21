#!/bin/sh
# The Swift target, on a Mac: the examples' PhosOut.swift and PhosRuntime.swift compile, each shader's Metal compiles,
# and Swift gives the web runtime's numbers (noise, heights, a map's pixels). Run from the repo root.
set -e
out=$(mktemp -d)
node tools/phos/phos.js build tools/phos/examples --target swift --out "$out/swift"
for m in "$out"/swift/*.metal; do
  xcrun -sdk macosx metal -c "$m" -o "$m.air"
  echo "metal: $(basename "$m") compiles"
done
# top-level statements go only in a file called main.swift
cp tools/phos/test/swift-main.swift "$out/main.swift"
swiftc -O tools/phos/runtime/PhosRuntime.swift "$out/swift/PhosOut.swift" "$out/main.swift" -o "$out/phos-swift"
echo "swift: PhosOut.swift and PhosRuntime.swift compile"
"$out/phos-swift" > "$out/swift.json"
node tools/phos/test/values.js > "$out/js.json"
node tools/phos/test/compare.js "$out/js.json" "$out/swift.json"
