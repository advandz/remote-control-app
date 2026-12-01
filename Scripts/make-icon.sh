#!/bin/zsh
#
#  make-icon.sh
#  Remote Control
#
#  Copyright © 2026 Advandz Technologies, LLC.
#

# Renders images from the Icon Composer document Resources/AppIcon.icon:
#   Resources/AppIcon.png    256 px icon shown at the top of the README
#   build/icon-previews/     a PNG of each appearance (Default, Dark, Clear, Tinted), for review
# The app itself gets its icon from build-app.sh, which compiles AppIcon.icon with actool.
set -euo pipefail
cd "${0:A:h}/.."

ICTOOL="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
if [[ ! -x "$ICTOOL" ]]; then
  echo "Icon Composer (part of Xcode 26) is required." >&2
  exit 1
fi
render() {  # rendition size output
  "$ICTOOL" Resources/AppIcon.icon --export-image --output-file "$3" --platform macOS \
    --rendition "$1" --width "$2" --height "$2" --scale 1 >/dev/null 2>&1
}

render Default 256 Resources/AppIcon.png
mkdir -p build/icon-previews
for r in Default Dark ClearLight ClearDark TintedLight TintedDark; do
  render "$r" 512 "build/icon-previews/$r.png"
done
echo "Wrote Resources/AppIcon.png and build/icon-previews/"
