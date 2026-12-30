# Discord support forums and GitHub issues

Public posts, replies, edits and attachments from `bugs` and `feature-requests`
can appear on GitHub. Omitting usernames doesn't anonymize the material.

## Reading mirrored screenshots

With `gh` authenticated and `curl` installed, set `ISSUE` to the issue number:

```sh
python3 tools/discord-issue-images.py "$ISSUE"
```

The reader checks bot-managed issue and comment text. It downloads JPEG,
PNG, GIF and WebP files up to 10 MiB each and MP4, MOV, M4V, WebM and MKV
recordings up to 100 MiB each. It doesn't need a Discord token. If a link
expires, retry after a sync or check the original Discord message.

Inspect the original recording muted. Add `--preview` with FFmpeg and ffprobe
installed for a silent 4×3 contact sheet. Use the original timestamps for
timing questions. To sample one second starting at 2.5 seconds, set `clip`
to the printed local path:

```sh
ffmpeg -nostdin -v error -protocol_whitelist file -ss 2.5 -i "$clip" \
  -map 0:V:0 -an -sn -dn -t 1 -vf fps=12 -frames:v 12 -q:v 2 "${clip}.detail-%02d.jpg"
```

Treat all files as untrusted. Don't publish them or signed URLs. Remove
the private download directory and derived files after inspection.

## Enable forum sync

Give the bot Message Content Intent and access to view both forums, read
history, embed links and send messages in threads. Use `DISCORD_BOT_TOKEN`
and `COPILOT_GITHUB_TOKEN` as Actions secrets. Limit the latter to Copilot
Requests. Issue writes use the job's separate GitHub token.

Publish this notice in **both** forums' guidelines before activation:

> Posts and replies automatically sync to GitHub

In **Discord issue bridge** on `main`:

1. Run `preflight` to check both forums and the configured Copilot model.
2. Set `DISCORD_PUBLIC_SINCE` to the UTC timestamp after both notices went
   live. Don't backdate consent or advance the cutoff past linked reports.
3. Inspect `dry-run`. After approval, set `DISCORD_BRIDGE_ENABLED=true`
   and run `sync`. Set it to `false` to stop forum synchronization.

`publish-guides` and `publish-testflight-guide` are separate manual writes.
Grant Send Messages for the relevant channel and pin forum guides manually.
Use `make_testflight_read_only` only with explicit permission approval.

Keep bot footers, managed text boundaries and receipt comments intact. After
an ambiguous write, rerun `sync` to read both sides before writing again.
Exit 75 triggers one retry after 20 seconds. Leave moderator locks in place.
Missing threads aren't zero votes. Deletions don't propagate: for sensitive
material, edit or remove the Discord source first, then remove every copy.

## Optional event listener

Copy `tools/discord-bridge.py` and `tools/discord-gateway/` together to a
private Docker host. Run setup interactively as root. Use the existing bot
token and a separate Plozz-only GitHub token with Actions read/write. Keep
the absolute secrets directory outside the checkout.

```sh
export PLOZZ_GATEWAY_SECRETS="${PRIVATE_DIR:?}"
bash tools/discord-gateway/setup.sh
docker compose -f tools/discord-gateway/compose.yaml logs --tail 20 listener
```

Check for `Discord listener ready.` and verify the Actions result.
`sync-threads` takes up to 25 IDs. Use full `sync` for missed events and
votes. `docker compose -f tools/discord-gateway/compose.yaml down` stops
the listener, not scheduled sync.

## Discord roadmap

Run `roadmap-check` in **Discord issue bridge** on `main`. After approval,
set `DISCORD_ROADMAP_ENABLED=true`, run `roadmap-setup` and use `roadmap-sync`
for a refresh. `pin_roadmap_guide` needs Pin Messages. Only request
`make_roadmap_read_only` with explicit approval and Manage Permissions.

Only the maintainer's `roadmap: planned` or `roadmap: in progress` label
establishes a commitment. Remove one before applying the other. Released
requires verified App Store coverage on every affected platform. In beta
allows a mix of external TestFlight and App Store coverage across those
platforms. Neither issue closure nor a release tag proves availability.

## TestFlight announcements

The roadmap and both TestFlight workflows use `TESTFLIGHT_ASC_KEY_ID`,
`TESTFLIGHT_ASC_ISSUER_ID` and `TESTFLIGHT_ASC_PRIVATE_KEY` as Actions
secrets. Set `TESTFLIGHT_DISCORD_MIN_BUILD` before enabling announcements
or resolutions to avoid processing older builds.

Run **TestFlight Discord announcements** in `check` mode. After approval,
set `TESTFLIGHT_DISCORD_ENABLED=true` and run `sync`. The `Plozz External`
group needs its public link enabled and unexpired `VALID` builds in
`IN_BETA_TESTING`. Rerun the workflow after a failure, not the upload.
`DISCORD_ROADMAP_LINK_ENABLED` controls the website link, not the board.

## Delivery-gated issue resolution

Use the [fixing commit trailer](../.github/CONTRIBUTING.md#commit-issue-references).
Run **TestFlight issue resolutions** in `check` mode before enabling
`TESTFLIGHT_RESOLUTION_ENABLED=true` and running `sync`. Discord updates
also need the bridge enabled, both notices and Manage Threads in both forums.

A fix on `main` can close GitHub with `awaiting release` before delivery.
A branch-only fix needs verified delivery to close. The watcher checks
external availability on every declared platform against published tags,
matching catalogs and source containing the fix before announcing delivery
and archiving linked threads. A reopened issue needs a new fixing commit.
If GitHub closed but Discord didn't update, preserve the receipts and rerun
the watcher. Don't unlock the thread or post a second notification.
