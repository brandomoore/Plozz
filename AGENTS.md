# Agent guidance

Plozz is built with coding agents. The person or agent making a change owns
understanding it and proving it works.

## What to trust

1. **Code** says what the app does.
2. The [feature map](docs/features/README.md) says what a viewer should be able to do.
3. **Running it** shows whether those match.

When prose disagrees with code, correct or delete it. Git keeps the history.

## Keep changes small

- Start with the existing owner. Can deleting a workaround or changing one
  decision solve the whole problem? Share behavior across platforms; keep
  platform presentation in the shells.
- Before handing off, remove anything the current behavior doesn't need:
  duplicate paths, pass-through wrappers, speculative options and extra state.
  Keep clear names, failure handling and tests. Don't compress code to save lines.
- Default to no comments. Explain only a constraint the code can't express,
  in three lines or fewer. Preserve legal notices and tooling directives.

## Before editing

- Check the working tree and leave other people's uncommitted work alone.
- Read the code and its module README. [CONTRIBUTING](.github/CONTRIBUTING.md)
  covers setup, sources and [module ownership](.github/CONTRIBUTING.md#architecture).
- Consider every [supported source](.github/CONTRIBUTING.md#supported-sources) and
  platform a change touches. Use `MediaProvider` above the provider layer. Say so
  when something can't work somewhere.
- Never hand-edit the string catalog or commit the generated Xcode project. Use the
  [translation pipeline](docs/translations.md) and `tools/generate-project.sh`.
- Settle design and English wording with the maintainer before translating.
- Discord images and videos in issues: use the
  [mirrored media reader](docs/discord-bridge.md#reading-mirrored-screenshots).

If you catch yourself repeating an instruction, prevent the mistake in the design
or a check instead of adding another sentence here.

## Prove it

- Run `tools/check.sh` before each commit. It lists affected surfaces and
  checks for copied shell logic. [Record the journey](docs/testing-policy.md#record-a-journey) before landing app code.
- `tools/run-tests.sh <Suite>` runs package tests on a simulator.
- Choose tests by [risk](docs/testing-policy.md). A bug fix needs a test that fails
  without the fix. Test what the app does, not its source text.
- For anything a viewer can see or do,
  [verify it in the running app](.github/skills/plozz-verification/SKILL.md) on each
  affected platform, then [show the result](docs/feature-review.md). Update the
  [feature map](.github/skills/maintain-plozz-verification/SKILL.md) when a journey changes.
- Measure performance work before and after with the [performance lab](docs/performance-lab.md).
- A skipped, missing or partial run isn't a pass. Say what you didn't check.

## Hero and navigation continuity

These have regressed repeatedly. Cover changes with hosted tests.

- Home's Play and Watchlist work immediately. Never hold them back for artwork.
- A loaded Home hero doesn't fade or dim when the slide changes or the page moves.
- Reserve space for buttons that arrive late, such as Trailer, so Play stays put.
- Start a detail page with landscape art only. A stretched poster looks like resizing.
- Navigation requests affect only their own tab. Other tabs keep their pages and scroll.
- Drive [loading states](docs/page-loading-scaffold.md) from data, never from timers.

## Protect users and other work

- Keep secrets out of code, commits, logs, fixtures and screenshots. Use Keychain
  storage and `PlozzLog`. Keep personal titles and account names out of commits
  and public posts.
- Keep profiles, accounts, server users and parental approval separate, including
  after asynchronous work. Recheck before showing or writing anything.
- Show failures through the existing error UI. Cancellation isn't success.
- Stop only the simulators, servers and builds you started. Never clear shared
  caches or other people's builds to unblock yourself; follow the
  [build lease](docs/apple-maintenance-windows.md).
- Reading logs, caches and diagnostics on a local device needs no permission.
- A code change doesn't authorize installing on a device, changing signing, merging
  or distributing. A device the user named this session, or one covered by private
  machine guidance, is authorized for the whole debugging loop. TestFlight and App
  Store releases always need explicit approval of the exact build and
  [notes](docs/release-versioning.md).

## Hand off

- Put `Refs #N` in the fixing commit itself; see
  [issue references](.github/CONTRIBUTING.md#commit-issue-references).
- Say what changed for the viewer, what you ran and what remains uncertain. Separate
  simulator from device results, and a suspected cause from a proven one.
