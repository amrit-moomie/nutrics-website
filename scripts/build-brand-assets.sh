#!/usr/bin/env bash
# Regenerates the site's logos and icons from the Nutrics brand kit.
#
# Source: the nutrics-branding repo, "BRAND IDENTITY NUTRICS/" (cloned beside this repo, or
# pass its path as $1). Needs ImageMagick 7 (`magick`).
#
#   scripts/build-brand-assets.sh [path/to/nutrics-branding]
#
# Writes:
#   assets/brand/nutrics-wordmark.svg        logo + wordmark, navy text (light backgrounds)
#   assets/brand/nutrics-wordmark-cream.svg  logo + wordmark, cream text (navy backgrounds)
#   assets/brand/nutrics-mark.svg            the orange mark alone
#   assets/brand/nutrics-logo.png            1200px wordmark on cream (structured data, email)
#   assets/favicon-{16,32,96}.png, favicon.ico   orange disc, cream mark (matches the app favicon)
#   assets/{apple,android,ms}-icon-*.png     full-bleed orange square, cream mark (matches the app icon)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KIT="${1:-$ROOT/../nutrics-branding}/BRAND IDENTITY NUTRICS"
OUT="$ROOT/assets"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

NAVY_LOGO="rgb(18,57,79)" # the wordmark navy as drawn in the kit
CREAM="#f1ebde"
ORANGE="#de6f0c"

[ -f "$KIT/LOGO + WORDMARK.svg" ] || { echo "Brand kit not found at: $KIT" >&2; exit 1; }
mkdir -p "$OUT/brand"

# --- SVGs: crop the kit's artboards to the artwork (with a little breathing room) ---------------
# Bounds measured on the kit PNGs (same size as the SVG viewBox): magick FILE.png -format %@ info:
#   wordmark 7596x1576+311+404, mark 1258x1858+545+263
# The viewBox starts at 0 0 and the artwork is shifted with a transform, because some renderers
# (ImageMagick's included) ignore a viewBox origin.
crop_svg() { # src dest x y w h display-width display-height
  awk -v x="$3" -v y="$4" -v w="$5" -v h="$6" -v dw="$7" -v dh="$8" '
    /<svg / {
      sub(/width="100%" height="100%" viewBox="[^"]*"/,
          "width=\"" dw "\" height=\"" dh "\" viewBox=\"0 0 " w " " h "\"")
      print; print "<g transform=\"translate(-" x ",-" y ")\">"; next
    }
    /<\/svg>/ { print "</g>" }
    { print }
  ' "$1" >"$2"
}
crop_svg "$KIT/LOGO + WORDMARK.svg" "$OUT/brand/nutrics-wordmark.svg" 281 374 7656 1636 468 100
sed -e "s/fill:$NAVY_LOGO/fill:rgb(241,235,222)/" "$OUT/brand/nutrics-wordmark.svg" \
  >"$OUT/brand/nutrics-wordmark-cream.svg"
crop_svg "$KIT/PRIMARY LOGO.svg" "$OUT/brand/nutrics-mark.svg" 515 233 1318 1918 69 100

# --- Raster masters ----------------------------------------------------------------------------
# Cream mark, trimmed, on transparent.
magick -background none -density 288 "$KIT/PRIMARY LOGO.svg" -trim +repage \
  -fill "$CREAM" -colorize 100 "$TMP/mark-cream.png"

# App-icon master: full-bleed orange square, mark ~60% of the height (as the app's icon.png).
magick -size 1024x1024 "xc:$ORANGE" \( "$TMP/mark-cream.png" -resize x600 \) \
  -gravity center -composite "$TMP/icon-square.png"

# Favicon master: orange disc on transparent, mark ~62% of the disc (as the app's favicon.png).
magick -size 1024x1024 xc:none -fill "$ORANGE" -draw "circle 512,512 512,4" \
  \( "$TMP/mark-cream.png" -resize x620 \) -gravity center -composite "$TMP/icon-disc.png"

sq() { magick "$TMP/icon-square.png" -resize "${1}x${1}" -strip -depth 8 "$2"; }
disc() { magick "$TMP/icon-disc.png" -resize "${1}x${1}" -strip -depth 8 "$2"; }

for s in 57 60 72 76 114 120 144 152 180; do sq "$s" "$OUT/apple-icon-${s}x${s}.png"; done
sq 192 "$OUT/apple-icon.png"
sq 192 "$OUT/apple-icon-precomposed.png"
for s in 36 48 72 96 144 192; do sq "$s" "$OUT/android-icon-${s}x${s}.png"; done
sq 512 "$OUT/android-icon-512x512.png"
for s in 70 144 150 310; do sq "$s" "$OUT/ms-icon-${s}x${s}.png"; done

for s in 16 32 96; do disc "$s" "$OUT/favicon-${s}x${s}.png"; done
magick "$TMP/icon-disc.png" -define icon:auto-resize=48,32,16 "$ROOT/favicon.ico"

# Wordmark on cream, 1200px wide, for schema.org "logo" and anywhere a raster is required.
# Rendered from the kit's own file (ImageMagick clips the cropped SVG; browsers do not).
magick -background none -density 72 "$KIT/LOGO + WORDMARK.svg" -trim +repage -resize 1040x \
  -background "$CREAM" -flatten \
  -gravity center -extent 1200x320 -strip -depth 8 "$OUT/brand/nutrics-logo.png"

echo "Brand assets written to $OUT"
