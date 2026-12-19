#!/bin/sh
set -eu

# Repackage the official macOS release for Xcode, without the build machine's Homebrew dependencies.
# Usage: sh scripts/repack-maplibre.sh <new-output-directory> [upstream-release-zip]
destination=${1:?Specify a new output directory}
version=macos-v7.0.0
archive_sha256=0379312ae349e362c2a70a65e69963fc61440c40387b8c98bd06040b013fcd3e
upstream=https://github.com/maplibre/maplibre-native
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

if [ "$#" -ge 2 ]; then
    archive=$2
else
    archive="$work/upstream.zip"
    curl --fail --silent --show-error --location \
        "$upstream/releases/download/$version/MapLibre.dynamic.xcframework.zip" -o "$archive"
fi

actual_sha256=$(shasum -a 256 < "$archive" | cut -d ' ' -f 1)
if [ "$actual_sha256" != "$archive_sha256" ]; then
    echo "MapLibre release archive checksum mismatch" >&2
    exit 1
fi

slice=macos-arm64_x86_64
unzip -q "$archive" 'MapLibre.xcframework/Info.plist' "MapLibre.xcframework/$slice/MapLibre.framework/*" -d "$work"
source="$work/MapLibre.xcframework/$slice/MapLibre.framework"
prepared="$work/prepared/MapLibre.xcframework"
framework="$prepared/$slice/MapLibre.framework"
framework_version="$framework/Versions/A"
resources="$framework_version/Resources"
mkdir -p "$resources"

cp "$work/MapLibre.xcframework/Info.plist" "$prepared/Info.plist"
plutil -remove AvailableLibraries.0.DebugSymbolsPath "$prepared/Info.plist"
python3 "$(dirname "$0")/prepare-maplibre.py" "$source/MapLibre" "$framework_version/MapLibre"
cp -R "$source/Headers" "$source/Modules" "$framework_version/"
cp -R "$source/Info.plist" "$source/"*.lproj "$source/"*.pdf "$resources/"
for notice in LICENSE.md LICENSES.core.md; do
    curl --fail --silent --show-error --location \
        -H 'Accept: application/vnd.github.raw+json' \
        "https://api.github.com/repos/maplibre/maplibre-native/contents/$notice?ref=$version" \
        -o "$resources/$notice"
done

ln -s A "$framework/Versions/Current"
for member in MapLibre Headers Modules Resources; do
    ln -s "Versions/Current/$member" "$framework/$member"
done

mkdir "$destination"
mv "$prepared" "$destination/"
