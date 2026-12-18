#!/bin/zsh
# 仅在本机生成发布文件。不会提交、推送或创建 GitHub Release。
set -eu
cd "${0:A:h:h}"
umask 077
app="$1"
notes="$2"
tools="$PWD/.local/deps/Sparkle/bin"
account=local.room.climate.updates
codesign --verify --strict --deep "$app"
plist="$app/Contents/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
feed=$(plutil -extract SUFeedURL raw "$plist")
[[ "$feed" == https://github.com/*/releases/latest/download/appcast.xml ]]
[[ "$("$tools/generate_keys" --account "$account" -p)" == "$(plutil -extract SUPublicEDKey raw "$plist")" ]]
[[ ! -f "$app/Contents/Resources/Device.bin" || "${ROOM_PAIRED:-0}" == 1 ]] || { echo "此安装包内置配对信息，请明确选择已配对版本"; exit 1; }
dir=$(mktemp -d "$PWD/.local/release-XXXXXXXX")
archive="RoomClimate-$version"
ditto -ck --norsrc --noextattr --keepParent "$app" "$dir/$archive.zip"
cp "$notes" "$dir/$archive.html"
"$tools/generate_appcast" --account "$account" --maximum-deltas 0 --embed-release-notes --download-url-prefix "${feed%/latest/download/appcast.xml}/download/v$version/" "$dir"
"$tools/sign_update" --account "$account" --verify "$dir/appcast.xml"
sig=$(python3 -c 'import sys,xml.etree.ElementTree as ET; print(ET.parse(sys.argv[1]).find(".//enclosure").attrib["{http://www.andymatuschak.org/xml-namespaces/sparkle}edSignature"])' "$dir/appcast.xml")
"$tools/sign_update" --account "$account" --verify "$dir/$archive.zip" "$sig"
echo "$dir"
