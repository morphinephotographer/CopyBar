#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
app="${1:?app path required}"
revision=4979e04f5dcaccb36057e059bbaed8a2f5288315
source="$PWD/.build/whisper-source"
if [[ ! -d "$source/.git" ]]; then
    mkdir -p "$source"
    git -C "$source" init -q
    git -C "$source" remote add origin https://github.com/ggml-org/whisper.cpp.git
fi
if [[ "$(git -C "$source" rev-parse HEAD 2>/dev/null || true)" != "$revision" ]]; then
    git -C "$source" fetch --depth 1 https://github.com/ggml-org/whisper.cpp.git "$revision"
    git -C "$source" checkout --detach "$revision"
fi
[[ "$(git -C "$source" rev-parse HEAD)" == "$revision" ]]
metal=OFF
[[ "$(uname -m)" != arm64 ]] || metal=ON
cmake -S "$source" -B "$PWD/.build/whisper-build" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DBUILD_SHARED_LIBS=OFF -DGGML_NATIVE=OFF \
    -DGGML_METAL="$metal" -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_OPENMP=OFF \
    -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF -DWHISPER_BUILD_EXAMPLES=ON
cmake --build "$PWD/.build/whisper-build" --config Release --target whisper-cli --parallel "$(sysctl -n hw.ncpu)"
mkdir -p "$app/Contents/Helpers" "$app/Contents/Resources/Licenses"
install -m 755 "$PWD/.build/whisper-build/bin/whisper-cli" "$app/Contents/Helpers/whisper-cli"
cp "$source/LICENSE" "$app/Contents/Resources/Licenses/Whisper-LICENSE"
codesign --force --sign - "$app/Contents/Helpers/whisper-cli"
codesign --verify --strict "$app/Contents/Helpers/whisper-cli"
otool -L "$app/Contents/Helpers/whisper-cli"
