#!/usr/bin/env bash
# Turns a built .app into an ad-hoc signed .ipa plus a SHA256SUMS file — the shape sideload tools
# (AltStore, SideStore, Sideloadly) consume. They re-sign the bundle with the user's own identity,
# so no certificate or provisioning profile is needed on CI.
#
# usage: package_ipa.sh <path/to/Mouse.app> <output-dir>
#
# Both arguments are constants written in the calling workflow; every expansion below is quoted and
# nothing is re-evaluated, so a path can never be turned into a command.
set -euo pipefail

app="${1:?usage: package_ipa.sh <Mouse.app> <output-dir>}"
out="${2:?usage: package_ipa.sh <Mouse.app> <output-dir>}"

version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Info.plist")
build=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$app/Info.plist")
name="$(basename "$app" .app)"
ipa="$out/$name-$version+$build.ipa"

rm -rf "$out/Payload" "$ipa"
mkdir -p "$out/Payload"
cp -R "$app" "$out/Payload/"

# Sign nested code first (none today; frameworks and extensions later), then the bundle itself.
while IFS= read -r -d '' nested; do
  codesign --force --sign - --timestamp=none "$nested"
done < <(find "$out/Payload" \( -name "*.framework" -o -name "*.appex" -o -name "*.dylib" \) -type d -print0)
codesign --force --sign - --timestamp=none "$out/Payload/$name.app"

(cd "$out" && zip -qyr "$(basename "$ipa")" Payload)
rm -rf "$out/Payload"
(cd "$out" && shasum -a 256 "$(basename "$ipa")" > SHA256SUMS)
echo "$ipa"
