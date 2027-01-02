# Release identity and delivery

## Choose the candidate

Use `App/Resources/ReleaseNotes.json` for distributions only. Local builds
and merges don't allocate releases. For a local Debug label use the
gitignored `.plozz-dev-feature` or override it with `PLOZZ_DEV_FEATURE`.

| Field | Meaning |
| --- | --- |
| `version` | Public `YYYY.M.D` matching `releasedAt`. Same-day releases share the date. |
| `marketingVersion` | Explicit Apple version series, not a display override. |
| `build` | Unique `CFBundleVersion`. Keep whole builds as integers and dotted hotfixes as strings. |
| `id` | Padded tag such as `release/051.1` for build `"51.1"`. |

Use `python3 tools/release-notes.py next-version` for a date proposal and
`python3 tools/release-notes.py validate` for catalog consistency. Leave
historical identities intact. Check all platforms in App Store Connect before
choosing a build number. Build numbers are global. Apple versions and
dates advance separately for Mac and the iOS/tvOS pair, even when only
one platform has notes. For paired betas the Apple series must still
be open on both platforms. If either has approved that or a newer version,
get a newer one approved for both. A build bump can't reopen a series.

Use viewer-facing language, not internal provider names or commit subjects.
Unscoped notes cover tvOS and iOS/iPadOS. Scope individual items with
`"platforms": ["tvOS"]` or `["iOS"]`. For a Mac-only build use `["macOS"]`
on every item. For a Mac companion to a published paired build, preserve
its ID, date, paired notes and `marketingVersion`. Add `macMarketingVersion`
for the distinct Mac series and scope the Mac items explicitly. Use
`--platform macOS` for identity and validation. The original tag stays fixed;
`<id>-mac` pins the Mac source and both downloads attach to the original release.
Omit `featuredContent` unless the update needs
the typed `discord` card. Don't inject URLs or markup.

Export `PLOZZ_RELEASE_ID` with the selected catalog ID. Review the exact rendering
for each target (`PLATFORM` is `tvOS`, `iOS` or `macOS`):

```sh
python3 tools/release-notes.py render --release-id "$PLOZZ_RELEASE_ID" --platform "$PLATFORM" \
  --empty-text "No changes for this platform in this build."
```

The fallback is for paired TestFlight only. Author both platforms' notes
for the App Store.

## Build and distribute

Freeze the clean committed candidate and follow the [distribution checks](testing-policy.md#landing-and-distribution).
Require explicit maintainer authorization for the intended distribution
and approved notes for that exact revision, version, build and platforms.
Reassess changes before shipping. Keep signing and API credentials local.

Use `fastlane build --env fastlane` for a local archive. Run only the
authorized distribution lane:

| Command | Effect |
| --- | --- |
| `fastlane beta --env fastlane` | Paired TestFlight upload and external distribution request. |
| `fastlane beta platform:macos --env fastlane` | Apple silicon TestFlight **and immediately public** Intel and Apple silicon [Direct downloads](#direct-mac-downloads). Feeds are separate. |
| `fastlane release --env fastlane` | Paired App Store version records, binaries, notes and queued screenshots. Does not submit for review. |

Beta requires existing platform history on `com.thatcube.Plozz` and the
`Plozz External` group. Add macOS to that record before the first Mac beta.
Beta reads Store versions but must never edit them.

`fastlane/testflight_pipeline.rb` checks exported identities before upload;
`tools/validate-mac-package.py` checks Mac signing and entitlements. Verify
the canonical iOS app and `com.thatcube.Plozz.Widgets` signatures and
embedded profiles both grant `group.com.thatcube.Plozz`. Keep host iCloud
and push entitlements off widgets. Match extension and app versions/builds.

A TestFlight archive can ship unchanged on the Store. `PlozzReleaseChannel`
identifies the archive, not the installation. Use the receipt or verified
StoreKit transaction. Default to production on uncertainty without refreshing
the receipt, carrying over a prior channel or changing crash-reporting consent.

## Verify and recover

Check `.build/testflight-uploads/` and App Store Connect per platform.
Report upload, processing, beta review and external availability separately.
After a partial or uncertain result reconcile the existing identity before
retrying. Never blindly repeat uploads, bump the build or overwrite tags.
GitHub releases stay prereleases until [Store sync](../.github/workflows/app-store-releases.yml)
verifies live Apple builds. Don't infer delivery from a tag or **Latest**.

For screenshot failure inspect App Store Connect and the journal under
`${XDG_STATE_HOME:-~/.local/state}/plozz/app-store-screenshots/`. Resume
only the metadata step with `fastlane apply_queued_screenshots --env fastlane`
and the uploaded release ID. Never withdraw a submission or delete receipts.
`fastlane/screenshot_queue.rb` requires a new queue ID for changed manifests.

## Direct Mac downloads

Keep Sparkle out of Apple builds. Preserve its pinned checksum and license.
Use the existing backed-up Keychain identity `com.thatcube.Plozz.Direct`;
never regenerate it for an update. Keep the Direct sandbox and widget group
separate. Associate the Direct App ID with `iCloud.com.thatcube.Plozz` and
enable push **before** issuing the Developer ID profile. Install it and set
`PLOZZ_DIRECT_PROFILE` to the current file. Only the host gets production
CloudKit, the shared key-value store and push, never Sparkle helpers.

Use `tools/build-mac-direct.sh arm64 --verify-cloud` and repeat with `x86_64`
to check signing. Never publish test builds or disposable-key feeds. Verify
live sync separately with a fresh opt-in on a dedicated test account. Check
profiles, memberships and supported sign-ins without resetting cloud data.

1. Reuse the Mac notes unless `App/Resources/Direct/ReleaseNotes.json` needs
   an identity-matched override. For GitHub-only recovery inspect the release
   and local outputs first. From the exact Apple tag, export `PLOZZ_BUILD_NUMBER`.
   For notarization export `PLOZZ_NOTARY_PROFILE` or use the team API key.
   Run `tools/build-mac-direct.sh arm64 --distribution` and repeat for
   `x86_64` as needed, serially. Keep the stapled images and signed feeds.
2. `fastlane beta platform:macos` attaches both DMGs, `.sha256` files, and
   signed `arm64.xml` / `x86_64.xml` feeds to the Mac GitHub prerelease.
   For manual recovery attach only missing assets and link exact verified
   assets in the README, not `/releases/latest`.
3. [Store sync](../.github/workflows/app-store-releases.yml) runs
   `tools/sync-mac-updates.py --apply` after release publication and hourly.
   Once App Store Connect confirms external Mac beta availability, it verifies
   the attached `arm64.xml` and `x86_64.xml` Ed25519 signatures and DMG
   metadata, copies them unchanged to `docs/mac-updates/`, updates the README
   links on `main`, and verifies the live raw feeds. Keep the last working
   feeds on failure.
