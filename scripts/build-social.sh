#!/bin/bash
# Render the source at 2x, then downsample once for sharp text in the shared JPEG.
set -euo pipefail
cd "$(dirname "$0")/.."
chrome="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
out="${1:-site/omux-social.jpg}"
temp=$(mktemp -d)
trap 'rm -r "$temp"' EXIT

if ! "$chrome" --headless --disable-gpu --disable-background-networking --disable-extensions \
  --no-first-run --user-data-dir="$temp/profile" --hide-scrollbars --window-size=1200,630 \
  --force-device-scale-factor=2 --screenshot="$temp/card.png" "file://$PWD/scripts/social-card.html" \
  2>"$temp/chrome.log" || [[ ! -s "$temp/card.png" ]]; then
  cat "$temp/chrome.log" >&2
  exit 1
fi
sips -z 630 1200 -s format jpeg -s formatOptions 94 "$temp/card.png" --out "$out" >/dev/null
echo "Rendered $out"
