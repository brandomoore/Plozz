# Install a second copy of Plozz

Use `--branded` for local testing alongside the regular app. Use a first-run
case for iCloud onboarding or restoration. Neither requires uninstalling Plozz.

## Local only

Back up edits to `App/Resources/Info.plist` and `App/PlozziOS/Info.plist` first.
Both wrappers check out those files on exit, even after a failed branded build.
Choose one authorized CoreDevice ID. Add `--build-only` to skip installation.

```sh
PLOZZ_TV_ID="${DEVICE:?}" tools/deploy-tv.sh --branded
PLOZZ_IPAD_CORE_ID="${DEVICE:?}" tools/deploy-ios.sh --ipad --branded
PLOZZ_IPHONE_CORE_ID="${DEVICE:?}" tools/deploy-ios.sh --iphone --branded
```

Check the printed bundle ID. Branch names normalize to at most 24 characters,
so two branches can update the same app. On Apple TV, `--branded=preview`
deliberately reuses one installation across branches.

Sign in separately. The stripped entitlements exclude iCloud and shared
Top Shelf or widget data. Don't test CarPlay, universal links or tvOS household
Keychain sharing here. Check the entitlement before constructing a CloudKit
container: `CKContainer(identifier:)` can trap before any throwing call.

## First run with iCloud

Use `--new` for empty state. For a second device in that test household,
set `CASE` to the printed UUID and keep `.build/first-run/$CASE/case.json`.

```sh
tools/first-run.sh --new --platform tvos --device "${TV_CORE_DEVICE_ID:?}"
tools/first-run.sh --case "${CASE:?}" --platform ios --device "${PHONE_CORE_DEVICE_ID:?}"
```

Omit `--device` to build and verify without installing. The verifier also
requires configured TMDb, TVDB and Trakt integrations.
Xcode supplies provisioning by default;
`--provisioning api` uses `ASC_KEY_PATH`, `ASC_KEY_ID` and `ASC_ISSUER_ID`.
Don't strip iCloud or substitute the regular container to get past a failure.

If automatic provisioning fails for an existing test App ID, install its
Apple development profile for each platform in Xcode. Each must cover the
target device and the dedicated first-run container. Use the profile UUID,
not the device ID, with the matching case:

```sh
tools/first-run.sh --case "$CASE" --platform tvos --profile "$TV_PROFILE_UUID"
tools/first-run.sh --case "$CASE" --platform ios --profile "$IPAD_PROFILE_UUID"
```

This signs the host without requesting provisioning updates. The extension
still needs its own eligible local profile. The runner verifies the embedded
profile and both signed bundles. An installed profile can identify a case
when the local manifest is missing, but cannot create an empty case.

On the first device, check `first-run-cloud.json` beside the sync ledger in
`PlozzSync`. Match the case and `iCloud.com.thatcube.Plozz.FirstRun`. An empty
cloud check needs `fetchSucceeded: true` and `recordsBeforeInitialPublish: 0`.
Signing alone doesn't prove a fetch. A reused case can already contain records.

## Installation limits

Check the receipt in `.build/device-installs/`. An unchanged build number
doesn't confirm a forced replacement after a lost reply. Keep retries inside
the installer: `PLOZZ_INSTALL_ATTEMPTS` allows 1–5 attempts (default 3),
`PLOZZ_INSTALL_TIMEOUT` allows 1–600 seconds each (default 180), and optional
`PLOZZ_DEPLOY_INSTALL_DEADLINE` caps the whole operation at 1–7200 seconds.
