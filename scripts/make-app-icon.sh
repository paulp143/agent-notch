#!/bin/bash
# Generates all macOS app icon sizes from one 1024x1024 PNG (Figma export) with sips.
# Usage: scripts/make-app-icon.sh [design/icon/AppIcon-1024.png]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${1:-$ROOT/design/icon/AppIcon-1024.png}"
SET="$ROOT/boringNotch/Assets.xcassets/AppIcon.appiconset"
LOGO="$ROOT/boringNotch/Assets.xcassets/logo2.imageset"
[ -f "$SRC" ] || { echo "error: $SRC not found" >&2; exit 1; }
W="$(sips -g pixelWidth "$SRC" | awk '/pixelWidth/{print $2}')"; H="$(sips -g pixelHeight "$SRC" | awk '/pixelHeight/{print $2}')"
FMT="$(sips -g format "$SRC" | awk '/format/{print $2}')"
[ "$W" = 1024 ] && [ "$H" = 1024 ] && [ "$FMT" = png ] || { echo "error: need a 1024x1024 PNG (got ${W}x${H} $FMT)" >&2; exit 1; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
gen() { sips -s format png -z "$2" "$2" "$SRC" --out "$TMP/$1" >/dev/null; }
gen icon_16x16.png 16;   gen icon_16x16@2x.png 32
gen icon_32x32.png 32;   gen icon_32x32@2x.png 64
gen icon_128x128.png 128; gen icon_128x128@2x.png 256
gen icon_256x256.png 256; gen icon_256x256@2x.png 512
gen icon_512x512.png 512; gen icon_512x512@2x.png 1024
find "$SET" -maxdepth 1 -name '*.png' -delete
mv "$TMP"/icon_*.png "$SET/"
cat > "$SET/Contents.json" <<'JSON'
{
  "images" : [
    { "filename" : "icon_16x16.png", "idiom" : "mac", "scale" : "1x", "size" : "16x16" },
    { "filename" : "icon_16x16@2x.png", "idiom" : "mac", "scale" : "2x", "size" : "16x16" },
    { "filename" : "icon_32x32.png", "idiom" : "mac", "scale" : "1x", "size" : "32x32" },
    { "filename" : "icon_32x32@2x.png", "idiom" : "mac", "scale" : "2x", "size" : "32x32" },
    { "filename" : "icon_128x128.png", "idiom" : "mac", "scale" : "1x", "size" : "128x128" },
    { "filename" : "icon_128x128@2x.png", "idiom" : "mac", "scale" : "2x", "size" : "128x128" },
    { "filename" : "icon_256x256.png", "idiom" : "mac", "scale" : "1x", "size" : "256x256" },
    { "filename" : "icon_256x256@2x.png", "idiom" : "mac", "scale" : "2x", "size" : "256x256" },
    { "filename" : "icon_512x512.png", "idiom" : "mac", "scale" : "1x", "size" : "512x512" },
    { "filename" : "icon_512x512@2x.png", "idiom" : "mac", "scale" : "2x", "size" : "512x512" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
JSON
find "$LOGO" -maxdepth 1 -name '*.png' -delete
sips -s format png -z 512 512 "$SRC" --out "$LOGO/logo2.png" >/dev/null
cat > "$LOGO/Contents.json" <<'JSON'
{
  "images" : [ { "filename" : "logo2.png", "idiom" : "universal" } ],
  "info" : { "author" : "xcode", "version" : 1 }
}
JSON
echo "Icons written to $SET and $LOGO"
