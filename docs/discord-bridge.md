# Discord support forums and GitHub issues

GitHub remains the canonical Plozz backlog. The bridge makes the Discord `bugs`
and `feature-requests` forums another way to contribute to it without maintaining
a separate triage queue.

**Installing the workflow does not activate public mirroring.** Its push-triggered
preflight is read-only. Live synchronization requires an explicit activation
variable, a public-posting notice, and the workflow on `main`.

## Behavior

- A new human-authored forum post is compared with open and closed GitHub issues of the
  appropriate kind. Copilot links a clearly equivalent report to an existing
  issue, or creates a new `bug` / `enhancement` issue when no confident match exists.
  Closed originals remain candidates for delayed imports and cross-posts of the
  same historical report. Original Discord creation time, subsequent human
  replies, issue timestamps and stated builds help distinguish those from new
  regressions. A link alone is not
  proof of duplication; related problems, unsuccessful fixes and new regressions
  must not be hidden under a closed issue. Matching never reopens an issue or
  declares a fix delivered. Issues labeled `duplicate` are not new routing targets;
  existing mappings remain intact.
- Report text and subsequent human replies are copied to GitHub with links to
  their Discord originals, without adding usernames to new copies. Edits update bridge-managed content.
  Maintainer text outside the marked regions is preserved.
- The forum's default reaction counts as a vote, falling back to thumbs-up when
  no default is configured. Unique non-bot voters are counted across all Discord
  posts linked to an issue. Normal and burst reactions from the same person count
  once. The total is a bot-owned GitHub comment, not impersonated GitHub reactions.
- The first Discord reply links the GitHub issue and says whether the bot created
  it or linked the post to an existing issue. Automated assessments and new
  GitHub discussion stay on GitHub. Existing tracking replies are edited in place.
  On the next sync, a GitHub closure marked **completed** changes the title to
  **Closed — implemented** for features or **Closed — fixed** for bugs.
  Duplicates, unplanned closures and reopened issues show their own status.
  A closure without a reason shows **Closed on GitHub**. These edits apply to
  existing links too, without a new notification or a claim about availability.
- The delivery watcher updates the same reply with **Verified availability**
  by device. It prefers the current App Store build, then the latest verified
  external TestFlight build containing the change. A platform without proof
  isn't listed. A normal forum scan preserves this field for the same milestone;
  it doesn't need Apple credentials.
- A separate reply says when a fix or feature is ready but waiting for TestFlight.
  Once external testers can install it on all affected platforms, another reply
  names the devices, Plozz versions, and builds to try. The tracking reply also
  shows the latest milestone. Closing an issue or mentioning a release in a
  comment does not trigger a TestFlight reply or archive the thread.
  App Store updates edit the tracking reply rather than posting another announcement.
  Ordinary report mirroring never closes or reopens a GitHub issue; the
  [delivery watcher](#delivery-gated-issue-resolution) handles declared fixes.
- Other channels, private threads, bot-created posts, and posts created before
  the published activation timestamp are excluded.

New GitHub-to-Discord messages link the issue rather than naming the reporter.
Thread/message identifiers still maintain mappings, edits and votes;
names are not required for synchronization. This is not anonymization: original
links, user-written text and screenshots can still identify people.

Existing attribution lines and bot-reply headings are preserved, including when
the source text changes. There is no automatic bulk backfill, new announcement,
or name-only update of old copies. Legacy mirrored replies still receive source
edits, but never gain new continuation messages; expanded text links to GitHub.
An existing resolution message is reused during migration rather than announced
again. Newly linked threads baseline any existing resolution in their single
status message, without replaying historical milestones.
Malformed existing source attribution fails visibly rather
than being silently replaced.

An optional [Discord Gateway listener](#event-driven-updates) requests a targeted
sync on new posts, replies and edits. The full scan is scheduled every 15 minutes
for recovery and vote totals. Neither path guarantees a delivery time.
Status edits do not move the message to the bottom of a thread. Genuine milestone
messages appear when synchronized, not retroactively among native Discord replies.
GitHub can delay or skip scheduled runs and can disable schedules after prolonged
repository inactivity. Standard hosted runners are free for public repositories;
Copilot matching uses the authenticated account's allowance and policies.

Copilot runs only when classifying a new report, or during an explicit connection
preflight. Existing links and vote/status updates are deterministic. Authentication,
model, or malformed-response failures leave new reports pending and fail the run
visibly; they do not silently create duplicates or choose another model.

## One-time setup

The configured server and forum IDs are in `tools/discord-bridge.py`. The bot needs
View Channels, Read Message History, Send Messages in Threads, and Embed Links in
both forums, plus Message Content Intent. Delivery-gated archival additionally
needs Manage Threads in these two forums, not across the server.
Administrator, Presence Intent, and Server Members Intent are unnecessary. Set each forum's default reaction to
thumbs-up for a consistent voting affordance.

Repository Actions secrets:

| Secret | Purpose |
| --- | --- |
| `DISCORD_BOT_TOKEN` | The configured Discord bot's token. |
| `COPILOT_GITHUB_TOKEN` | A personal fine-grained PAT with only the Copilot Requests account permission. |

Issue/comment writes use the job's separate built-in `GITHUB_TOKEN`. Do not grant
the Copilot credential repository-write permissions. Tokens are never committed.
Choose token expiration according to the account owner's maintenance and security
requirements; a nonexpiring token must still be revoked if compromised.

The public Copilot CLI package is version-pinned in the workflow. The script
explicitly selects **GPT-6.1 Sol (`gpt-6.1-sol`)** with **high** reasoning effort.
Newer Sol models require an explicit configuration update rather than an
automatic model switch. The preflight must
successfully verify that exact selection for the credential's account before
activation. No provider/model fallback is configured.

### Public-posting notice

Publish this in the guidelines of **both** forums before activation:

> Posts and replies automatically sync to GitHub

The bridge verifies that this notice remains in both forums' guidelines before
processing reports, including dry runs. Extra forum-specific instructions can
surround it; whitespace and line breaks can vary. Removing the notice stops
mirroring even if the activation variable remains enabled.

After approval of the notice and live operation:

1. Run **Discord issue bridge -> Run workflow -> preflight** on the reviewed
   revision. Verify both forum connections and the exact Copilot model.
2. Set repository variable `DISCORD_PUBLIC_SINCE` to the UTC timestamp after both
   notices were published, for example `2026-01-01T12:00:00Z`. Only later-created
   posts are eligible; this timestamp is not retroactive publication consent.
3. Run `dry-run` to inspect proposed routing without changing either service.
   Dry-run output contains thread IDs and decisions, not report contents.
4. With the reviewed workflow on `main`, set `DISCORD_BRIDGE_ENABLED` to `true`
   and run `sync`. Confirm an approved test post, reply, edit, duplicate, vote,
   and GitHub reply/status change reach the intended destinations.

Remove or set `DISCORD_BRIDGE_ENABLED` to `false` to stop scheduled and event-driven report writes.
Do not advance the notice timestamp after linking posts: that would exclude
existing sources and make vote totals incomplete.

### Event-driven updates

The optional Docker listener uses the existing Discord bot. It opens an outbound
Gateway connection, requests only guild and guild-message events, and sends up
to 25 distinct thread IDs every three seconds to `sync-threads` on `main`. No
message text, issue number or author is supplied to the workflow by the listener.
Actions rechecks both notices, the activation date, guild, forum and public thread
type, then reads the current messages and uses the normal matching and replay
rules. GitHub Actions remains the only issue writer. A targeted scan never
replaces aggregate vote counts.

After the updated workflow is on `main`, copy `tools/discord-bridge.py` and
`tools/discord-gateway/` to a private Docker host, preserving their relative
paths. No published ports, Docker socket, self-hosted runner, Copilot credential
or Apple credentials are needed. Run as root in an interactive terminal:

```sh
export PLOZZ_GATEWAY_SECRETS=/absolute/private/directory/outside/the/checkout
bash tools/discord-gateway/setup.sh
docker compose -f tools/discord-gateway/compose.yaml logs --tail 20 listener
```

Enter the existing Discord bot token and a separate fine-grained GitHub token
restricted to Plozz with **Actions: read and write** (no Issues or Contents write).
Actions permission can start other repository workflows too. Keep these files
private; the container reads them as UID 10001. Rerun setup to rotate credentials.
If the Discord token is reset, also replace `DISCORD_BOT_TOKEN` in Actions.

Check for `Discord listener ready.` and confirm a permitted post, reply and
edit in the **Discord issue bridge** runs. Dispatch acceptance is not delivery:
the runner can queue behind an active sync or release update. A disconnect,
restart or failed dispatch can miss changes; use the full `sync` for immediate
reconciliation rather than waiting for the schedule. Stop the listener with
`docker compose -f tools/discord-gateway/compose.yaml down` using the same
directory and environment. This leaves scheduled reconciliation enabled.

### Forum tags and posting templates

Both forums use optional device tags (`Apple TV`, `iPhone`, `iPad`) and media-source
tags (`Plex`, `Jellyfin`, `Emby`, `Silo`, `Network shares`, `IPTV`). Members can select
the relevant device and source without a mandatory-tag barrier. These describe
the report, not its status; the bridge's issue link shows GitHub's open/closed
state. Tags do not change matching, assign priority, or automatically become
GitHub labels.

Forum guidelines should keep the public notice above and briefly ask people to
search first, post one bug/idea at a time, use relevant tags, and keep private data
out of text, screenshots, and diagnostics. Each forum has a pinned "Start here"
post with a copyable template. Both pinned guides start with the bold automatic
GitHub-sync notice, a link to the public issue tracker, and privacy precautions
before any posting instructions or template. Bug reports ask for version/build, device/OS,
source, expected/actual behavior, reproduction steps, and the optional **Report
code** shown after sending diagnostics in Plozz. Feature requests ask
for the goal, benefit, current workaround, and example behavior.

The canonical pinned copy is `POSTING_GUIDES` in `tools/discord-bridge.py`. To
publish or refresh it, explicitly run **Discord issue bridge -> Run workflow ->
publish-guides** on the intended revision. This manual-only job uses only the
Discord secret: it does not invoke Copilot, receive a GitHub write token, or
change the live bridge's activation. The bot needs Send Messages in the two
forums to create their starter posts, in addition to its normal thread-reply
permissions. Pin each returned post using a moderator account; do not grant the
bot Administrator, Manage Channels, or Manage Threads just for this setup.

Guides are bot-authored, so the existing bridge excludes the entire guide thread,
including replies, without relying on user-editable tags or titles. Publishing
again verifies or updates the same bot-owned starter instead of making another
post. A conflicting human-owned title or multiple matching guides stops the
operation. Renamed bot-owned or pinned guides are also recognized by their public
notice and guide-specific closing paragraph; their custom titles and pins are
preserved. Archived guides are restored to their prior archive state after an
edit, including a failed edit, and locked guides are never unlocked.
Ambiguous creation failures are not retried immediately; a later run
rediscovers a successfully created guide.

### TestFlight information channel

The existing `#testflight` text channel can receive a separate bot-owned
beta guide. Run **Discord issue bridge -> publish-testflight-guide** explicitly.
This manual-only mode uses the existing Discord bot secret, no model or GitHub
write token, and does not change the issue bridge or release-announcement schedule.

The guide includes the public beta invitation, `https://plozz.app/testflight/`,
an App Store fallback, beta reliability/expiry, Apple TV joining steps and the
public bug-report notice. `TESTFLIGHT_GUIDE` in `tools/discord-bridge.py` owns
its content. The bot finds one existing `testflight` channel in the configured
Plozz server, verifies its identity and effective send/embed/history permissions,
before posting. It never creates a channel. Ordinary publication works with the
channel's existing permissions and does not change them. Give the bot a
channel-specific Send Messages allow if needed; Administrator is not required.

With explicit owner approval, the manual `make_testflight_read_only` input can
configure that one existing channel. The bot must already have Manage Permissions
there. The operation denies member messages, thread creation and thread replies,
preserves unrelated permissions/visibility and existing staff overrides, and
keeps the bot able to post. It verifies the changed permissions before posting.
No server roles or other channels are changed. This option defaults off; it is
never used by scheduled synchronization.

Publication uses a stable bot-owned footer and deterministic nonce. Re-running
updates the same guide, never modifies human messages, suppresses mentions and
verifies the published content. Missing/ambiguous channels, duplicate bot
markers, insufficient permissions and unconfirmed writes fail visibly.

## Operational limits and recovery

Mappings live in the bot-authored GitHub report bodies/comments and Discord
message footers, not in an expiring Actions cache. Keep those identifiers and
managed-region boundaries intact. Untrusted users cannot establish a mapping
by pasting a marker into their own GitHub issue or Discord message.

The workflow serializes runs. Safe GET transport/server failures receive at most
three attempts. Ambiguous writes are never blindly retried. Transient API/model
failures and matching-budget exhaustion return exit code 75; live synchronization
waits 20 seconds and makes at most one recovery attempt with a fresh remote index.
That index rediscovers successfully created issues/messages after a lost response.
Discord writes also use deterministic nonces. Authentication, permissions,
installation, malformed data and configuration failures remain visible; recovery
does not rotate credentials, choose another model, or weaken matching.

Each process has an 11-minute matching budget, with at most three minutes per
model request. Previously linked reports continue syncing after that budget is
exhausted; new reports remain pending for a fresh run. The two-attempt live job
has a 30-minute outer limit. Completed mappings survive either limit. A partial
source failure never publishes a partial voter set as a complete total.
Failed recovery remains a failed Actions run and requires investigation.
These retries cannot recover a schedule that GitHub never starts; prolonged
scheduling delays require a manual dispatch or a separately managed scheduler.

Locked Discord threads retain inbound synchronization but defer outbound updates
with a warning until unlocked; the bridge never removes a moderator's lock.
An unlocked archived thread is temporarily unarchived only when a message needs
to change, then archived again, including after an edit fails. This avoids
Discord rejecting edits to archived messages and preserves the post's prior
state. Thread-management permission is required for these transitions.
Previously linked threads missing from discovery are looked up directly by ID.
They must still be public threads in the configured forums, created after the
public notice. If Discord returns Unknown Channel (HTTP 404, code 10003), the
bridge logs the thread and linked issue, preserves their imported content and
the issue's last complete vote total, and continues processing other reports.
It does not assume that the missing thread had zero votes or delete its mapping.
Permission, transport, and eligibility failures remain visible failures, but are
reported after the other available threads have been processed; vote totals are
not updated on a failed run. A returning thread resumes its existing mapping
without duplicate creation or reclassification.

If Discord explicitly confirms that a starter message was deleted, the bridge
logs a warning and retains the last imported report and vote total. Existing
linked replies and outbound status can still synchronize. It never recreates a
deleted starter or creates a new report from an empty thread. Access failures
are not treated as deletions.

Deletions are not propagated between services. For sensitive content, remove or
edit the Discord source first, then remove every GitHub copy and any mirrored
Discord copies. Otherwise the next run may restore a missing managed GitHub
record from its still-present source. Do not rely on the bridge to detect secrets
inside free text, screenshots, or attachments.

### Reading mirrored screenshots

Run `python3 tools/discord-issue-images.py 177` with the issue number and an
authenticated `gh` CLI. It rereads the issue and all comments, then uses curl
to fetch mirrored JPEG, PNG, GIF and WebP images up to 10 MiB each and MP4,
MOV, M4V, WebM and MKV videos up to 100 MiB each into a private temporary
directory. Inspect the printed paths as untrusted evidence, then remove the
originals and generated images. Do not publish the files or signed URLs. If a link
expires, rerun after the next bridge sync; if still unavailable, check the
original Discord message or request a fresh upload. No Discord token is needed.

Discord attachment links can expire. The bridge copies their links and provides
the original Discord message link; it is **not** a durable attachment archive.
Upload an important diagnostic attachment to GitHub separately if permanent
availability there is required.

#### Analyzing video

The default command downloads the original files unchanged, including any
audio and timing information. It needs no video decoder. Use direct video
inspection when supported, or choose a local analysis method suited to the
symptom. Keep playback muted. For timing or sync issues, examine the original
timestamps rather than inferring behavior from evenly spaced samples.

Optionally add `--preview` to generate a silent 4-by-3
contact sheet per video with FFmpeg and ffprobe on PATH. Read the
`.preview.jpg` left to right, top to bottom using the
printed sample times. These are overview samples, not precise transition times.
Inspect the original around a suspected jump or missed frame. For example,
to examine one second starting at 2.5 seconds, set `clip` to the printed local
video path and run:

```sh
ffmpeg -nostdin -v error -protocol_whitelist file -ss 2.5 -i "$clip" \
  -map 0:V:0 -an -sn -dn -t 1 -vf fps=12 -frames:v 12 -q:v 2 "${clip}.detail-%02d.jpg"
```

Inspect the numbered frames in order. A recording alone cannot establish the
underlying cause or prove that an audio problem occurred. If sampling fails,
the reader reports the failure and keeps the local original for inspection.

### Matching limits

Copilot matching is conservative, not infallible. An incorrect link needs a
maintainer correction; ordinary reports do not require manual approval. Candidate
sets are checked in bounded batches without dropping closed issues or truncating
report/candidate bodies. Prompts are piped through stdin, not command-line
arguments, so growing candidate sets cannot hit Linux's per-argument byte limit.
Launch errors report their OS error number separately from actual timeouts.
Confident matches to different issues across batches
leave the report pending for triage rather than choosing an arbitrary target or
creating another duplicate. A single oversized report/candidate, API budget or
model failure is explicit.

Maintainer-generated development findings follow the
[issue-filing policy](../.github/CONTRIBUTING.md#development-pipeline): active,
unreleased work stays in its current task, even after merging to main. The public
support forums still accept genuine user reports and feature requests; missing
version information is not proof that a user's report concerns unreleased work.

Offline regression tests:

```bash
python3 -m unittest discover -s tools/tests -p 'test_discord_bridge.py'
python3 -m unittest discover -s tools/tests -p 'test_testflight_resolutions.py'
python3 -m unittest discover -s tools/tests -p 'test_format_triage_comments.py'
actionlint .github/workflows/discord-bridge.yml
```

## Discord roadmap

`tools/discord-roadmap.py` maintains the existing
[#roadmap channel](https://discord.com/channels/1527028230106906704/1567621289106219069)
as a read-only view of the GitHub backlog, not a second issue tracker. It includes
both `bug` and `enhancement` issues. It uses no model and never writes GitHub
labels, comments, milestones, issue states, or source.

| Stage | Authority |
| --- | --- |
| Backlog | An open tracked issue without a verified commitment or delivery. Tracking is **not a promise**. |
| Planned | `roadmap: planned`, most recently applied by `brandomoore`. |
| In progress | `roadmap: in progress`, most recently applied by `brandomoore`. |
| In beta | A validated fixing-commit declaration and current external TestFlight availability on every affected platform, or App Store availability on one of those platforms. |
| Released | Verified App Store distribution on every affected platform, with released source containing the declared fix. |

Brandon chooses the two commitment labels manually; the automation does not
create or apply them. Remove the prior commitment label before choosing another.
Conflicting labels or an unverifiable label actor fail visibly rather than
inventing a commitment. The `triage:` labels remain independent assessments.
No dates, priorities, or promises are derived from issue text, votes or labels.

Delivery reuses the existing bot-owned TestFlight receipt validator, source-tag
and release-catalog checks, commit declarations, and revert detection. It queries
App Store Connect read-only: external beta membership/state is distinct from an
App Store version in `READY_FOR_SALE` / `READY_FOR_DISTRIBUTION`. Approval, preorder,
pending release, main merge, GitHub release publication and issue closure alone
never establish App Store delivery. Apple can retain the distribution state on
superseded versions; only the highest distributed marketing version per platform
is used, not a newer pending version or response order. Builds without a published
source tag or whose tagged source predates the release catalog are reported as
unverifiable and excluded, not guessed. Tagged releases can ship from a branch:
the verified build's source must contain the fix, not necessarily `main`.
Missing referenced tags or invalid existing
catalogs still fail visibly. A reopened issue cannot reuse an older
fix declaration. Expired beta builds alone do not keep an issue In beta.
Closed reports without verified delivery and issues labeled `duplicate` are
omitted rather than misrepresented as Released.

Every entry links to its GitHub issue. Existing Discord discussions are linked
only through validated bot-owned bridge mappings. Titles are escaped, mentions
are disabled, and untrusted text never controls stages or API destinations.
One editable explanation indexes the five groups. Each group has stable numbered
pages and previous/next links. Entries are never silently truncated to fit a
message; a board exceeding 50 pages fails visibly before writes. Surplus pages
are edited to a retirement notice, not deleted or left advertising stale issues.
Human messages are untouched. Deterministic nonces and bot-owned footers support
recovery after ambiguous writes; duplicate markers fail closed. As with other
Discord updates, a mid-run failure can leave mixed-age pages; the next run
reconciles them. Successful writes are read back before being reported verified.

### Roadmap activation

The existing **Discord issue bridge** workflow owns the roadmap job and serializes
runs. Installing the code does not activate it or change the channel's permissions.

1. Merge the reviewed code to `main`. The roadmap uses the existing
   `DISCORD_BOT_TOKEN` and `TESTFLIGHT_ASC_*` secrets, plus a read-only GitHub token.
   The workflow always checks out `main` and its full release-tag history.
2. Run `roadmap-check` manually. This verifies the configured bot, exact channel
   and guild, permissions, source records and Apple availability, then prints a
   preview without posting or changing permissions.
3. After explicit publication approval, set `DISCORD_ROADMAP_ENABLED=true`.
   Run `roadmap-setup` with `pin_roadmap_guide=true` to publish and pin the
   explanation. The bot needs View Channel, Send Messages, Embed Links and Read
   Message History; pinning additionally needs **Pin Messages**.
4. Only with explicit permission approval, also set `make_roadmap_read_only=true`.
   The shared channel setup helper needs Manage Permissions. It denies ordinary
   `@everyone` posting/thread creation, preserves other role/member overrides,
   and retains bot posting. It does not remove staff or other explicit role
   exceptions, change visibility, create a channel, or change server roles.
5. Scheduled updates now run on the bridge's roughly 15-minute cadence.
   `roadmap-sync` triggers an immediate refresh without pin or permission changes.
   Set `DISCORD_ROADMAP_ENABLED=false` to stop roadmap writes independently of
   the forum bridge, triage and delivery watcher.

The workflow cannot choose commitments on Brandon's behalf. Creating the two
labels, assigning issues, merging code and enabling live publication remain
separate decisions. No website roadmap is created.

```bash
PYTHONPATH=tools/tests python3 -m unittest test_discord_roadmap test_discord_bridge test_testflight_resolutions test_testflight_discord
actionlint .github/workflows/discord-bridge.yml
```

## TestFlight announcements

The separate **TestFlight Discord announcements** workflow uses the same Plozz
bot in [#announcements](https://discord.com/channels/1527028230106906704/1560139816757235762)
for Apple TV, iPhone and iPad, and Mac builds.
It does not run Copilot, mirror conversations, or change the issue bridge.
Publishing a GitHub release triggers a check; a roughly 15-minute schedule also
handles delayed Apple review and builds uploaded outside Fastlane. GitHub may
delay scheduled runs, so this is not an instant-delivery guarantee.

App Store Connect is the authority: only nonexpired, `VALID` builds that belong
to `Plozz External` and have external state `IN_BETA_TESTING` are announced.
Uploads, internal availability, and pending review are not advertised as ready.
The public beta link must still be enabled for that group.

Each Apple version/build has one bot-owned message with its available platforms,
Plozz display version, TestFlight link, and inline **New / Updated / Fixed** release
notes plus a full-notes link when the GitHub release is published. Shared bullets
appear once. Mac announcements include only notes explicitly scoped to `macOS`;
unscoped notes apply to tvOS and iOS. Platform-specific bullets are labeled when
multiple platforms are available; notes for a platform still waiting for review are not displayed.
If a platform has no applicable changes, the message says so.

After the website board is live, set repository variable
`DISCORD_ROADMAP_LINK_ENABLED=true` to include a concise
[Roadmap](https://plozz.app/roadmap/) link in every version announcement, including
hotfixes, partial-platform availability, and builds without published GitHub notes.
Leave it unset or `false` until the production page is activated and verified.
This switch is independent of `DISCORD_ROADMAP_ENABLED`: it never enables the
long-list Discord roadmap publisher. The link reserves space before inline notes
are fitted to Discord's limit. Enabling or disabling it updates existing eligible
announcements in place on the next sync without posting duplicates.

Published releases read the catalog from their exact release tag
and validate its release ID, build, and Apple version against TestFlight. The
public date does not depend on the release entry already being merged into `main`.
An unreadable or mismatched tagged catalog fails visibly rather than substituting
Apple's retained marketing version.

Before a GitHub release is published, the bot uses a matching entry from `main`
if present; otherwise it announces only the build number, without inventing a
public date. It directs readers to TestFlight's notes; mutable `main` notes are
not copied into the announcement. Once a matching release tag is published,
the bot adds its inline notes, public date and full-notes link on a later check.
Descriptions respect Discord's 4,096 UTF-16-unit limit. Oversized notes retain
whole bullets in order and explicitly state that they were shortened, with
a link to the complete published notes. No bullet is silently cut in half.

Platform availability, notes and label corrections
update the same message instead of creating another announcement. Dotted hotfix
builds remain distinct and sort numerically.

Setup:

1. Configure repository Actions secrets `TESTFLIGHT_ASC_KEY_ID`,
   `TESTFLIGHT_ASC_ISSUER_ID`, and `TESTFLIGHT_ASC_PRIVATE_KEY` (the complete
   `.p8` PEM), alongside the existing `DISCORD_BOT_TOKEN`. A dedicated read-only
   App Store Connect key is preferable; an existing release key may be reused
   with the owner's approval, but retains its broader privileges. The script
   only makes GET requests to Apple and signs short-lived JWTs in memory.
2. Give the bot View Channel, Send Messages, Embed Links, and Read Message
   History in #announcements. Administrator is not required. The preflight
   checks effective role/channel/member permissions before reading history.
3. Set repository variable `TESTFLIGHT_DISCORD_MIN_BUILD` to the first build
   that should be announced (initial deployment: `56`). Earlier builds are
   excluded to prevent a backlog of old announcements. The workflow also sets
   `TESTFLIGHT_DISCORD_MIN_MAC_BUILD` to `80.4`, the first Mac announcement,
   so enabling Mac support does not post the four earlier betas.
4. Merge the workflow to `main`, then manually run it in `check` mode. This
   verifies both services and logs the proposed public messages without posting.
5. Set `TESTFLIGHT_DISCORD_ENABLED=true` and run `sync`. Disable that variable to
   stop automatic posts. Pushes run offline tests only and never receive secrets.

Live jobs always execute the code on `main`, including release-triggered jobs;
they do not run scripts from a release tag or a manually selected feature branch.
Only release-catalog JSON is read from release tags; tagged code is never executed.
They share a single concurrency group. Message footers and deterministic nonces
provide retry deduplication without a database or expiring Actions cache. Existing
bot messages are verified before writing; human copies of markers are ignored.
Ambiguous writes are not retried immediately, and duplicate bot markers fail
visibly. Keep the bot's messages/footers intact: deleting a message allows a later
run to recreate it while its build remains eligible.

Failures appear as failed Actions runs; they do not rebuild, reupload, change
App Store Connect, or turn a successful app release into a failed release lane.
Recover by fixing the reported credentials/permissions/API problem and rerunning
this workflow, not `fastlane beta`.

```bash
python3 -m unittest discover -s tools/tests -p 'test_*discord*.py'
actionlint .github/workflows/testflight-discord.yml
```

## Delivery-gated issue resolution

**TestFlight issue resolutions** is a separate scheduled GitHub Actions workflow
on GitHub-hosted Ubuntu runners. It runs on pushes to `main`, published releases
and a 15-minute schedule. It uses no Copilot/LLM, local session, local daemon, or
self-hosted runner. It does not run inside Fastlane, delay a release, rebuild
anything, or change App Store Connect. Ordinary new-report matching remains a
separate hosted bridge operation.

Use the [commit trailer](../.github/CONTRIBUTING.md#commit-issue-references) only
when an issue is fully resolved. A non-closing `Refs #123` alone never enrolls an
issue. The watcher reads declarations from `main` and verified available release
tags, so an intentionally distributed branch release is supported too. Tagged
code is never executed. New declarations use `TestFlight-Issue: 123 [tvOS,iOS]`,
with `Refs #123` separately. The old closing-keyword trailer is read only for
compatibility. A terminal, blank-separated `Copilot-Session` UUID footer from
older clients is recognized without rewriting history; prose or examples outside
the actual trailer block never enroll a report.

For each declaration it:

1. For a complete fix on `main`, posts the fixing commit and affected platforms,
   adds `awaiting release`, and closes GitHub as completed. The notice says the
   fix is coming in the next TestFlight, not that it is available. A release-branch
   fix not on `main` still requires verified delivery on all affected platforms to close.
2. Verifies actual external availability using the same read-only Apple checks
   as build announcements. A published GitHub release and matching tagged
   catalog must also exist; the fixing commit must be an ancestor of that exact
   source. Uploads, internal builds, pending review, and unrelated tags do not
   qualify.
3. Records the first **observed and verified** delivered build for each affected
   platform. A closed, labeled issue with the matching bot receipt still receives updates.
   Numeric dotted builds remain distinct. A build disappearing later does not
   erase its recorded delivery history, but a delivery announcement still requires a qualifying
   currently available build on every affected platform.
4. Posts a new build-specific delivery comment, removes `awaiting release`, then
   announces the verified builds and archives every already-linked Discord report.
   Archival is not deletion or locking: history remains accessible, and a new
   reply can reopen an unlocked Discord post.

GitHub comments hold durable delivery receipts; Discord bot footers retain
message identity. A retry does not create another delivery notification. Each
platform keeps its own build number if Apple releases them separately. A human
reopen is respected: the same declaration cannot close the issue again; add a
new trailer on the actual follow-up fix. Reopen protection starts at the fixing
commit, even before the bot's first receipt, and is not reset by a later delivery
notification. Competing nonancestor declarations, malformed metadata, and
recognized Git reverts fail closed. Malformed declarations quarantine their
referenced issues rather than block unrelated valid fixes; a new complete
declaration after the malformed commit supersedes its issue's quarantine; the
historical error clears once every affected issue is superseded. Unidentifiable malformed
declarations also block older candidates. Quarantined declarations produce warnings
without failing unrelated work. API or verification failures still fail the run.
After withdrawing
an implementation, remove its `awaiting release` label; a replacement needs a
new complete-fix declaration. As with any explicit resolution marker, maintainers
must not leave a declaration claiming a fix that subsequent changes undo.

The watcher does not guess first-fixed builds from prose, dates or issue closure.
For ordinary fixes, the fixing commit's `TestFlight-Issue` declaration supplies
the issue number and platforms. For a manually closed report missing that
declaration, a reviewed `HISTORICAL_IMPLEMENTATIONS` entry in
`tools/testflight-resolutions.py` can supply the exact implementation SHA and
affected platforms. Check the change at that revision, not just the release
notes. The mapping authorizes only a tracking-card edit, never GitHub closure,
a release receipt, a new milestone message or thread archival.

Both paths check Apple distribution state, published release tags, matching
catalogs and Git ancestry. Reopening an issue or reverting its implementation
invalidates the old evidence. A failed Apple lookup reports an error rather
than replacing prior evidence with a guess. This works independently of
whether the optional Discord roadmap is enabled.

### Activation

The watcher reuses the existing `TESTFLIGHT_ASC_*` read-only Apple credentials,
`DISCORD_BOT_TOKEN`, and `TESTFLIGHT_DISCORD_MIN_BUILD`; it never receives
`COPILOT_GITHUB_TOKEN`. Its job-scoped GitHub token gets `issues: write`.

1. Give the existing bot **Manage Threads** in `bugs` and `feature-requests`,
   alongside its existing view, history, embed, and thread-send permissions.
   Administrator and Manage Channels are not needed.
2. Merge the reviewed workflow to `main`. Run it manually in `check` mode to
   verify source/Apple data, forum notices, effective permissions, and proposed
   actions without posting, labeling, archiving, or closing anything.
3. Set repository variable `TESTFLIGHT_RESOLUTION_ENABLED=true` and run `sync`.
   `DISCORD_BRIDGE_ENABLED=true` and both public notices remain prerequisites
   for Discord updates. Disable the resolution variable to stop automatic
   GitHub closure and delivery-based Discord archival.

Live checks always execute scripts from `main`, not a manually selected branch
or release tag. Push-triggered tests use no secrets. Resolution delivery and
ordinary report mirroring share an Actions concurrency group to prevent races,
but release announcements and the local archive/upload lane remain independent.
Discord delivery does not require new-report matching or a model call; it can
retry even when ordinary report classification is failing.

The hosted watcher waits 20 seconds and retries **once** when all failures are
temporary service errors. It reads remote state again before writing; it does
not replay the last POST. If Apple cannot be checked, the watcher can still
record a fix on `main`, but does not claim to know its release availability.
Permission, configuration, and source errors are not retried. A failed recovery
leaves a red run with an Actions error annotation; quarantined declarations get
warnings naming the affected commit(s) without stopping unrelated work.

A GitHub close can succeed while a Discord
send/archive is pending; the next run retries the Discord work without another
GitHub closure or notification. Locked posts remain pending rather than having
their locks removed. Keep bot-owned resolution comments and message footers
intact; removing these durable records can prevent recovery or permit a replay.

```bash
python3 -m unittest discover -s tools/tests -p 'test_*discord*.py'
python3 -m unittest discover -s tools/tests -p 'test_testflight_resolutions.py'
actionlint .github/workflows/discord-bridge.yml .github/workflows/testflight-discord.yml .github/workflows/testflight-resolutions.yml
```
