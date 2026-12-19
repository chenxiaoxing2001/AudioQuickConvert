#!/bin/bash
# Isolated functional tests. Do not run the installer or change user settings.
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=15.0
app="$PWD/音频快捷转换.app/Contents"
mkdir -p work
stage=$(mktemp -d "$PWD/work/regression.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/home" "$stage/tmp" "$stage/cases"
# Keep Swift driver temporary paths short even in nested project folders.
export HOME="$stage/home"
for bin in Resources/ffmpeg Resources/mac Helpers/AudioMPS Helpers/AudioSeparate; do
    test -x "$app/$bin"
    ln -s "$app/$bin" "$stage/${bin##*/}"
done
touch "$stage/empty"
echo '{"version":0,"roots":[{"type":"file","name":"/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap","external-contents":"'"$stage"'/empty"}]}' > "$stage/overlay.json"
clang -O3 -c Source/Tempo.c -o "$stage/tempo.o"
swiftc -O -vfsoverlay "$stage/overlay.json" -Xcc -ivfsoverlay -Xcc "$stage/overlay.json" \
    -module-cache-path "$stage/cache" -import-objc-header Source/bridge.h \
    Source/{Inputs,QuickInbox,Problems,Quality,Separation,Convert,ReleaseCheck}.swift \
    "$stage/tempo.o" -o "$stage/check"
TMPDIR="$stage/tmp/" "$stage/check" "$stage/cases" "$@"
