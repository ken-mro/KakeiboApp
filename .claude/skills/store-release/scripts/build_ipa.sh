#!/usr/bin/env bash
# Build the signed .ipa for the App Store (macOS only), and optionally upload it to App Store Connect.
#
#   bash .claude/skills/store-release/scripts/build_ipa.sh            # build and check
#   bash .claude/skills/store-release/scripts/build_ipa.sh --upload   # then upload with altool
#
# Last line: the path of the .ipa (or FAIL with the reason).
# Needs, once (docs/IOS_RELEASE.md, 最初の1回だけ): the "Apple Distribution" certificate in the keychain, and the
# App Store provisioning profile for com.kenmro.kakeiboapp installed. Its name is KAKEIBO_IOS_PROFILE, by default
# "KakeiboApp App Store".
# --upload uses an App Store Connect API key the user created and put in ~/.appstoreconnect/private_keys/
# (AuthKey_<id>.p8), named by KAKEIBO_ASC_KEY_ID and KAKEIBO_ASC_ISSUER_ID in the environment or the "env" of
# .claude/settings.local.json. Without them, upload the .ipa with Transporter instead.
# Xcode: the one named by KAKEIBO_XCODE, by default /Applications/Xcode.app. The iPhone Duo uses its whole screen
# only for an app built with the iOS 27.1 SDK or later (with 27.0 it keeps a black strip beside the vertical bar),
# so the build needs Xcode 27.1 or later even while .NET for iOS asks for 27.0; the version check is turned off.
set -euo pipefail
cd "$(dirname "$0")/../../../.."
[ "$(uname)" = Darwin ] || { echo "FAIL: the iOS build needs a Mac"; exit 1; }
UPLOAD=false
for arg in "$@"; do case "$arg" in --upload) UPLOAD=true ;; *) echo "FAIL: unknown argument $arg (--upload)"; exit 1 ;; esac; done

setting() {   # a non-secret value from the environment, else from settings.local.json
  local v; v=$(printenv "$1" || true)
  if [ -z "$v" ] && [ -f .claude/settings.local.json ]; then
    v=$(python3 -I -c 'import json,sys; print((json.load(open(sys.argv[1],encoding="utf-8-sig")).get("env") or {}).get(sys.argv[2],""))' .claude/settings.local.json "$1")
  fi
  printf '%s' "$v"
}
PROFILE=$(setting KAKEIBO_IOS_PROFILE); PROFILE=${PROFILE:-KakeiboApp App Store}
BUNDLE=com.kenmro.kakeiboapp
XCODE=$(setting KAKEIBO_XCODE); XCODE=${XCODE:-/Applications/Xcode.app}
[ -d "$XCODE/Contents/Developer" ] || { echo "FAIL: no Xcode at $XCODE (set KAKEIBO_XCODE)"; exit 1; }
export DEVELOPER_DIR="$XCODE/Contents/Developer"
SDK=$(xcrun --sdk iphoneos --show-sdk-version)
# Compared as major*100+minor, so 27.10 would not count as below 27.2.
[ "$(printf '%s' "$SDK" | awk -F. '{print $1*100+$2}')" -ge 2701 ] \
  || { echo "FAIL: $XCODE has the iOS $SDK SDK; the iPhone Duo needs an app built with 27.1 or later (set KAKEIBO_XCODE)"; exit 1; }

if git diff --quiet HEAD -- Repository/Constants.cs; then
  echo "FAIL: Repository/Constants.cs is the committed version with the dummy key; the store build needs the real key in the working tree"; exit 1
fi
[ -z "$(git status --porcelain --untracked-files=no | grep -v ' Repository/Constants.cs$' || true)" ] \
  || { echo "FAIL: uncommitted changes; commit them first so the build is a build of a commit"; exit 1; }
security find-identity -v -p codesigning | grep -q '"Apple Distribution' \
  || { echo "FAIL: no Apple Distribution certificate in the keychain (docs/IOS_RELEASE.md)"; exit 1; }

# The profile: installed, for this bundle ID, for the App Store (no devices listed), and not expired.
found=
for f in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"/*.mobileprovision "$HOME/Library/MobileDevice/Provisioning Profiles"/*.mobileprovision; do
  [ -f "$f" ] || continue
  plist=$(security cms -D -i "$f" 2>/dev/null) || continue
  name=$(/usr/libexec/PlistBuddy -c 'Print :Name' /dev/stdin <<< "$plist" 2>/dev/null || true)
  [ "$name" = "$PROFILE" ] || continue
  appid=$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:application-identifier' /dev/stdin <<< "$plist")
  [ "${appid#*.}" = "$BUNDLE" ] || { echo "FAIL: the profile \"$PROFILE\" is for ${appid#*.}, not $BUNDLE"; exit 1; }
  ! /usr/libexec/PlistBuddy -c 'Print :ProvisionedDevices' /dev/stdin <<< "$plist" > /dev/null 2>&1 \
    || { echo "FAIL: the profile \"$PROFILE\" lists devices (Ad Hoc or Development); the App Store needs an \"App Store Connect\" profile"; exit 1; }
  expires=$(/usr/libexec/PlistBuddy -c 'Print :ExpirationDate' /dev/stdin <<< "$plist")
  [ "$(date -j -f '%a %b %d %T %Z %Y' "$expires" +%s 2>/dev/null || echo 0)" -gt "$(date +%s)" ] \
    || { echo "FAIL: the profile \"$PROFILE\" has expired ($expires); make a new one"; exit 1; }
  found=$f; break
done
[ -n "$found" ] || { echo "FAIL: no provisioning profile named \"$PROFILE\" is installed (docs/IOS_RELEASE.md, 最初の1回だけ)"; exit 1; }

CODE=$(sed -n 's:.*<ApplicationVersion>\(.*\)</ApplicationVersion>.*:\1:p' KakeiboApp.csproj | head -1)
NAME=$(sed -n 's:.*<ApplicationDisplayVersion>\(.*\)</ApplicationDisplayVersion>.*:\1:p' KakeiboApp.csproj | head -1)
dotnet build-server shutdown > /dev/null 2>&1 || true
rm -rf obj/Release/net10.0-ios bin/Release/net10.0-ios
LOG=$(mktemp -t kakeibo-ipa.XXXXXX)
trap 'rm -f "$LOG"' EXIT
echo "building $BUNDLE $NAME ($CODE) for the App Store with the profile \"$PROFILE\" and the iOS $SDK SDK ..."
if ! dotnet publish KakeiboApp.csproj -f net10.0-ios -c Release -p:CodesignProvision="$PROFILE" -p:ValidateXcodeVersion=false > "$LOG" 2>&1; then
  grep -E " error " "$LOG" | grep -v "Constants\.cs" | sort -u | head -20
  trap - EXIT
  echo "FAIL: the iOS build failed (full log: $LOG)"; exit 1
fi
IPA=$(ls bin/Release/net10.0-ios/ios-arm64/publish/*.ipa 2>/dev/null | head -1)
[ -n "$IPA" ] || { echo "FAIL: no .ipa in bin/Release/net10.0-ios/ios-arm64/publish"; exit 1; }

# What is inside: the bundle ID, the versions and a distribution signature.
TMP=$(mktemp -d); trap 'rm -f "$LOG"; rm -rf "$TMP"' EXIT
unzip -q "$IPA" 'Payload/*' -d "$TMP"
APP=$(ls -d "$TMP"/Payload/*.app | head -1)
info() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Info.plist"; }
[ "$(info CFBundleIdentifier)" = "$BUNDLE" ] || { echo "FAIL: the .ipa is $(info CFBundleIdentifier), not $BUNDLE"; exit 1; }
[ "$(info DTSDKName)" = "iphoneos$SDK" ] || { echo "FAIL: the .ipa was built with $(info DTSDKName), not iphoneos$SDK"; exit 1; }
[ "$(info CFBundleVersion)" = "$CODE" ] && [ "$(info CFBundleShortVersionString)" = "$NAME" ] \
  || { echo "FAIL: the .ipa is $(info CFBundleShortVersionString) ($(info CFBundleVersion)), not $NAME ($CODE)"; exit 1; }
# Read whole, then searched: grep -q stops reading early, and pipefail would count codesign's broken pipe as a failure.
SIGNATURE=$(codesign -dvv "$APP" 2>&1 || true)
case "$SIGNATURE" in *"Authority=Apple Distribution"*) ;; *) echo "FAIL: the .ipa is not signed for distribution"; exit 1 ;; esac
echo "ipa built: $(du -h "$IPA" | cut -f1), $BUNDLE $NAME ($CODE), iOS $SDK SDK, from $(git rev-parse --short HEAD)"

if [ "$UPLOAD" = true ]; then
  KEY_ID=$(setting KAKEIBO_ASC_KEY_ID); ISSUER=$(setting KAKEIBO_ASC_ISSUER_ID)
  [ -n "$KEY_ID" ] && [ -n "$ISSUER" ] || { echo "FAIL: KAKEIBO_ASC_KEY_ID / KAKEIBO_ASC_ISSUER_ID are not set; upload $IPA with Transporter"; exit 1; }
  ls "$HOME/.appstoreconnect/private_keys/AuthKey_$KEY_ID.p8" > /dev/null 2>&1 \
    || { echo "FAIL: ~/.appstoreconnect/private_keys/AuthKey_$KEY_ID.p8 is not there; upload $IPA with Transporter"; exit 1; }
  if ! OUTPUT=$(xcrun altool --upload-app --type ios --file "$IPA" --apiKey "$KEY_ID" --apiIssuer "$ISSUER" 2>&1); then
    printf '%s\n' "$OUTPUT" | tail -8; echo "FAIL: the upload failed"; exit 1
  fi
  echo "uploaded: it shows in App Store Connect, TestFlight, after processing (minutes to an hour)"
fi
echo "$IPA"
