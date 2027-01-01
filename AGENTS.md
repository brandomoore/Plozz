# Plozz

## Product principles

1. **Performance first.** Prioritize input and playback over background work.
   Aim for [visible feedback within 50 ms at p95](docs/performance-debugging.md#interaction-response).
2. **Beautiful and effortless.** Let the media lead. Keep controls stable,
   motion smooth and interruptible, and the viewer's place intact.
3. **One product, native everywhere.** Share decisions like what to resume.
   Adapt touch, remote focus, menus and windows to each device.
4. **Improve by subtraction.** Find the friction in the app or development
   process. Try the simplest change, compare before and after, and keep
   only what demonstrably helps.

## Keep changes small

- Start with the existing owner. Can one decision replace several fixes?
  Before handing off, cut redundant state, wrappers and options. Keep clear
  names, error handling and tests.
- Default to no comments. Explain only a constraint the code can't express,
  in three lines or fewer. Preserve legal notices and tooling directives.

## Before editing

- Check the working tree and leave other people's uncommitted work alone.
- For viewer-facing work, start with the [feature map](docs/features/README.md).
  Compare its promise to the code and running app. Correct stale guidance.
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

- Run `tools/check.sh` before each commit. For package tests: `tools/run-tests.sh <Suite>`.
- Choose tests by [risk](docs/testing-policy.md). A bug fix needs a test that fails
  without the fix. Test what the app does, not its source text.
- [Verify viewer-facing changes](.github/skills/plozz-verification/SKILL.md) on each
  affected surface, then [show the result](docs/feature-review.md). Update the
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
