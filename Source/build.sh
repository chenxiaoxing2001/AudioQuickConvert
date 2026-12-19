#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=15.0
for required in Engines/ffmpeg Engines/mac Engines/Torch/lib/libtorch_cpu.dylib Engines/ORT/libonnxruntime.1.dylib; do
    if [[ ! -f "$required" ]]; then
        echo "缺少 $required，请先按 README.md 解压构建依赖。" >&2
        exit 1
    fi
done
mkdir -p work
stage=$(mktemp -d "$PWD/work/build.XXXXXX")
# Keep the previous app available for recovery if verification fails.
cleanup_build() {
    if [[ ! -e "$stage/previous" && ! -L "$stage/previous" ]]; then
        rm -rf "$stage"
    fi
}
trap cleanup_build EXIT
touch work/empty
echo '{"version":0,"roots":[{"type":"file","name":"/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap","external-contents":"'"$PWD"'/work/empty"}]}' >work/overlay.json
clang -O3 -c Source/Tempo.c -o work/tempo.o
swiftc -vfsoverlay "$PWD/work/overlay.json" -Xcc -ivfsoverlay -Xcc "$PWD/work/overlay.json" -module-cache-path "$stage/cache" -import-objc-header Source/bridge.h -O Source/{Inputs,QuickInbox,Problems,Quality,Separation,Convert,EncoderCheck,Playback,Wallpaper,Preferences,QuickMP3,App,Lifecycle}.swift work/tempo.o -o "$stage/AudioQuickConvert"
app="$stage/音频快捷转换.app"
mkdir -p "$app/Contents/"{MacOS,Resources,Helpers,Frameworks}
bash Source/build-mps.sh "$app/Contents"
cp Engines/ORT/libonnxruntime.1.dylib "$app/Contents/Frameworks/"
clang++ -std=c++17 -isystem "$(xcrun --show-sdk-path)/usr/include/c++/v1" -O3 -IEngines/ORT/include Source/Separate.cpp Engines/ORT/libonnxruntime.1.dylib -framework Accelerate -Wl,-rpath,@executable_path/../Frameworks -o "$app/Contents/Helpers/AudioSeparate"
strip -x "$app/Contents/Frameworks/libonnxruntime.1.dylib"
codesign -fs - "$app/Contents/Frameworks/libonnxruntime.1.dylib" "$app/Contents/Helpers/AudioSeparate"
cp Source/Info.plist "$app/Contents/"
cp "$stage/AudioQuickConvert" "$app/Contents/MacOS/"
strip -x "$app/Contents/MacOS/AudioQuickConvert"
cp Engines/{mac,ffmpeg,*.txt,App.icns} "$app/Contents/Resources/"
cp LICENSE "$app/Contents/Resources/AudioQuickConvert-LICENSE.txt"
chmod 755 "$app/Contents/Resources/"{mac,ffmpeg}
codesign -fs - "$app/Contents/Resources/mac" "$app/Contents/Resources/ffmpeg"
compile_helper() {
    swiftc -vfsoverlay "$PWD/work/overlay.json" -Xcc -ivfsoverlay -Xcc "$PWD/work/overlay.json" -module-cache-path "$stage/cache" -O "$@"
}
finder="$app/Contents/PlugIns/AudioFinder.appex"
login="$app/Contents/Library/LoginItems/AudioLogin.app"
mkdir -p "$finder/Contents/MacOS" "$login/Contents/MacOS"
for part in Finder Login; do
    if test "$part" = Finder; then bundle="$finder"; else bundle="$login"; fi
    info="$bundle/Contents/Info.plist"
    cp "Source/$part.plist" "$info"
    for key in CFBundleVersion CFBundleShortVersionString; do
        plutil -insert "$key" -string "$(plutil -extract "$key" raw Source/Info.plist)" "$info"
    done
done
compile_helper -application-extension -Xlinker -e -Xlinker _NSExtensionMain Source/{Inputs,QuickInbox,FinderMenu}.swift -o "$finder/Contents/MacOS/Finder"
compile_helper Source/Login.swift -o "$login/Contents/MacOS/Login"
codesign -fs - --entitlements Source/Finder.entitlements "$finder"
codesign -fs - "$login"
codesign -fs - "$app"
codesign --verify --deep --strict "$app"

bash Source/verify-app.sh "$app"

dest="音频快捷转换.app"
if [[ -L "$dest" ]] || { [[ -e "$dest" ]] && [[ "$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist" 2>/dev/null || true)" != "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" ]]; }; then
    echo "项目目录已有其他同名文件，未覆盖 $dest" >&2
    exit 1
fi
if test -d "$dest"; then mv "$dest" "$stage/previous"; fi
if ! mv "$app" "$dest"; then
    if test -d "$stage/previous"; then mv "$stage/previous" "$dest"; fi
    exit 1
fi
codesign --verify --deep --strict "$dest"

rm -rf "$stage/previous"
