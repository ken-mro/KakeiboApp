#!/usr/bin/env bash
# Build the Android App Bundle (.aab) that goes to Google Play, from a clean Release build, signed with the
# upload key (the same keystore android-release signs the Drive APK with).
#
#   bash .claude/skills/store-release/scripts/build_aab.sh
#
# Last line: the path of the .aab, to upload in Play Console (or FAIL / NEEDS_PASSWORD with the reason).
# Play App Signing re-signs the app for the phones with Google's key; this key only proves the upload is ours.
#
# Settings are the android-release ones (its SKILL.md, One-time setup): KAKEIBO_KEYSTORE, KAKEIBO_KEY_ALIAS and
# KAKEIBO_CERT_SHA256 from the environment or the "env" of .claude/settings.local.json; the passwords
# KAKEIBO_STORE_PASS / KAKEIBO_KEY_PASS from the environment only, or typed in a terminal. MSBuild reads them
# itself through env:, so they never appear in a command line, a log or this output.
set -euo pipefail
cd "$(dirname "$0")/../../../.."   # the repository root
PY=$(command -v python || command -v python3) || { echo "FAIL: no python or python3 on PATH"; exit 1; }

if [ -f .claude/settings.local.json ]; then
  while IFS= read -r -d '' pair; do
    name=${pair%%=*}
    case "$name" in KAKEIBO_KEYSTORE|KAKEIBO_KEY_ALIAS|KAKEIBO_CERT_SHA256) ;; *) continue ;; esac
    [ -n "${!name:-}" ] || declare -x "$name=${pair#*=}"
  done < <("$PY" -I .claude/skills/android-release/scripts/local_env.py .claude/settings.local.json)
fi
for name in KAKEIBO_KEYSTORE KAKEIBO_KEY_ALIAS KAKEIBO_CERT_SHA256; do
  [ -n "${!name:-}" ] || { echo "FAIL: $name is not set (see the android-release skill's One-time setup)"; exit 1; }
done
posix() { if command -v cygpath > /dev/null; then cygpath -u "$1"; else printf '%s' "$1"; fi; }
windows() { if command -v cygpath > /dev/null; then cygpath -w "$1"; else printf '%s' "$1"; fi; }
KEYSTORE=$(posix "$KAKEIBO_KEYSTORE")
[ -f "$KEYSTORE" ] || { echo "FAIL: KAKEIBO_KEYSTORE does not point to a file"; exit 1; }

# The store build always has the real Syncfusion key, and is a build of a commit (Play keeps every versionCode).
if git diff --quiet HEAD -- Repository/Constants.cs; then
  echo "FAIL: Repository/Constants.cs is the committed version with the dummy key; the store build needs the real key in the working tree"; exit 1
fi
[ -z "$(git status --porcelain --untracked-files=no | grep -v ' Repository/Constants.cs$' || true)" ] \
  || { echo "FAIL: uncommitted changes; commit them first so the bundle is a build of a commit"; exit 1; }

for name in KAKEIBO_STORE_PASS KAKEIBO_KEY_PASS; do
  [ -n "${!name:-}" ] && continue
  if [ "$name" = KAKEIBO_KEY_PASS ] && [ -n "${KAKEIBO_STORE_PASS:-}" ]; then export KAKEIBO_KEY_PASS=$KAKEIBO_STORE_PASS; continue; fi
  if ! { : < /dev/tty; } 2> /dev/null; then
    echo "NEEDS_PASSWORD: KAKEIBO_STORE_PASS is not set and there is no terminal to ask in. Run this script in a terminal so it can ask for the keystore password."; exit 3
  fi
  read -r -s -p "Keystore password for $(basename "$KEYSTORE"): " value < /dev/tty; echo > /dev/tty
  [ -n "$value" ] || { echo "FAIL: no password entered"; exit 1; }
  export "$name=$value"; unset value
done

KEYTOOL=
for candidate in "${JAVA_HOME:-/nonexistent}"/bin/keytool "$(/usr/libexec/java_home 2>/dev/null)/bin/keytool" \
                 "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/keytool" keytool; do
  if "$candidate" -help > /dev/null 2>&1; then KEYTOOL=$candidate; break; fi
done
[ -n "$KEYTOOL" ] || { echo "FAIL: no keytool (a JDK) to check the signature; set JAVA_HOME"; exit 1; }

PACKAGE=$(sed -n 's:.*<ApplicationId>\(.*\)</ApplicationId>.*:\1:p' KakeiboApp.csproj | head -1)
CODE=$(sed -n 's:.*<ApplicationVersion>\(.*\)</ApplicationVersion>.*:\1:p' KakeiboApp.csproj | head -1)
NAME=$(sed -n 's:.*<ApplicationDisplayVersion>\(.*\)</ApplicationDisplayVersion>.*:\1:p' KakeiboApp.csproj | head -1)

# Clean, as for the APK: a build over stale files in obj once crashed at launch (android-release, 2.5).
dotnet build-server shutdown > /dev/null 2>&1 || true
rm -rf obj/Release/net10.0-android bin/Release/net10.0-android
LOG=$(mktemp -t kakeibo-aab.XXXXXX)
trap 'rm -f "$LOG"' EXIT
echo "building ${PACKAGE} ${NAME} (versionCode ${CODE}) as an app bundle, signed with $(basename "$KEYSTORE") ..."
if ! dotnet publish KakeiboApp.csproj -f net10.0-android -c Release \
    -p:AndroidPackageFormat=aab \
    -p:AndroidKeyStore=true \
    -p:AndroidSigningKeyStore="$(windows "$KEYSTORE")" \
    -p:AndroidSigningKeyAlias="$KAKEIBO_KEY_ALIAS" \
    -p:AndroidSigningStorePass=env:KAKEIBO_STORE_PASS \
    -p:AndroidSigningKeyPass=env:KAKEIBO_KEY_PASS \
    > "$LOG" 2>&1; then
  grep -E " error " "$LOG" | grep -v "Constants\.cs" | sort -u | head -20   # an error there may quote the license key
  trap - EXIT
  echo "FAIL: the bundle build failed (full log: $LOG)"; exit 1
fi

AAB=$(ls bin/Release/net10.0-android/publish/*-Signed.aab 2>/dev/null | head -1)
[ -n "$AAB" ] || { echo "FAIL: no signed .aab in bin/Release/net10.0-android/publish"; exit 1; }
DIGEST=$("$KEYTOOL" -printcert -jarfile "$(windows "$AAB")" 2>/dev/null | sed -n 's/^[[:space:]]*SHA256: //p' | head -1 | tr -d ': ' | tr 'A-F' 'a-f')
EXPECTED=$(printf '%s' "$KAKEIBO_CERT_SHA256" | tr -d ': ' | tr 'A-F' 'a-f')
[ -n "$DIGEST" ] || { echo "FAIL: $AAB is not signed"; exit 1; }
[ "$DIGEST" = "$EXPECTED" ] || { echo "FAIL: $AAB is signed with another key (SHA-256 $DIGEST, expected $EXPECTED); Play would refuse it as an upload"; exit 1; }
echo "bundle built: $(du -h "$AAB" | cut -f1), ${PACKAGE} ${NAME} (${CODE}), signed with the upload key (SHA-256 $DIGEST), from $(git rev-parse --short HEAD)"
echo "$(windows "$AAB")"
