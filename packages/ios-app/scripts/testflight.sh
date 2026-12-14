#!/usr/bin/env bash
# Archive AgentSwitch for the App Store and upload it to App Store Connect, for TestFlight (docs/app-v0.md §5).
#
#   TEAM=ABCDE12345 scripts/testflight.sh
#   TEAM=ABCDE12345 BUILD=26 scripts/testflight.sh          # a build number other than project.yml's
#   TEAM=ABCDE12345 UPLOAD=NO scripts/testflight.sh         # archive and export an .ipa only (build/testflight/)
#
# Needs: a paid Apple Developer team (TEAM, its 10-character ID: developer.apple.com › Membership) whose Apple ID is
# in Xcode › Settings › Accounts with the Admin or App Manager role, and the app in App Store Connect (App › ＋ New App)
# with the same bundle id. Xcode makes what signing needs (the distribution certificate, the App IDs and the app
# group, the profiles) the first time; the Keychain may ask once to let codesign use the new key.
#
# Every upload of one version needs a build number of its own: project.yml's CURRENT_PROJECT_VERSION goes up with each
# release; a second upload of the same release takes BUILD=<a higher one>.
set -euo pipefail
cd "$(dirname "$0")/.."

: "${TEAM:?set TEAM to your paid Apple developer team ID (developer.apple.com › Membership)}"
BUNDLE_ID="${BUNDLE_ID:-com.agentswitch.ios}"
OUT="build/testflight"
ARCHIVE="$OUT/AgentSwitch.xcarchive"
LOG="$OUT/xcodebuild.log"
UPLOAD="${UPLOAD:-YES}"
rm -rf "$OUT"
mkdir -p "$OUT"

extra=()
[ -z "${BUILD:-}" ] || extra+=(CURRENT_PROJECT_VERSION="$BUILD")

hints() {
  grep -q "No Account for Team\|No accounts" "$LOG" && echo "→ add the team's Apple ID in Xcode › Settings › Accounts first" >&2
  grep -q "Unable to log in with account\|were rejected" "$LOG" && echo "→ Xcode's Apple ID session expired: Xcode › Settings › Accounts › select it and sign in again" >&2
  grep -q "is not available\|cannot be registered" "$LOG" && echo "→ the bundle id is taken; rerun with BUNDLE_ID=com.<yourname>.agentswitch (and create the app with that id)" >&2
  grep -qi "no suitable application records\|Cannot determine the Apple ID from Bundle ID" "$LOG" && echo "→ create the app in App Store Connect (App › ＋ New App) with bundle id $BUNDLE_ID first" >&2
  grep -qi "bundle version must be higher\|has already been used" "$LOG" && echo "→ this build number was uploaded already; rerun with BUILD=<a higher number>" >&2
  true
}

xcodegen generate --quiet
echo "archiving: team $TEAM  bundle id $BUNDLE_ID${BUILD:+  build $BUILD}"
set +e
xcodebuild -project AgentSwitch.xcodeproj -scheme AgentSwitch -configuration Release \
  -destination "generic/platform=iOS" -archivePath "$ARCHIVE" -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" PROVISIONING_PROFILE_SPECIFIER= \
  APP_BUNDLE_ID="$BUNDLE_ID" USE_APP_GROUP=YES ${extra[@]+"${extra[@]}"} archive >"$LOG" 2>&1
status=$?
set -e
grep -E "error:|\*\* ARCHIVE" "$LOG" || true
[[ $status -eq 0 ]] || { echo "archive failed; full log: $LOG" >&2; hints; exit $status; }

# Signed again for the App Store (Xcode's own distribution certificate and profiles), then uploaded or written out.
OPTIONS="$OUT/ExportOptions.plist"
destination=upload
[[ "$UPLOAD" == "YES" ]] || destination=export
cat >"$OPTIONS" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key><string>app-store-connect</string>
	<key>destination</key><string>$destination</string>
	<key>teamID</key><string>$TEAM</string>
	<key>signingStyle</key><string>automatic</string>
	<key>uploadSymbols</key><true/>
	<key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
EOF
if [[ "$destination" == upload ]]; then echo "exporting and uploading to App Store Connect"; else echo "exporting"; fi
set +e
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$OUT/export" -exportOptionsPlist "$OPTIONS" \
  -allowProvisioningUpdates >>"$LOG" 2>&1
status=$?
set -e
grep -E "error:|\*\* EXPORT|Upload succeeded|Uploaded" "$LOG" || true
[[ $status -eq 0 ]] || { echo "export failed; full log: $LOG" >&2; hints; exit $status; }
if [[ "$UPLOAD" == "YES" ]]; then
  echo "uploaded. App Store Connect processes it for a few minutes to half an hour; then it is in TestFlight (App › TestFlight) for the internal testers."
else
  echo "exported: $OUT/export"
fi
