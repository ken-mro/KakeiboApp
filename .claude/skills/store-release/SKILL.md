---
name: store-release
description: Build KakeiboApp for the stores - the Android App Bundle (.aab) for Google Play and the signed .ipa for the App Store - check them, and walk the user through what only they can do in Play Console and App Store Connect (accounts, agreements, listing, review). Use when the user wants to publish or update the app on Google Play or the App Store ("Play ストアに出したい", "App Store に公開", "AAB を作って", "IPA を作って", "TestFlight に上げて", "ストアの審査に出す"). The Google Drive APK is the android-release skill.
---

# Release to Google Play and the App Store

The store pages, answers to the stores' questions and listing texts are in `docs/ANDROID_RELEASE.md` and
`docs/IOS_RELEASE.md`; the images in `docs/store/`. Read the doc for the store at hand first.

**What Claude does not do**: create the developer accounts, pay their fees, accept agreements, sign in
to Play Console or App Store Connect for the user, enter passwords or verification codes, or press the
final "submit for review" / "release" without the user's yes in chat. Those are the user's; tell them
the exact screen and what to put in (from the docs).

## Before a store build

- Work from the merged `master` (`git checkout master && git pull --ff-only`).
- `Repository/Constants.cs` must hold the real Syncfusion key in the working tree (never stage it).
- **Raise the version** when the store already has this build number: both stores refuse the same
  versionCode / CFBundleVersion twice. `python3 -I .claude/skills/android-release/scripts/bump_version.py`
  (both platforms share it), committed and shipped with `/ship-pr` when the user asked for a release.
- Check the build on the Android emulator first as android-release stage 1 does (`release_check.sh` with
  the APK): the bundle is the same code.

## Google Play

```bash
bash .claude/skills/store-release/scripts/build_aab.sh
```

A clean Release build as an .aab, signed with the upload key (the android-release keystore, same
settings and password handling), checked against `KAKEIBO_CERT_SHA256`. Last line: the .aab's path.
The user uploads it in Play Console (testing track or production). Claude in Chrome can upload it too, though
`file_upload` takes at most ~10 MB per call: `split -b 7000000` the .aab into `bin/aabparts/` (ignored), add a
plain `<input type=file>` to the release page with JS that keeps each chosen file, upload the parts to it one call
each, join them into one `File` in the page, check its SHA-256 against `shasum -a 256`, and put it into Play's
`input[accept=".aab"]` with a `DataTransfer` and a `change` event. (A fetch from localhost is blocked by the page.) A new personal developer account
must run a closed test with 12 testers for 14 days before production (docs/ANDROID_RELEASE.md).

## App Store

```bash
bash .claude/skills/store-release/scripts/build_ipa.sh [--upload]
```

Needs the Apple Distribution certificate and the "KakeiboApp App Store" profile installed (docs,
最初の1回だけ). It checks the profile, builds, and checks the bundle ID, versions and distribution
signature inside the .ipa. `--upload` sends it with altool when the user has set up an App Store
Connect API key (`KAKEIBO_ASC_KEY_ID`, `KAKEIBO_ASC_ISSUER_ID`, the .p8 in
`~/.appstoreconnect/private_keys/`); otherwise the user drags the .ipa into Transporter.
It builds with the Xcode in `KAKEIBO_XCODE` (default `/Applications/Xcode.app`) and refuses an iOS SDK below
27.1: built with 27.0, the app leaves a black strip beside the iPhone Duo's vertical bar. .NET for iOS asks for
Xcode 27.0, so the script turns that check off (`-p:ValidateXcodeVersion=false`).

## Screenshots

The store images in `docs/store/` were taken with sample data, never the user's records:

- `scratchpad` seed: a console project referencing `KakeiboApp.csproj` (net10.0) writes `KakeiboApp.db3` with the
  app's own `*Data` tables through sqlite-net (the app's defaults).
- Android (emulator, Debug build): back up the app's data as `release_check.sh` does, push the db to
  `files/` and `LastSeenGuideVersion` = the current version into `shared_prefs` (so the guide does not
  open), set the date (`adb root`, `auto_time 0`, `date`) to mid-month and the demo status bar; put
  everything back after (`--restore`, `auto_time 1`, demo `exit`). Never press BACK: it leaves the app
  and shows the user's other apps.
- iOS simulator: the db goes to the app container's `Documents/`, the preference with
  `xcrun simctl spawn <udid> defaults write com.kenmro.kakeiboapp LastSeenGuideVersion <version>`,
  `simctl status_bar override --time 9:41`, `simctl io screenshot`. App Store Connect asks for the iPhone 6.1"/6.3"
  size (1206×2622 or 1179×2556), which the iPhone 17 simulator gives as is (not the Pro Max: 1320×2868 is refused); the app is iPhone-only, so no iPad screenshots. Moving between screens needs taps, which
  only work in an attended session (the simulator tool) or by the user (⌘S in the simulator).

## Report

The file built (path, size, version, signer), what the user has to do next in the console, and
anything not checked (an .ipa is never run by this flow: TestFlight on a real iPhone is the check).
