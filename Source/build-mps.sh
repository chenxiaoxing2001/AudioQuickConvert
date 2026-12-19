#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=15.0
contents="$1"
dest="$contents/Frameworks"
mkdir -p "$dest" "$contents/Helpers"
for lib in libc10 libtorch_cpu libomp; do
    cp "Engines/Torch/lib/$lib.dylib" "$dest/"
    chmod 755 "$dest/$lib.dylib"
    if [[ "$lib" == libomp ]]; then
        install_name_tool -id @rpath/libomp.dylib "$dest/$lib.dylib"
    fi
    # Keep exported symbols and all kernels. Strip local symbols only in the bundle copy.
    strip -x "$dest/$lib.dylib"
    codesign -fs - "$dest/$lib.dylib"
done
clang++ -std=c++17 -isystem "$(xcrun --show-sdk-path)/usr/include/c++/v1" -O3 -DUSE_MPS -isystem Engines/Torch/include -mmacosx-version-min=15.0 Source/Separate.cpp -L"$dest" -ltorch_cpu -lc10 -framework Accelerate -Wl,-rpath,@executable_path/../Frameworks -o "$contents/Helpers/AudioMPS"
codesign -fs - "$contents/Helpers/AudioMPS"
