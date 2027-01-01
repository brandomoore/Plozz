# Choosing checks for Plozz

Start with the outcome that could break. Find the [user journey](features/README.md)
and choose the smallest check that would catch the failure. For a running app,
use [plozz-verification](../.github/skills/plozz-verification/SKILL.md).
Read only the relevant procedure below. A test name is not evidence.

## Which check?

| Risk | Start here | What it cannot prove |
| --- | --- | --- |
| Shared rule, persistence or cancellation | [Package tests](../.github/CONTRIBUTING.md#tests) with controlled inputs | UI or actual service delivery |
| Layout, native focus or lifecycle | Hosted test on each affected platform | Real remote, device timing or other platforms |
| Navigation, controls or gestures | [UI probes](agent-device-debugging.md#warm-ui-sessions) or interaction tests | Paths bypassed by setup |
| Appearance or motion | [Visual review](feature-review.md) | Correct side effects |
| Server state or decoded playback | [Live checks](live-checks.md) or [provider playback](provider-playback-tests.md) | Other accounts, formats or providers |
| Performance | [Performance lab](performance-lab.md), comparable completed workloads | Device performance from simulator timing |
| Hardware-specific behavior | [Physical checks](physical-device-checks.md) | A simulator is not a substitute |

Use iOS 27 for primary iPhone and iPad verification. Use older supported
runtimes for compatibility, especially availability gates and lifecycle changes.
Don't replace a blocked primary run with an older OS pass. For shared changes,
check affected shells and providers, not just the easiest one to run.

## Run only what matters

Follow [build setup](../.github/CONTRIBUTING.md#building--running). Use an owned
simulator UUID in `PLOZZ_SIM_ID` for the selected platform. Serialize builds
in a checkout. Keep playback muted.

- [Quick checks](../.github/workflows/quick-checks.yml) run `tools/check.sh --portable`
  on Linux for branch pushes and fork PRs, outside the Apple queue. This checks
  Swift syntax, module boundaries, source hygiene, feature maps, Settings search, localization,
  test partitions and tooling. It does not build the app or run Apple tests.
- `tools/check.sh` runs the fast guards, including Settings search, without
  building the app. `tools/check.sh --ci` runs the full preflight used by
  both the local `main` push hook and GitHub, including host regression tests.
- `tools/with-sim.py <tvos|ios|ipad> -- <command...>` acquires a warm,
  lock-serialized pooled simulator (`Plozz-Pool-*`) and exports `PLOZZ_SIM_ID`
  automatically so sessions don't create or cold-boot disposable simulators.
- `python3 tools/ratchet-guard.py --list timed-wait` locates production sleeps.
  Use data or focus events for readiness. After removing delays, run
  `python3 tools/ratchet-guard.py --update` to lower the limit.
- Preview package selection with `tools/test-fast.sh --dry-run`. Pass named
  suites to `tools/run-tests.sh`; no names selects the full package matrix.
  For pure-Swift package suites (providers, trackers, networking, metadata,
  watch-state logic), pass `--macos` (`tools/run-tests.sh --macos <Suites...>`)
  to run natively on macOS `arm64` via `xcrun xctest` with zero simulator boot.
  Locally it runs built bundles directly in parallel (`PLOZZ_TEST_BUNDLE_JOBS=4`
  default), avoiding Xcode's test launcher, which can hang. Results are in
  `results.json` beside the logs. Set `PLOZZ_TEST_LAUNCHER=xcode` when you need
  an `.xcresult`.
- For hosted checks use `tools/xcbuild.sh` with `test` (or `test-without-building`
  for fast repeat `-only-testing:Target/Class/Method` runs on unchanged code
  without waiting on a build slot). Choose the scheme in [project.yml](../project.yml).
  Use the [platform drivers](../.github/skills/plozz-verification/SKILL.md#choose-drivers)
  for host setup. Use a feature's example only if it exercises the affected
  path. Group related selectors in one invocation for the same host.
- For tooling, run the affected host tests. For CI changes check
  `actionlint .github/workflows/ci.yml` and `tools/check.sh --ci`.
  [CI](../.github/workflows/ci.yml) defines the required jobs.
  Two of five standard Xcode queues run focus tests. Each shard builds once
  and runs the Playback suites after the UI checks in a fresh host under the same time limit.
  The other three pair package shards with the app, iPhone and Mac jobs. Preflight queues separately but
  counts toward the same account-wide macOS limit. A push to
  `main` never cancels a running check: it finishes, then the newest waiting
  commit goes next. Elsewhere a new run replaces the older first attempt. A
  retry cannot displace a newer commit.
  For pushes and same-repository manual runs, [runner recovery](../.github/workflows/ci-retry.yml)
  retries up to twice only when GitHub confirms it never assigned an Apple
  runner. For a failed check, use `gh run view RUN_ID --log-failed` and
  reproduce the first failing check. Skipped downstream jobs aren't failures
  of those suites. Verify the fix on the branch before landing again.
- Ordinary docs edits need link and recipe checks, not an app sweep.

## What counts as a pass?

Require the expected checks to execute. Inspect the runner exit and structured
results, not just console totals. For Xcode, use the printed bundle path:
`xcrun xcresulttool get test-results tests --path "$RESULT"`. A missing,
empty, interrupted or skipped check is not a pass. Preserve failure evidence.
Diagnose assertions before rerunning. Bound infrastructure retries; don't
erase shared caches, restart services or replay an uncertain write.

Write regressions against observable effects, independent of implementation.
Use [controlled clocks and transitions](state-management.md) for shared logic;
wait for the real event with a deadline that fails, not sleeps or yield counts.
For UI transitions, assert the starting state and intermediate rendered state
where relevant. A final screenshot alone can't prove continuity.

## Opt-in tracker acceptance

Use [dedicated accounts](features/README.md#live-test-setup) and the
[Watch History checks](features/watch-history.md). Compare independent
before/after reads, including destinations that must stay unchanged. A local
row or success response doesn't establish delivery. Use the [tracker
preflight](provider-playback-tests.md#publicmetadb-tracking-acceptance-independent-preflight)
only for its supported scope. Missing setup blocks the claim.

## Landing and distribution

Select by risk, not a blanket full sweep. Keep architecture, hygiene,
localization, clean-tree and fresh-main checks. Reuse evidence only for
matching consumed source, configuration, dependencies, toolchain, runtime
and command, with original results intact. A newer failure supersedes a pass.
Use the [landing workflow](../.github/CONTRIBUTING.md) and preserve build
[leases](apple-maintenance-windows.md).

For [TestFlight](release-versioning.md#build-and-distribute), assess the net
change since the last distributed build. Record checks, omissions and remaining
risks. Freeze the approved revision and notes; reassess changes before shipping.
Keep translation review, archive identity, signing, symbol uploads and delivery
checks. A merge isn't distribution. Never distribute without explicit approval.
