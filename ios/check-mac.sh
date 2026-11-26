#!/usr/bin/env bash
set -euo pipefail

ios_dir="$(cd "$(dirname "$0")" && pwd)"
project="$ios_dir/GoodGym.xcodeproj"
mode="${1:-test}"
case "$mode" in
  build|test) ;;
  *) echo "Usage: ios/check-mac.sh [test|build]" >&2; exit 2 ;;
esac
if ! command -v xcodebuild >/dev/null || ! xcrun --find simctl >/dev/null 2>&1; then
  echo "Install Xcode 16 or newer, then select it in Xcode > Settings > Locations." >&2
  exit 1
fi
xcodebuild -version
if [[ "$mode" == build ]]; then
  destination="generic/platform=iOS Simulator"
else
  simulator="${GOODGYM_SIMULATOR_ID:-}"
  if [[ -z "$simulator" ]]; then
    simulator="$(xcrun simctl list devices available -j | /usr/bin/python3 -c '
import json,re,sys
options=[]
for runtime,devices in json.load(sys.stdin)["devices"].items():
    version=re.search(r"SimRuntime\.iOS-(\d+)(?:-(\d+))?",runtime)
    if not version or int(version[1])<17: continue
    for device in devices:
        if device.get("isAvailable",True) and "iPhone" in device["name"]:
            options.append((device["state"]=="Booted",int(version[1]),int(version[2] or 0),device["udid"]))
print(max(options)[-1] if options else "")
')"
  fi
  if [[ -z "$simulator" ]]; then
    echo "Install an iOS 17+ simulator runtime and create an iPhone simulator, or use ios/check-mac.sh build." >&2
    exit 1
  fi
  destination="platform=iOS Simulator,id=$simulator"
fi
xcodebuild -project "$project" -scheme GoodGym -configuration Debug \
  -destination "$destination" CODE_SIGNING_ALLOWED=NO "$mode"
