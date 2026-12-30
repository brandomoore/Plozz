# Agent guidance

Plozz welcomes agent-assisted development. Contributors are responsible for
understanding, reviewing, and validating their changes, regardless of the tool or
model used. An agent's confidence is not a substitute for evidence.

Start with [CONTRIBUTING](.github/CONTRIBUTING.md) for setup and contribution
workflow. These instructions apply across the repository; keep machine-specific
configuration and credentials out of committed guidance.

## Understand the change

- Read the relevant code and module README before editing. Check the working
  tree and preserve unrelated or uncommitted work.
- For Discord screenshots and videos in issue reports or replies, use the
  [mirrored media reader](docs/discord-bridge.md#reading-mirrored-screenshots).
  Retrieve the original recording and choose the analysis method that best
  fits the report and available tools. Preview frames are optional.
- Trust code over comments and docs. If they disagree, fix or delete the text.
  Git keeps the history: don't add change logs, old behavior, dated test
  results or finished proposals to comments or docs.
- Keep changes focused on the requested behavior. Reuse existing helpers,
  ownership boundaries, naming, and error handling instead of creating a
  parallel implementation. A page or rail that loads content after its header
  follows the [page loading scaffold](docs/page-loading-scaffold.md) rather than
  growing another fetch/placeholder path.
- Put shared behavior in the appropriate `Feature*Core`, core, or runtime
  module; keep the app shells thin. See the
  [architecture map](.github/CONTRIBUTING.md#architecture).
- Use `MediaProvider` above the provider layer. Follow the
  [supported-source inventory](.github/CONTRIBUTING.md#supported-sources), not a
  Jellyfin/Plex-only model. Preserve every affected source and report intentional
  capability differences rather than silently dropping support.
- Preserve profile, account, server-user, and parental-authorization boundaries,
  including after asynchronous work. Reuse the existing settings models and
  profile-scoped stores for preferences.
- Identify affected platforms and availability gates. Shared Swift source does
  not automatically mean identical behavior on tvOS and iOS/iPadOS.
- Follow the existing native controls, focus behavior, accessibility, and
  reduced-effects fallbacks. Finalize UI behavior and source copy with the
  maintainer before starting translation work.

## Hero and navigation continuity

- Home and detail share one transparent-wordmark reveal: resolved logo plus a
  short crossfade. Home's Play/Watchlist row must remain usable immediately; do
  not gate the whole foreground on artwork.
- A Home hero slide that is already loaded must not fade or dim when the slide
  changes or when the page is pulled. First-load fades belong to the detail
  stage only.
- Reserve the slot for every asynchronously resolved hero action (for example
  the trailer button) from the first frame so Play does not move when it lands.
- Seed the detail stage only with landscape artwork. A portrait poster
  stretched into the landscape hero and then replaced by the backdrop reads as
  resizing.
- Scope shell navigation requests to the stack that owns them. Other tabs
  must keep their pushed pages and scroll positions.
- Keep these invariants covered by hosted/rendered tests; see
  [SwiftUI guidelines](docs/swiftui-guidelines.md#hero-continuity) and
  [page loading scaffold](docs/page-loading-scaffold.md#hero-stages).

For state ownership, cancellation, lifecycle adapters, and deterministic tests,
follow [state management](docs/state-management.md). Language, view, fixture,
and comment conventions live in the [Swift/SwiftUI guidelines](docs/swiftui-guidelines.md);
do not duplicate those rules here.

## Build and verify

Use `tools/generate-project.sh`, not bare XcodeGen. `project.yml` and
`Package.swift` are the source of truth; do not commit the generated Xcode project.
Use the supported toolchain and simulator runners described in
[CONTRIBUTING](.github/CONTRIBUTING.md#building--running) and
[CI](.github/workflows/ci.yml).

Select the smallest checks that cover the actual risk using
[the testing policy](docs/testing-policy.md). Add regression coverage for changed
behavior, check affected platforms and providers, and expand coverage when the
evidence requires it. Do not describe a focused run, skipped test, or missing
result as a full pass.

At each meaningful UI handoff (feature, fix or revision), run the
[visual review workflow](docs/feature-review.md) and **show the
result inline**. Scope feedback rounds to what changed, include motion when
it matters, and follow the small-change and reuse rules there. Never substitute
another screen or present stale evidence as current.

For user-facing work, start with the [feature map](docs/features/README.md).
[Verify](.github/skills/plozz-verification/SKILL.md) the viewer's actual task
on each affected surface and [maintain the map](.github/skills/maintain-plozz-verification/SKILL.md)
when the journey changes. Follow [Lauren Tan's approach](https://youtu.be/O_zcc6Xl12g?t=550):
prevent recurring mistakes in the design or a deterministic check before
adding another instruction. Gate transient states on data, never on timers.
Use [physical checks](docs/physical-device-checks.md) for hardware.

For performance work, measure the real workload before and after under comparable
conditions. Explain CPU, memory, I/O, and cancellation tradeoffs; a benchmark must
complete its intended work to count. Use the
[performance lab](docs/performance-lab.md) and
[debugging guide](docs/performance-debugging.md), not timing guesses or unbounded
background probes.

For localization, follow [source-string rules](docs/localization.md) and the
[reviewed translation pipeline](docs/translations.md). Do not hand-edit the string
catalog, skip independent translation review, or advance the source snapshot
before the required checks finish.

## Protect users and other work

- Keep secrets out of code, commits, logs, fixtures, and screenshots. Use the
  existing Keychain storage and secret-safe `PlozzLog` conventions.
- Surface errors through the existing typed errors, logging, and UI paths.
  Cancellation is not success; do not hide failures behind success-shaped defaults.
- Bound temporary servers, simulators, and profiling runs. Track resources you
  start and stop only those you own.
- Do not work around a blocked build by deleting unrelated outputs, purging
  shared developer caches, or resetting shared services. Preserve release evidence
  and follow the [build-lease protocol](docs/apple-maintenance-windows.md).
- Passive read-only diagnostics (such as `devicectl device info` / `copy from`,
  reading app-container logs/caches, and inspecting local or tracker/server
  watch-history state to diagnose a user-reported bug) do not require
  permission prompts; inspect directly without reducing local findings to
  redacted aggregate counts (keep personal media titles and account identifiers
  out of **committed repository files and public GitHub posts** only).
- Unless standing local authorization applies (for example, a dedicated local
  test device or app declared in private machine guidance, or a device the user
  asked you to deploy to or debug in the current session — which covers the full
  diagnose, diagnostic-relaunch, and fix-redeploy loop without step-by-step
  prompts), a code change alone does not authorize device installation,
  credential/signing changes, merging, or distribution. TestFlight/App Store
  delivery always requires explicit authorization and approved notes for the
  exact candidate; follow [release identity and delivery](docs/release-versioning.md)
  and the existing release pipeline.

## Hand off clearly

Before committing issue-related work, follow the
[commit issue-reference requirements](.github/CONTRIBUTING.md#commit-issue-references):
the fixing commit itself must reference the issue, not a separate issue comment.

Once your work is on `main`, leave no landed branch behind; see
[branch cleanup](.github/CONTRIBUTING.md#branch-cleanup).

Follow the issue and pull-request workflow in CONTRIBUTING. Explain the behavior
changed, relevant tradeoffs, checks actually run, and remaining limitations.
Distinguish simulator evidence from physical-device results, uploads from tester
availability, and a suspected cause from a demonstrated fix.

Keep detailed procedures in their existing documents and link to them here
instead of duplicating them.
