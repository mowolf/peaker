#!/bin/bash
# UI tests on a simulator: an iPhone, or an iPad with DEVICE=iPad. On failure, prints the app's crash reports (the reason a sheet or the app
# closed is usually in there).
set -uo pipefail
TMP="${RUNNER_TEMP:-/tmp}"
export DEVICE="${DEVICE:-iPhone}"
# Each device runs the tests of its own layout: the book as a sheet that is dragged up and down, or as a panel.
if [ "$DEVICE" = iPad ]; then
  skipped=(-skip-testing:PeakerUITests/EntryEditorUITests/testExpandedBookFillsWindowWidth
           -skip-testing:PeakerUITests/EntryEditorUITests/testCollapsingBookKeepsOpenEditor)
else
  skipped=(-skip-testing:PeakerUITests/PadLayoutUITests)
fi
# A regular iPhone (e.g. "iPhone 18 Pro") on an iOS 27+ runtime. Runners differ: on some, the iOS 27.2 runtime
# supports only the "iPhone Duo" (466x678 pt), which floats even large sheets with 8 pt margins and so fails the
# sheet layout tests. Try every iOS 27+ runtime, newest first, with its regular iPhone types, then the regular
# types Xcode knows of (a runtime's list may leave some out); create the first that works.
xcrun simctl list devicetypes -j > "$TMP/devicetypes.json" 2>/dev/null || echo '{"devicetypes": []}' > "$TMP/devicetypes.json"
candidates=$(xcrun simctl list runtimes available -j | DEVICETYPES="$TMP/devicetypes.json" python3 -c '
import json, os, re, sys
def version(r): return [int(p) for p in r["version"].split(".")]
runtimes = sorted((r for r in json.load(sys.stdin)["runtimes"]
                   if r.get("platform") == "iOS" and r.get("isAvailable", True) and version(r)[0] >= 27),
                  key=version, reverse=True)
device = os.environ["DEVICE"]
def rank(name):
    if device == "iPad":
        for i, model in enumerate(["iPad Pro 11-inch", "iPad Air 11-inch", "iPad Pro 13-inch", "iPad Air 13-inch"]):
            if name.startswith(model): return i
        return None
    if re.fullmatch(r"iPhone \d+ Pro", name): return 0
    if re.fullmatch(r"iPhone \d+", name): return 1
    if re.fullmatch(r"iPhone \d+ Pro Max", name): return 2
    return None
def regular(types):
    found = [(rank(t["name"]), [-int(n) for n in re.findall(r"\d+", t["name"])], t["name"], t["identifier"])
             for t in types if rank(t["name"]) is not None]
    return [(name, ident) for _, _, name, ident in sorted(found)]
try:
    known = json.load(open(os.environ["DEVICETYPES"])).get("devicetypes", [])
except Exception:
    known = []
for r in runtimes:
    phones = [t["name"] for t in r.get("supportedDeviceTypes", []) if t["name"].startswith(device)]
    print("iOS", r["version"], r.get("buildversion", "?"), "-", len(phones), device, "types, e.g.",
          ", ".join(phones[:4]), file=sys.stderr)
seen = set()
# Runtimes that list regular iPhones first: some runners also carry device-specific runtimes
# (e.g. com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4) that run only the iPhone Duo.
pairs = [(r, name, ident) for r in runtimes for name, ident in regular(r.get("supportedDeviceTypes", []))]
pairs += [(r, name, ident) for r in runtimes for name, ident in regular(known)]
for r, name, ident in pairs:
    if (r["identifier"], ident) not in seen:
        seen.add((r["identifier"], ident))
        print(r["identifier"], ident, name.replace(" ", "_"))
')
udid="" name=""
while read -r runtime type candidate; do
  [ -n "$runtime" ] || continue
  candidate=${candidate//_/ }
  if udid=$(xcrun simctl create "Peaker UI ($candidate)" "$type" "$runtime" 2>/dev/null) && [ -n "$udid" ]; then
    name=$candidate
    break
  fi
  echo "Could not create $candidate on $runtime"
  udid=""
done <<<"$candidates"
if [ -z "$udid" ]; then
  # Fallback: any installed device of that kind of the newest runtime.
  read -r udid name < <(xcrun simctl list devices available -j | python3 -c '
import json, os, sys
devices = json.load(sys.stdin)["devices"]
for runtime in sorted(devices, reverse=True):
    if "iOS" in runtime:
        for d in devices[runtime]:
            if d["name"].startswith(os.environ["DEVICE"]):
                print(d["udid"], d["name"]); sys.exit()
')
fi
if [ -z "$udid" ]; then echo "::error::No $DEVICE simulator found"; exit 1; fi
case "$name" in
  *Duo*|*Fold*) echo "::warning::Only $name is available: its sheets float with margins, the expanded-book width test will fail";;
esac
echo "Simulator: $name ($udid)"
xcrun simctl boot "$udid" 2>/dev/null || true
# A newly created simulator sets itself up on its first boot: wait for that to finish before testing (testing
# during it crashed SpringBoard on a slow runner, and the next app launch hung until the step's timeout).
xcrun simctl bootstatus "$udid" -b >/dev/null || echo "::warning::Couldn't confirm that the simulator booted"

xcodebuild test -project ios/Peaker.xcodeproj -scheme Peaker -destination "id=$udid" \
  -derivedDataPath "$TMP/dd-uitest" -resultBundlePath "$TMP/uitests.xcresult" "${skipped[@]}" \
  CODE_SIGNING_ALLOWED=NO ARCHS=arm64 ONLY_ACTIVE_ARCH=YES > "$TMP/uitest.log" 2>&1
status=$?
# The screenshots the tests keep, as image files.
xcrun xcresulttool export attachments --path "$TMP/uitests.xcresult" --output-path "$TMP/screenshots" || true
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
