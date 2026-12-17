#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' dist/CopyBar.app/Contents/Info.plist)
package="CopyBar-$version-Preview"
out="$PWD/release/$package"
mkdir -p "$out/Source" "$PWD/.build/dmg-stage"
# Explicit allowlist: never copy preferences, development caches or local history.
for entry in Build.command Sources Tests scripts assets docs Packages Vendor .github Package.swift README.md LICENSE .gitignore IMPLEMENTATION_PLAN.md TEST_REPORT.md ARCHITECTURE.md DEPENDENCIES.md THIRD_PARTY_LICENSES.md CHANGELOG.md; do
    ditto --norsrc --noextattr "$entry" "$out/Source/$entry"
done
ditto --norsrc --noextattr dist/CopyBar.app "$out/CopyBar.app"
cp README.md "$out/README.md"
cp LICENSE "$out/LICENSE"
COPYFILE_DISABLE=1 ditto -c -k --norsrc --noextattr --keepParent "$out" "$PWD/release/$package.zip"
stage="$PWD/.build/dmg-stage/$package"
mkdir -p "$stage"
ditto --norsrc --noextattr dist/CopyBar.app "$stage/CopyBar.app"
ln -sfn /Applications "$stage/Applications"
hdiutil makehybrid -ov -hfs -hfs-volume-name "$package" -o "$PWD/.build/$package-hybrid.dmg" "$stage"
hdiutil convert "$PWD/.build/$package-hybrid.dmg" -format UDZO -o "$PWD/release/$package.dmg" -ov
hdiutil verify "$PWD/release/$package.dmg"
(cd release && shasum -a 256 "$package.dmg" "$package.zip" > "$package-SHA256SUMS.txt")
print "Packaged release/$package.dmg and release/$package.zip"
