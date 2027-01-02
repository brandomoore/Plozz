# Community Insights

`python3 tools/insights.py dual --weeks 13` reads the [public feed](https://plozz.app/stats/weekly.json)
for dual subtitles. Omit `dual` for every published category. The command filters locally;
no credentials or dashboard scraping needed. Cite the week, not a user count.
Unpublished weeks are gaps, not evidence a feature is unused.

**Share Diagnostics** is one device-wide choice. Version 1 participants
must accept version 2 before any reporting resumes. Version 1 declines stay
off. An unversioned beta preference is not a recorded consent decision.
Disabling sharing stops the private reporter, blocks manual submissions,
cancels an active weekly transfer and discards pending counts. It cannot
withdraw an already delivered report or subtract a contribution from a sum.

Sentry is for private troubleshooting only. The public site does not read
Sentry. A report is `{platform, week, weekly, month, monthly}`. Weeks start on
Monday UTC and months are UTC. The two lists name what this device used for the
first time that week or month: `open`, a feature, a source or a format. The
monthly list also names settings. Repeat use is never recorded or sent. The device remembers
what it already reported, which gives weekly and monthly active totals without
an identifier. No event stream, timestamps, stable IDs, titles, search terms,
addresses, account or profile names. The sender uses an ephemeral session
without cookies, credential storage, caching or redirects. The settings preview
shows the current lists.

Settings are reported by month only, for the active profile, and read when
leaving Plozz so the profile picker can't attribute the wrong profile's choices.
`Sources/CoreModels/CommunityInsightsSettings.swift` lists them all except
download settings, which are in `DownloadPreferences`. Most entries only say that
a setting differs from its default, as its [Settings search](features/README.md) name, like
`spoilers`. Where the choice matters the name carries it, like `theme=dark`.
`settings` counts the devices that reported, which is what shares are measured
against. Live TV settings count only on devices that watched Live TV that month, and the
preview style only after someone chose one. A setting saved by an older version
with a different default counts as changed.

Every name is fixed in code. Never add text someone typed, accounts, servers,
libraries, languages, regions, parental controls, profile details or which
external player is used. Add a new name to the website's
`shared/insight-settings.js` first, since the Worker skips names it doesn't know.

Video first frames, music starts, Live TV, download completions, tracker
deliveries and secondary subtitle selections are counted at their respective
feature boundaries. A source, delivery mode or video codec is counted only
where available. Media shares also report their transport category (SMB,
WebDAV, NFS, SFTP or FTP/FTPS), never a host or path. An installation can
use several protocols; their percentages don’t add up to the share total.
Reports go out when Plozz leaves the foreground, only if something is new.
Clear local or offline failures retry later, while uncertain writes are marked
sent to avoid double counting. Periods older than the previous one are dropped.
Reinstallations and forged submissions cannot be deduplicated without
identifiers. Use these voluntary statistics for product improvement, not
marketing.

Active totals count opted-in installations, not people. Someone sharing from
an Apple TV and an iPhone counts twice, and anyone who declined is absent.
Turning sharing off clears the local marks, so turning it back on can count
the device again. Exact totals stay with the maintainer. Run
`npm run insights:active` in the website repository to read them.

The [site implementation](https://github.com/brandomoore/plozz-website/blob/main/INSIGHTS.md)
documents the Worker, D1 retention and thresholds. The Worker still accepts
reports from versions through 82.7. Only marginal
percentages are exposed, rounded to five points with 100 reports minimum and
at least 20 reports on either side. Thirteen weeks up through the current week
form the roughly 90-day trend. No narrow filters, raw submissions or automated
README commits.

## Release gate

The app does not count or upload usage unless `PlozzInsightsPolicyReady`
is explicitly true in the built app's Info.plist and the viewer opts in.
The site can independently disable intake using its Worker configuration.
Plozz stores no IP addresses; Cloudflare may retain network data
for security as explained in the privacy policy. Verify App Store disclosures
separately before distribution.

Apple's [Product Improvement Programs exception](https://developer.apple.com/app-store/app-privacy-details/#optional-disclosure)
may apply to optional, unlinked usage counts used solely to improve Plozz.
The explicit choice, unchanged access and cost, revocable setting, and
absence of tracking, personalization and advertising support it. Publishing
aggregate results for contributors must remain solely for improvement.
Public reuse for promotion, identity linkage or processor practices could
change the assessment. Evaluate Sentry and free-form reports separately;
do not assume the exception covers them. If any criterion is unmet, disclose
the applicable data types and purposes in App Store Connect before release.

The appreciation counter is local and independent of sharing. It saturates
after three successful sessions and one presentation. Mac opens GitHub only
on explicit action. StoreKit controls whether a review appears on iPhone
and iPad. No appreciation request runs on Apple TV.
