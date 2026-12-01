#!/bin/bash
# Puts the worldwide peak file the app ships into Peaker/Resources/WorldPeaks.bin (run before xcodegen, so the
# project picks it up). Built by .github/workflows/build-world-peaks.yml and published to mowolf/height-data;
# not in this repo (tens of MB, rebuilt monthly). Without it the app still builds and works, only without
# peaks outside the downloaded countries.
set -uo pipefail
ios="$(cd "$(dirname "$0")/.." && pwd)"
dest="$ios/Peaker/Resources/WorldPeaks.bin"
url="${WORLD_PEAKS_URL:-https://raw.githubusercontent.com/mowolf/height-data/main/v1/world/WorldPeaks.bin.gz}"
if curl -fsSL --retry 3 "$url" -o "$dest.gz" && gunzip -f "$dest.gz"; then
  echo "World peaks: $(wc -c < "$dest") bytes"
else
  rm -f "$dest.gz" "$dest"
  echo "::warning::No world peaks at $url: the app is built without them"
fi
exit 0
