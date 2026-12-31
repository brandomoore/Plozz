# Diagnostics & updates

Check which build you’re running, see what changed or send a diagnostic
report to help explain a problem.

## Sub-features

- `diagnostics-version` Find the installed version, build number and release notes.
- `diagnostics-sharing` Preview weekly counts and choose whether this device shares private diagnostics and community counts.
- `appreciation` Dismiss the Mac star invitation or open GitHub after three successful sessions. iPhone and iPad may offer a system review; Apple TV never asks.
- `diagnostics-report` Describe a problem and get a report code to include in a bug report.
- `updates-mac` Check for updates or set up automatic updates on a direct Mac download.

## How to get to it (user POV)

Open [Settings](settings.md) for **Version**, **Build** and **Release Notes**.
On Mac, look under **About**.

In **Settings → Help & Diagnostics**, inspect **Recent Activity** without
sending anything. To submit a report, enable **Share Diagnostics** where
available. Under **Send Diagnostics**, describe what happened and choose **Send**.
On Apple TV, iPhone and iPad, you can also open the form from error details.

For [direct Mac downloads](../release-versioning.md#direct-mac-downloads),
use **Plozz → Check for Updates…** or change automatic checks and installation
in **Settings → General → Software Updates**. App Store and TestFlight
builds get updates through those apps instead.

## Driving it with Plozz

Preconditions: Use the iPhone or iPad diagnostics test form with sharing
off and a simulated sender.

On each platform, upgrade a previous participant and a previous decliner.
Only the participant should see **Help improve Plozz?** again, with the explanation
that reports now cover both crashes and feature use. Open the info button and
return without changing consent. **Sure** enables both; **No Thanks** disables both.
In Help & Diagnostics,
choose **View Shared Data**. With a policy-enabled test build and isolated transport,
play a video, verify the counts without a title, then turn sharing off and verify
they stay cleared after re-enabling. Check that private reports cannot be sent while off.

Close three successful playback sessions. On Mac, dismiss the upper-right card
and confirm it stays gone after another session. Failed starts do not count.
StoreKit decides whether an iPhone or iPad request displays a review sheet.

Decline sharing, then enable it. Neither choice should send a report.
**Send** should stay disabled until you enter a description. Send once
and check for one submission and a five-character **Report code**.

```bash
tools/xcbuild.sh ios -scheme PlozziOSInteractionTests test \
  -only-testing:PlozziOSInteractionTests/DiagnosticsSharingInteractionTests/testEnableSharingRequiresConsentAndNeverSendsAutomatically
```

## Gotchas

- On Mac, use an adult profile for **Help & Diagnostics** and **About**.
- [Community Insights](../community-insights.md) has a separate release gate, not a second viewer preference.
- The test checks the form, not delivery to the developer.
- Your description is sent as written. Leave out passwords and private links.
  Sending diagnostics doesn’t file a bug. Include the code in your separate report.
