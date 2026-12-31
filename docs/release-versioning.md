# Release identity and delivery

Plozz has three distinct version values:

| Value | Example | Purpose |
| --- | --- | --- |
| Public release `version` | `2026.9.29` | Release date shown in About and update history |
| Apple `marketingVersion` | `2026.9.25` | `CFBundleShortVersionString` and App Store Connect's version series |
| `build` | `51` or `"51.1"` | `CFBundleVersion`, selected above existing TestFlight builds across all platforms |

Keep the familiar date-and-build identity: **2026.9.29 (45)**. About retains
its separate Version and Build fields; tester notes and GitHub release titles
combine them. Never append a daily revision such as `.1` to the date.
Multiple releases on the same day share the date and have different build numbers.

Hotfix builds may append one or two numeric components, such as **51.1** or
**51.1.1**. Store dotted builds as JSON strings; historical whole-number builds
remain integers. Components sort numerically: `51 < 51.1 < 51.2 < 51.10 < 52`.
Use no leading zeros in build values. The first component is 1–9999 and later
components are 0–99. Trailing zero components are numerically equivalent, so
`51.1` and `51.1.0` cannot identify separate releases.

For paired iOS/tvOS delivery, keep Apple's existing version series only while it is open on **both** platforms.
Compare the proposed Apple version with each platform's approved App Store
versions before choosing an incremental release. An available TestFlight build
does not mean Apple still accepts uploads for that version. If either platform
has already approved it or a newer version, select and approve a newer Apple
version for both. A higher build number alone cannot reopen a version.
The beta lane checks App Store records before archiving and again before either
upload. It stops on missing platform history and never edits App Store records.
Apple says later external-testing builds of the same version **might not** need
full review; this is not a guarantee. The beta lane still submits required review.
See [Apple's external-testing guidance](https://developer.apple.com/help/app-store-connect/test-a-beta-version/invite-external-testers/).
An App Store release may require a new Apple version even when a TestFlight
update does not.

A TestFlight archive can ship unchanged on the App Store. `PlozzReleaseChannel`
identifies the archive lane, not the install. On iOS/iPadOS and tvOS, Plozz
uses the installed receipt, or, for a distribution archive without a recognized
receipt, the environment of a verified StoreKit app transaction. If StoreKit
cannot establish the channel within one second, that launch uses production
behavior, including on an offline tester's device. The app never requests a
receipt refresh or carries a previous install's channel into a new launch.
Changing channels does not change the user's crash-reporting consent.

## Prepare an explicitly selected release

`App/Resources/ReleaseNotes.json` owns release identity and approved notes.
Historical three-part `version` entries remain unchanged and also supply their
Apple version. New entries use `YYYY.M.D` and an explicit three-part
`marketingVersion`. The public date matches `releasedAt`; build numbers uniquely
identify releases and order same-day updates. History continues to group notes
by public date, while startup announcements track unseen release IDs/builds.
An older Apple version can receive a later-dated App Store hotfix. Keep its
original notes in build order. Build numbers are global, but Apple versions
and their public dates are ordered independently for Mac and the paired
iOS/tvOS releases. Notes for just iOS or just tvOS still use the paired version.

```sh
# Read-only date proposal; never allocates a build or modifies the catalog.
python3 tools/release-notes.py next-version

# Inspect the stable local Apple version; public release fields are empty.
python3 tools/release-notes.py identity

# After authoring/reviewing and committing the actual release entry:
python3 tools/release-notes.py identity --release-id release/045 --build 45
python3 tools/release-notes.py validate --release-id release/045 --version 2026.9.25 --build 45
python3 tools/release-notes.py render --release-id release/045 --platform tvOS
python3 tools/release-notes.py render --release-id release/045 --platform iOS
```

The example ID/build above is illustrative, not an existing approved release.
Check existing builds in App Store Connect before selecting the next build.
Each intended distribution gets its own entry, notes, and build number. Retries
reuse that exact identity; Git pushes and local builds do not allocate releases.
Do not add a new entry merely to compile or merge code.
The distribution lane uses the selected catalog build verbatim and rejects
collisions or older values on iOS, tvOS or macOS within the Apple version series.
An archive without a selected release defaults to the next whole-number build.

Platform-specific notes use `{"text": "...", "platforms": ["tvOS"]}`, `["iOS"]` or
`["macOS"]`. Unscoped items apply to iOS and tvOS, not to native Mac.
New-format rendered notes begin with the public
Plozz date and build so testers can identify the release even while TestFlight's
Apple version is unchanged. For an empty platform, review the beta lane's exact fallback:

```sh
python3 tools/release-notes.py render --release-id release/045 --platform iOS \
  --empty-text "No changes for this platform in this build."
```

A release can opt into an in-app update-dialog card with
`"featuredContent": "discord"`. It reuses the Settings community artwork, with a
scannable QR card on TV and a join button without a QR code on mobile. The card appears
above the notes only when that exact release is the current unseen update; it
does not recur on later releases, even when the user skipped the featured build.
Dismissal and the startup preference retain their existing behavior. Historical
notes and TestFlight text remain text-only. Omit the field for ordinary releases;
future card types need an explicit typed model case and renderer, not arbitrary
catalog markup or URLs.

## Build and distribute

Use the documented local signing/API configuration; never commit credentials.
Builds retain a shared Apple build lease and platform-private package workspaces.
Follow the risk-based TestFlight procedure in [testing-policy.md](testing-policy.md):
freeze the candidate, reuse relevant evidence, and run only justified additional
tests. Distribution archives provide build/signing evidence; a full test sweep
and separate Debug builds are not automatic release prerequisites.

```sh
# Local archive only; not upload permission.
fastlane build --env fastlane

# Only after explicit distribution permission and release-note approval:
PLOZZ_RELEASE_ID=release/045 fastlane beta --env fastlane

# Separate App Store upload; does not automatically submit App Store review.
PLOZZ_RELEASE_ID=release/045 fastlane release --env fastlane
```

### Direct Mac downloads

Use `tools/build-mac-direct.sh arm64` or `tools/build-mac-direct.sh x86_64`
for a local test. Each builds a sandboxed app and widget, creates a DMG and
verifies the DMG and appcast signatures using a disposable test key. These
ad-hoc builds and `example.invalid` feeds are **not for publication**.
The script restores the normal Xcode project after building. Only the
direct project links [Sparkle](https://sparkle-project.org/); the Mac App
Store and TestFlight use Apple's updater. Keep the pinned archive checksum
and Sparkle license in sync when upgrading.

The direct app uses `com.thatcube.Plozz.Direct` and a separate widget group.
It keeps the original Intel sandbox, not the Store sandbox. Builds 80 and 80.1
shipped without iCloud. Future Developer ID builds require the same production
CloudKit container and key-value store as the Apple app, and production push.
Only the host receives those entitlements; the widget and Sparkle helpers
do not. The DMGs still omit private service configuration. Intel build 80
predates the updater and needs one manual replacement. Do not replace its
assets or publish an Apple silicon build with its Intel-only notes.

**Provisioning:** In Apple Developer, associate the explicit Direct App ID
with the existing `iCloud.com.thatcube.Plozz` container and enable push.
Do not create a Direct-specific container. Generate a Developer ID provisioning
profile for the signing certificate **after** the association. Install it in
Xcode and set `PLOZZ_DIRECT_PROFILE` to the installed `.provisionprofile` path
or link it at `~/.config/plozz/mac-direct.provisionprofile`. Keep it outside Git.
On renewal, update the link. An expired profile can prevent launch.

Run `tools/build-mac-direct.sh arm64 --verify-cloud` and the same command
with `x86_64` to check signing without notarization or upload. This verifies
the profile before building and the embedded profile, host entitlements,
widget isolation and signatures afterwards. These test DMGs use disposable
update keys; do not distribute them. To verify real sync use a dedicated
test iCloud account, opt in on a fresh installation and confirm the expected
profiles, memberships and supported sign-ins arrive without resetting cloud
data. A successful signing check alone does not establish a live transfer.

The Mac beta lane includes both Direct downloads by default with no separate
approval. After the Apple upload and tag push, it builds both architectures
serially, then creates the GitHub prerelease with download links, both DMGs
and their checksums. It checks GitHub's asset digests against the local files.
These downloads are public immediately, independently of Apple beta review.
Publishing Sparkle feeds remains a separate step.

1. Use a clean, committed release candidate. The Mac catalog notes are
   reused by default. Only add an override to
   `App/Resources/Direct/ReleaseNotes.json` if Direct needs different notes, with the same
   release ID, version, marketing version and build as the main catalog.
   Increment `CFBundleVersion` even if the date hasn't changed. Submit the
   Apple Mac build first. Fetch its `release/<build>` tag and build both
   DMGs from that exact commit. A tag alone does not prove availability:
   confirm external TestFlight availability for a beta or Mac App Store
   availability for a stable release before publishing the matching feeds.
   Never distribute an in-app updater in the Apple build.
2. On the authorized signing Mac, use the verified Sparkle tools from a
   local build (`.build/mac-direct/sparkle-*/bin`). On first setup only,
   run `generate_keys --account com.thatcube.Plozz.Direct`, back up the
   signing key securely. The builder pins the fingerprint of the shipped
   public key and only reads the
   existing Keychain identity. Never regenerate it for an update.
3. For GitHub-only recovery, inspect the existing tag, release and local
   outputs first. Never repeat an Apple upload. For missing builds, set
   `PLOZZ_RELEASE_ID`, `PLOZZ_BUILD_NUMBER` and `PLOZZ_NOTARY_PROFILE`
   (or the existing team API key environment). With Developer ID Application
   signing available, run `tools/build-mac-direct.sh arm64 --distribution`
   and `tools/build-mac-direct.sh x86_64 --distribution` serially.
   Each verifies the sandbox and architecture, notarizes and staples the
   image, then signs the final image and feed. Keep the two output paths.
4. For recovery, attach only missing `Plozz-AppleSilicon.dmg`, `Plozz-Intel.dmg`
   and `.sha256` files to the matching GitHub release. Never overwrite
   existing downloads. Verify launch and updating from the previous direct
   release on both architectures. Check the public downloads against those hashes **before** copying
   `arm64.xml` and `x86_64.xml` unchanged into `docs/mac-updates/` on `main`.
   Update the README links to the verified release assets. Never use
   `/releases/latest`: other platforms may ship independently.
5. Verify each public feed against its signed original and check for updates
   from an installed copy in Applications. Keep the last working feed if a release fails.

### Native Mac TestFlight

Use the existing `com.thatcube.Plozz` app record. Before the first Mac beta,
add the macOS platform with the approved Apple version in App Store Connect.
The lane reads that version history before archiving and again before upload;
it stops if history is missing and never creates or edits a store version.
The public external group must already exist. No App Store submission is involved.

Use a separate catalog entry with `["macOS"]` on every item. The Mac beta and
paired beta reject each other's entries. Review the Mac rendering for the exact
candidate before archiving. The pinned engine uses `Float16` on Mac, so this
Apple upload targets Apple silicon only. GitHub downloads are built separately.

```sh
python3 tools/release-notes.py render --release-id "$PLOZZ_RELEASE_ID" --platform macOS
# Only for an approved Mac-only candidate:
fastlane beta platform:macos --env fastlane
```

This selects only `PlozzMac`, exports `build/Plozz-macOS.pkg`, checks the
installer and embedded app/widget signatures, release identity, sandbox,
App Group, production push and CloudKit, and verifies archive symbols.
The same upload worker targets `Plozz External` and checks the returned
`MAC_OS` build before distribution. Verify processing, beta review and
external availability separately. Do not rerun an uncertain upload.

### Queued App Store screenshots

`fastlane/pending-store-screenshots.json` pins the original 17 approved Asset Library
images. `fastlane/pending-duo-screenshots.json` independently pins ten Duo images:
five outer and five unfolded, in their shared placement group. Each image keeps
its own native dimensions and specification; there is no resizing during release.
The manifests record hashes, order, device groups and the existing versions that
must remain untouched. The `release` lane applies these one-time sets after both platform
uploads and before tagging. It does not submit review, change build selection,
or run during `beta`. The queues target the first versions after
`2026.10.30`; they cannot replace the build-70 screenshots.
Only the four pinned device groups in `en-US` are changed. Other device groups
and localizations are preserved. Duo uses a separate queue ID and receipt so
adding it cannot reset or replay the original 17-image queue.

Consumption and partial-progress receipts are shared across worktrees in
`${XDG_STATE_HOME:-~/.local/state}/plozz/app-store-screenshots/`, under a
nonblocking writer lock. Each platform is consumed only after all of its
placements and their order are read back. Future releases inherit Apple's
existing screenshots rather than reapplying this set. A changed queue needs a
new ID; do not delete receipts to force reuse.

If screenshots fail after binary upload, retain the uploads and recover only
the metadata step:

```sh
PLOZZ_RELEASE_ID=release/NNN fastlane apply_queued_screenshots --env fastlane
```

Use the already-uploaded release's actual catalog ID, not the example. This
command resumes confirmed progress but refuses an in-review/released target,
an unexpected asset, concurrent edits or an uncertain write. Inspect its
journal and App Store Connect before resolving an uncertain outcome. Never
withdraw a submission or blindly reupload binaries to retry screenshots.

`PLOZZ_MARKETING_VERSION` is an intentional Apple-version override, not the public
release label. With a selected release it must match the catalog's Apple version.
Never use that override merely to change the date shown in the app. Both platforms
and their extensions share the Apple version/build; apps additionally bake `PlozzReleaseVersion`
and `PlozzReleaseID`. About uses the public label; diagnostic reports retain the
Apple version/build too. Crash-report and protocol version fields retain Apple's
version identity.

Without `PLOZZ_RELEASE_ID`, generation clears the custom release label and keeps
the latest catalog entry's Apple version. Local builds continue to use the Git
commit count and dirty-tree suffix and display that Apple version/build, rather
than claiming to be a newly distributed release.

Local Debug builds can show a short feature name after the number, such as
**4776.4 wetrakr**, in About and Device & Build. Set it once per worktree in the
gitignored `.plozz-dev-feature` file (one line), or override it for an invocation
with `PLOZZ_DEV_FEATURE`. An explicitly empty environment value disables it.
Use at most 32 ASCII letters, digits, spaces, dots, underscores or hyphens.
Update the file when switching the worktree to a different task.

The generator bakes this display-only value as `PlozzDevelopmentFeature`.
Release configurations and selected distribution identities always suppress it.
`CFBundleVersion`, extension parity, crash/protocol identifiers and release
number allocation remain numeric and unchanged.

Before uploading, the paired distribution lanes check both exported IPAs' platform, identifier,
Apple version/build, and public release version/ID. A mismatch stops both uploads.

The canonical iOS archive embeds `PlugIns/PlozzWidgets.appex`
(`com.thatcube.Plozz.Widgets`). In Certificates, Identifiers & Profiles, the host
and widget IDs must both be assigned to `group.com.thatcube.Plozz`. WidgetKit
does not need a separate App Store listing. Verify the app and widget signatures
and their embedded profiles grant that exact group before distributing a new
widget build. Do not copy the host's iCloud or Push entitlements to the widget.

After delivery, tags pad the first build component and preserve hotfix suffixes:
`release/051`, `release/051.1`, or `release/051.1.1`. Existing tags are never
overwritten. Link to the preceding numeric tag comparison instead of copying
raw commit subjects into public notes. Use neutral descriptions of sources
and playback rather than internal provider or integration names.
GitHub release titles
use the public date and build. Inspect `.build/testflight-uploads/` and both platforms'
actual App Store Connect availability before reporting success. After partial
success, never blindly rerun `beta`, increment the build, or reupload: reconcile
the recorded per-platform outcomes first.

GitHub **Latest** follows what is public on the App Store, not uploads or beta
review. An App Store upload reuses its release or creates a prerelease. The
hourly **Sync App Store releases** workflow also catches publication directly
in App Store Connect. It reads the live version and linked build separately
for Apple TV and iPhone/iPad and verifies each tag's release catalog. When
platforms differ, both live tags are stable and the newest Apple version/build
is Latest. TestFlight-only releases remain prereleases. The sync preserves
release assets and existing notes and won't publish a draft or infer a missing
source tag. Use the workflow's manual dispatch to reconcile sooner.
