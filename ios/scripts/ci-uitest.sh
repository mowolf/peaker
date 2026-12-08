#!/bin/bash
# UI tests on an iPhone simulator. On failure, prints the app's crash reports (the reason a sheet or the app
# closed is usually in there).
set -uo pipefail
TMP="${RUNNER_TEMP:-/tmp}"
# A regular iPhone (e.g. "iPhone 17 Pro") on the newest iOS runtime. The runner's runtime may only come with an
# "iPhone Duo" simulator (466x678 pt), which floats even large sheets with 8 pt margins and so fails the sheet layout
# tests: create the device from the runtime's supported device types instead of taking what is installed.
pick=$(xcrun simctl list runtimes available -j | python3 -c '
import json, re, sys
runtimes = [r for r in json.load(sys.stdin)["runtimes"] if r.get("platform") == "iOS" and r.get("isAvailable", True)]
if not runtimes:
    sys.exit()
runtime = max(runtimes, key=lambda r: [int(p) for p in r["version"].split(".")])
def rank(name):
    if re.fullmatch(r"iPhone \d+ Pro", name): return 0
    if re.fullmatch(r"iPhone \d+", name): return 1
    if re.fullmatch(r"iPhone \d+ Pro Max", name): return 2
    return None
types = [(rank(t["name"]), t["name"], t["identifier"]) for t in runtime.get("supportedDeviceTypes", [])]
types = sorted((t for t in types if t[0] is not None), key=lambda t: (t[0], [-int(n) for n in re.findall(r"\d+", t[1])]))
print("iPhone types:", ", ".join(t["name"] for t in runtime.get("supportedDeviceTypes", []) if t["name"].startswith("iPhone")),
      file=sys.stderr)
if types:
    print(runtime["identifier"], types[0][2], types[0][1].replace(" ", "_"))
')
udid="" name=""
if [ -n "$pick" ]; then
  read -r runtime type name <<<"$pick"
  name=${name//_/ }
  udid=$(xcrun simctl create "Peaker UI ($name)" "$type" "$runtime") || udid=""
fi
if [ -z "$udid" ]; then
  # Fallback: any installed iPhone of the newest runtime.
  read -r udid name < <(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
for runtime in sorted(devices, reverse=True):
    if "iOS" in runtime:
        for d in devices[runtime]:
            if d["name"].startswith("iPhone"):
                print(d["udid"], d["name"]); sys.exit()
')
fi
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
