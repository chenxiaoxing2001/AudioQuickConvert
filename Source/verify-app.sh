#!/bin/bash
# Verify a relocated copy of the standalone application.
set -euo pipefail
cd "$(dirname "$0")/.."
app="${1:-$PWD/音频快捷转换.app}"
name=$(basename "$app")
mkdir -p work
stage=$(mktemp -d "$PWD/work/package.XXXXXX")
trap 'rm -rf "$stage"' EXIT
copy="$stage/isolated/$name"
mkdir "$stage/isolated"
ditto "$app" "$copy"
codesign --verify --deep --strict "$copy"
for binary in "$copy"/Contents/{Helpers/AudioMPS,Frameworks/libtorch_cpu.dylib,Frameworks/libc10.dylib,Frameworks/libomp.dylib,Helpers/AudioSeparate,Frameworks/libonnxruntime.1.dylib,MacOS/AudioQuickConvert,Resources/ffmpeg,Resources/mac,PlugIns/AudioFinder.appex/Contents/MacOS/Finder,Library/LoginItems/AudioLogin.app/Contents/MacOS/Login}; do
    test -x "$binary"
    codesign --verify --strict "$binary"
    lipo "$binary" -verify_arch arm64
    otool -L "$binary" | awk 'NR>1 && $1 != "@rpath/libonnxruntime.1.dylib" && $1 !~ /^@(rpath|loader_path)\/(libc10|libtorch_cpu|libomp)\.dylib$/ && $1 !~ /^\/(System\/Library|usr\/lib)\// {
        print "发现未打包的动态依赖", $1 > "/dev/stderr"; exit 1
    }'
done
mkdir "$stage/empty" "$stage/tmp"
(
    cd "$stage/empty"
    "$copy/Contents/Helpers/AudioSeparate" --check | grep CPUExecutionProvider
    "$copy/Contents/Helpers/AudioMPS" --check | grep "LibTorch MPS"
    /usr/bin/env -i HOME="$stage/empty" TMPDIR="$stage/tmp/" PATH="$stage/empty" \
        "$copy/Contents/MacOS/AudioQuickConvert" --verify-encoders
)
echo "独立应用验证通过 $name"
