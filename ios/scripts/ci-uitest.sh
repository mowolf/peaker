#!/bin/bash
# UI tests on an iPhone simulator. On failure, prints the app's crash reports (the reason a sheet or the app
# closed is usually in there).
set -uo pipefail
TMP="${RUNNER_TEMP:-/tmp}"
# A regular iPhone of the newest runtime (e.g. "iPhone 17 Pro"), not just the first listed: some newer models
# (iPhone19,4, 466x678 pt) float even large sheets with 8 pt margins, which the sheet layout tests don't expect.
read -r udid name < <(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
devices = json.load(sys.stdin)["devices"]
for runtime in sorted(devices, reverse=True):
    if "iOS" not in runtime:
        continue
    phones = [d for d in devices[runtime] if d["name"].startswith("iPhone")]
    if not phones:
        continue
    def rank(d):
        n = d["name"]
        if re.fullmatch(r"iPhone \d+ Pro", n): return 0
        if re.fullmatch(r"iPhone \d+", n): return 1
        if re.fullmatch(r"iPhone \d+ Pro Max", n): return 2
        return 3
    best = min(phones, key=rank)
    print(best["udid"], best["name"]); sys.exit()
')
if [ -z "$udid" ]; then echo "::error::No iPhone simulator found"; exit 1; fi
echo "Simulator: $name ($udid)"
xcrun simctl boot "$udid" 2>/dev/null || true

xcodebuild test -project ios/Peaker.xcodeproj -scheme Peaker -destination "id=$udid" \
  -derivedDataPath "$TMP/dd-uitest" -resultBundlePath "$TMP/uitests.xcresult" \
  CODE_SIGNING_ALLOWED=NO ARCHS=arm64 ONLY_ACTIVE_ARCH=YES > "$TMP/uitest.log" 2>&1
status=$?
xcbeautify --renderer github-actions < "$TMP/uitest.log" || tail -200 "$TMP/uitest.log"
if [ $status -ne 0 ]; then
  echo "===== failure lines"
  grep -E "error|crash|Crash|Fatal|fatal|Terminating|exception" "$TMP/uitest.log" | head -60
  for f in $(ls -t ~/Library/Logs/DiagnosticReports/Peaker* 2>/dev/null | head -3); do
    echo "===== crash report $f"
    head -c 12000 "$f"
    echo
  done
fi
exit $status
