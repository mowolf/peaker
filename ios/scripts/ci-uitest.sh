#!/bin/bash
# UI tests on an iPhone simulator. On failure, prints the app's crash reports (the reason a sheet or the app
# closed is usually in there).
set -uo pipefail
TMP="${RUNNER_TEMP:-/tmp}"
udid=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
for runtime in sorted(devices, reverse=True):
    if "iOS" in runtime:
        for d in devices[runtime]:
            if d["name"].startswith("iPhone"):
                print(d["udid"]); sys.exit()
')
if [ -z "$udid" ]; then echo "::error::No iPhone simulator found"; exit 1; fi
echo "Simulator: $udid"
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
