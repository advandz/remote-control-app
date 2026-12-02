#!/bin/zsh
#
#  build-app.sh
#  Remote Control
#
#  Copyright © 2026 Advandz Technologies, LLC.
#

# Builds "Remote Control.app" as a universal (Apple Silicon + Intel) binary and signs it ad hoc.
set -euo pipefail
cd "$(dirname "$0")"
CONFIG="${1:-release}"
# One build per architecture, merged with lipo. (`swift build --arch arm64 --arch x86_64` goes through
# xcbuild, which can't resolve SwiftTerm's build-tool plugin.)
SLICES=()
for ARCH in arm64 x86_64; do
  # A separate build folder per architecture: sharing one corrupts incremental builds.
  ARGS=(-c "$CONFIG" --triple "$ARCH-apple-macosx26.0" --scratch-path ".build/$ARCH")
  swift build "${ARGS[@]}"
  SLICES+=("$(swift build "${ARGS[@]}" --show-bin-path)/RemoteApp")
done
BIN="build/RemoteControl-universal"
mkdir -p build
lipo -create "${SLICES[@]}" -output "$BIN"
APP="build/Remote Control.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/RemoteControl"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# App icon: Resources/AppIcon.icon is an Icon Composer document (Liquid Glass, with Default, Dark,
# Clear and Tinted appearances). actool compiles it into Assets.car plus a fallback AppIcon.icns.
# Absolute paths, because actool's helper daemon resolves paths against its own working directory.
if xcrun --find actool >/dev/null 2>&1; then
  ICON_TMP="$(mktemp -d)"
  xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$PWD/$APP/Contents/Resources" \
    --platform macosx --target-device mac \
    --minimum-deployment-target "$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" Resources/Info.plist)" \
    --app-icon AppIcon --include-all-app-icons \
    --output-partial-info-plist "$ICON_TMP/partial.plist" --errors --warnings >/dev/null \
    || echo "actool failed; building without an icon" >&2
  rm -rf "$ICON_TMP"
fi
# Localizations: compile the String Catalogs into <lang>.lproj folders and declare every language,
# so macOS (and the standard menus) offer it. Scripts/update-strings.sh refreshes the catalog.
xcrun xcstringstool compile Resources/Localizable.xcstrings --output-directory "$APP/Contents/Resources"
xcrun xcstringstool compile Resources/InfoPlist.xcstrings --output-directory "$APP/Contents/Resources"
/usr/libexec/PlistBuddy -c "Add :CFBundleLocalizations array" "$APP/Contents/Info.plist"
for dir in "$APP"/Contents/Resources/*.lproj; do
  /usr/libexec/PlistBuddy -c "Add :CFBundleLocalizations: string $(basename "$dir" .lproj)" "$APP/Contents/Info.plist"
done
# Not sandboxed: the app runs /usr/bin/ssh and sftp, reads ~/.ssh and sends broadcast UDP (Wake-on-LAN).
# SIGN_IDENTITY picks a Developer ID; the default "-" signs ad hoc. Hardened runtime either way.
codesign --force --sign "${SIGN_IDENTITY:--}" --options runtime "$APP"
echo "Built $APP ($(lipo -archs "$APP/Contents/MacOS/RemoteControl"))"
# Disk image for a GitHub release: the app plus a shortcut to /Applications to drag it onto.
VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)"
DMG="build/Remote-Control-$VERSION.dmg"
STAGE="$(mktemp -d)"
ditto "$APP" "$STAGE/Remote Control.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Remote Control $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
rm -rf "$STAGE"
echo "Packed $DMG"
# Sign the image for the in-app updater, which only installs images signed with this key.
# The private key lives outside the repository; see Scripts/sign-update.swift.
if [[ -f "${REMOTE_CONTROL_SIGNING_KEY:-$HOME/.com.advandz.remotecontrol/update-signing.key}" ]]; then
  swift Scripts/sign-update.swift sign "$DMG" "$VERSION"
else
  echo "No update signing key: $DMG.sig not created. The updater won't install a release without it." >&2
fi
[[ "${2:-}" == "--open" ]] && open "$APP"
exit 0
