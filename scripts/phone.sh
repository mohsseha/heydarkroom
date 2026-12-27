#!/bin/zsh
# Puts HeyDarkroom on the iPhone that is plugged in (or on the same Wi-Fi and already paired).
#   scripts/phone.sh <TEAM> [APP ID]      TEAM is the 10-letter team ID. APP ID is your own, e.g. com.example.heydarkroom: Apple gives each one to a single team.
# First: Xcode > Settings > Accounts, sign in. With a free account the app stops after 7 days; run this again to renew it.
set -u
cd ${0:A:h:h}
team=${1:-}
[[ $team =~ '^[A-Z0-9]{10}$' ]] || { print "Say which team, e.g.: scripts/phone.sh ABCDE12345"; exit 2; }
own=(); [[ -n ${2:-} ]] && own=(PRODUCT_BUNDLE_IDENTIFIER=$2)

list=$(mktemp)
xcrun devicectl list devices --json-output $list >/dev/null 2>&1
phone=$(python3 -I - $list <<'PY'
import json, sys
try: devices = json.load(open(sys.argv[1]))["result"]["devices"]
except Exception: devices = []
for d in devices:
    hw = d.get("hardwareProperties", {})
    if hw.get("reality") == "physical" and hw.get("deviceType") == "iPhone" and d.get("connectionProperties", {}).get("pairingState") == "paired":
        print(hw.get("udid", "")); break
PY
)
[[ -n $phone ]] || { print "No iPhone found. Plug it in, unlock it, and tap Trust."; exit 1; }

print "Building…"
mkdir -p .build; log=.build/phone.log
if ! xcodebuild -project app/HeyDarkroom.xcodeproj -scheme HeyDarkroom -configuration Release -destination "id=$phone" \
     -derivedDataPath .build/xcode -allowProvisioningUpdates DEVELOPMENT_TEAM=$team $own build > $log 2>&1; then
  if grep -q "No Accounts" $log; then print "Xcode has no Apple account. Open Xcode > Settings > Accounts, sign in, and run this again."
  elif grep -qiE "maximum number of|device limit" $log; then print "Apple says this team's device list is full. Use another Apple account."
  else grep "error:" $log | sort -u | cut -c1-300; fi
  print "Everything Xcode said: $PWD/$log"; exit 1
fi
print "Installing…"
xcrun devicectl device install app --device $phone .build/xcode/Build/Products/Release-iphoneos/HeyDarkroom.app || exit 1
print "Done. If the phone says Untrusted Developer: Settings > General > VPN & Device Management > trust it."
