#!/bin/bash
# Builds the last commit on this Mac and uploads it to TestFlight (`make testflight`), signed like in CI
# (docs/ci-setup.md). Changes that aren't committed are not in the build.
# The API key: ~/.appstoreconnect/private_keys/AuthKey_<key ID>.p8 and ~/.appstoreconnect/issuer_id.
set -euo pipefail
ios="$(cd "$(dirname "$0")/.." && pwd)"
root="$(cd "$ios/.." && pwd)"
work="$ios/build/testflight"   # not in the repo
keys="${ASC_DIR:-$HOME/.appstoreconnect}"
export BUNDLE_ID="${BUNDLE_ID:-com.moritzwolf.peaker}"

fail() { echo "error: $*" >&2; exit 1; }
# run <name> <command…>: its output goes to a log, whose errors are shown when it fails.
run() {
  local log="$work/$1.log"; shift
  "$@" > "$log" 2>&1 || { grep -E 'error|FAILED' "$log" | sort -u | head -30 >&2; fail "failed, see $log"; }
}

command -v xcodegen >/dev/null || fail "xcodegen is missing: brew install xcodegen"
if [ -z "${ASC_KEY_ID:-}" ]; then
  shopt -s nullglob; found=("$keys"/private_keys/AuthKey_*.p8)
  [ ${#found[@]} = 1 ] || fail "${#found[@]} API keys in $keys/private_keys: set ASC_KEY_ID"
  ASC_KEY_ID="$(basename "${found[0]}" .p8)"; ASC_KEY_ID="${ASC_KEY_ID#AuthKey_}"
fi
export ASC_KEY_ID ASC_KEY_PATH="$keys/private_keys/AuthKey_$ASC_KEY_ID.p8"
[ -r "$ASC_KEY_PATH" ] || fail "no API key at $ASC_KEY_PATH"
[ -n "${ASC_ISSUER_ID:-}" ] || ASC_ISSUER_ID="$(tr -d '[:space:]' < "$keys/issuer_id")" || fail "no $keys/issuer_id"
export ASC_ISSUER_ID

mkdir -p "$work"
[ -z "$(git -C "$root" status --porcelain --untracked-files=no)" ] || echo "Note: uncommitted changes are not in this build."
commit="$(git -C "$root" rev-parse HEAD)"

echo "Asking App Store Connect for the build number…"
[ -x "$work/venv/bin/python" ] || python3 -m venv "$work/venv"
"$work/venv/bin/python" -c 'import jwt, cryptography' 2>/dev/null \
  || run pip "$work/venv/bin/pip" install pyjwt cryptography
next="$("$work/venv/bin/python" "$ios/scripts/asc-next-build.py")"
read -r team build <<< "$next"

echo "Building ${commit:0:7} as build $build…"
src="$work/src"; archive="$work/Peaker.xcarchive"
rm -rf "$src" "$archive" "$work/export"; mkdir -p "$src"
git -C "$root" archive "$commit" ios | tar -x -C "$src"
run world-peaks "$src/ios/scripts/fetch-world-peaks.sh"
[ -s "$src/ios/Peaker/Resources/WorldPeaks.bin" ] || fail "couldn't download the world's peaks, see $work/world-peaks.log"
run xcodegen xcodegen generate --spec "$src/ios/project.yml"
run archive xcodebuild archive -project "$src/ios/Peaker.xcodeproj" -scheme Peaker -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$archive" -derivedDataPath "$work/DerivedData" \
  DEVELOPMENT_TEAM="$team" PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" CURRENT_PROJECT_VERSION="$build" \
  CODE_SIGNING_ALLOWED=NO
# The export signs with the entitlements it finds in the app: put ours there (as in ios.yml).
app="$archive/Products/Applications/Peaker.app"
while IFS= read -r -d '' nested; do run codesign codesign --force --sign - "$nested"; done \
  < <(find "$app" \( -name '*.framework' -o -name '*.dylib' -o -name '*.appex' \) -prune -print0)
run codesign codesign --force --sign - --entitlements "$src/ios/Peaker/Peaker.entitlements" "$app"

echo "Signing and uploading…"
cat > "$work/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$team</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
  <key>iCloudContainerEnvironment</key><string>Production</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST
run upload xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$work/ExportOptions.plist" \
  -exportPath "$work/export" -allowProvisioningUpdates -authenticationKeyPath "$ASC_KEY_PATH" \
  -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID"
echo "Uploaded build $build (${commit:0:7}). It shows up in TestFlight after Apple's processing (5–30 min)."
