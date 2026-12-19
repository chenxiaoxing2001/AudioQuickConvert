#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
app="音频快捷转换.app"
folder="$HOME/Applications"
dest="$folder/$app"
codesign --verify --deep --strict "$app"
mkdir -p "$folder"
if [[ -L "$dest" ]] || { [[ -e "$dest" ]] && [[ "$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist" 2>/dev/null || true)" != "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" ]]; }; then
    echo "目标位置已有其他项目，未覆盖 $dest" >&2
    exit 1
fi
stage=$(mktemp -d "$folder/.AudioQuickConvert.XXXXXX")
cleanup_install() {
    if [[ -d "$stage/previous" && ! -e "$dest" ]]; then
        mv "$stage/previous" "$dest" || return 1
    fi
    if [[ ! -e "$stage/previous" ]]; then rm -rf "$stage"; fi
}
trap cleanup_install EXIT
ditto "$app" "$stage/$app"
codesign --verify --deep --strict "$stage/$app"
diff -qr "$app" "$stage/$app"
if [[ -d "$dest" ]]; then mv "$dest" "$stage/previous"; fi
mv "$stage/$app" "$dest"
if ! codesign --verify --deep --strict "$dest"; then
    mv "$dest" "$stage/rejected"
    exit 1
fi
rm -rf "$stage/previous"
echo "已同步 $(plutil -extract CFBundleShortVersionString raw "$dest/Contents/Info.plist") 到 $dest"
