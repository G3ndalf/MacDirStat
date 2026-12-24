#!/bin/bash
# Produce a read-only universal installer without mounting a writable image.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/macdirstat.XXXXXX")
trap 'rm -rf "$work"' EXIT
xcodebuild -project MacDirStat.xcodeproj -scheme MacDirStat \
  -configuration Release -derivedDataPath "$PWD/build/Distribution" \
  -destination 'generic/platform=macOS' ARCHS='arm64 x86_64' \
  ONLY_ACTIVE_ARCH=NO CODE_SIGN_IDENTITY=- GCC_GENERATE_DEBUGGING_SYMBOLS=NO \
  DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES STRIP_STYLE=all build
stage="$work/stage"
mkdir "$stage"
app="$stage/MacDirStat.app"
ditto --noextattr --norsrc build/Distribution/Build/Products/Release/MacDirStat.app "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
[[ "$version" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]]
architectures=$(lipo -archs "$app/Contents/MacOS/MacDirStat")
for architecture in arm64 x86_64; do
  if [[ " $architectures " != *" $architecture "* ]]; then
    echo "Missing architecture: $architecture" >&2
    exit 1
  fi
done
codesign --verify --strict --all-architectures "$app"
if LC_ALL=C grep -aFq "$HOME/" "$app/Contents/MacOS/MacDirStat"; then
  echo "Local home directory found in the executable. Stopping before distribution." >&2
  exit 1
fi
ln -s /Applications "$stage/Applications"
cp LICENSE "$stage/License.txt"
name="MacDirStat-$version.dmg"
hdiutil makehybrid -o "$work/base.dmg" "$stage" -hfs -hfs-volume-name MacDirStat
hdiutil convert "$work/base.dmg" -format UDZO -o "$work/$name"
hdiutil verify "$work/$name"
mkdir -p dist
mv "$work/$name" "dist/$name"
(cd dist && shasum -a 256 "$name" > "$name.sha256" && shasum -a 256 -c "$name.sha256")
echo "$PWD/dist/$name"
