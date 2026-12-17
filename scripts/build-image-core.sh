#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build Vendor docs/Licenses
archive="$PWD/Vendor/libjpeg-turbo-3.2.1.tar.gz"
if [[ ! -f "$archive" ]]; then
  curl --fail --location --retry 3 'https://raw.githubusercontent.com/morphinephotographer/post/bc3833963ef7e45c3921dd13f27d754029f47469/Vendor/libjpeg-turbo-3.2.1.tar.gz' -o "$archive"
fi
[[ $(shasum -a 256 "$archive" | cut -d ' ' -f 1) == c27ad72a68da151177929aa969ae773a2da5ac2af9ce946079314fdac8cece7f ]] || exit 1
tar -xOf "$archive" libjpeg-turbo-3.2.1/LICENSE.md > docs/Licenses/libjpeg-turbo.md
tar -xOf "$archive" libjpeg-turbo-3.2.1/README.ijg > docs/Licenses/README.ijg
headers="$PWD/Packages/MorphineImageCore/Sources/CPostJPEG/include"
library="$PWD/Vendor/libjpeg/$(uname -m)/libjpeg.a"
if [[ ! -f "$library" ]]; then
  expected=c27ad72a68da151177929aa969ae773a2da5ac2af9ce946079314fdac8cece7f
  archive="$PWD/Vendor/libjpeg-turbo-3.2.1.tar.gz"
  [[ $(shasum -a 256 "$archive" | cut -d ' ' -f 1) == "$expected" ]] || exit 1
  tar -xzf "$archive" -C .build
  cmake -S .build/libjpeg-turbo-3.2.1 -B .build/jpeg -DCMAKE_BUILD_TYPE=Release -DENABLE_SHARED=OFF -DWITH_TURBOJPEG=OFF -DWITH_TOOLS=OFF -DWITH_TESTS=OFF -DCMAKE_OSX_ARCHITECTURES="$(uname -m)" -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0
  cmake --build .build/jpeg -j 4
  library="$PWD/.build/jpeg/libjpeg.a"
fi
clang -O2 -mmacosx-version-min=14.0 -I "$headers" -c Packages/MorphineImageCore/Sources/CPostJPEG/PostJPEG.c -o .build/CPostJPEG.o
swiftc -O -whole-module-optimization -target "$(uname -m)-apple-macos14.0" -module-cache-path "$PWD/.build/modules" -module-name MorphineImageCore -I "$headers" -emit-module -emit-module-path .build/MorphineImageCore.swiftmodule -emit-object Packages/MorphineImageCore/Sources/PostEngine/*.swift -o .build/MorphineImageCore.o
print -r -- "$library" > .build/jpeg-library-path
