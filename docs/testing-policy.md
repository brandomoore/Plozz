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

- `tools/check.sh` runs every fast guard without building.
- `python3 tools/ratchet-guard.py --list timed-wait` locates production sleeps.
  Use data or focus events for readiness. After removing delays, run
  `python3 tools/ratchet-guard.py --update` to lower the limit.
- Preview package selection with `tools/test-fast.sh --dry-run`. Pass named
  suites to `tools/run-tests.sh`; no names selects the full package matrix.
  Locally it runs built bundles directly, avoiding Xcode's test launcher,
  which can hang. Results are in `results.json` beside the logs. Set
  `PLOZZ_TEST_LAUNCHER=xcode` when you need an `.xcresult`.
- For hosted checks use `tools/xcbuild.sh` with `test` and
  `-only-testing:Target/Class/Method`. Choose the scheme in [project.yml](../project.yml).
  Use the [platform drivers](../.github/skills/plozz-verification/SKILL.md#choose-drivers)
  for host setup. Use a feature's example only if it exercises the affected
  path. Group related selectors in one invocation for the same host.
- For tooling, run the affected host tests. For CI changes check
  `actionlint .github/workflows/ci.yml` and
  `python3 -m unittest discover -s tools/tests -p 'test_ci_pipeline.py'`.
  [CI](../.github/workflows/ci.yml) defines the required jobs.
  Branches share three Xcode slots and a separate preflight slot. Pending
  jobs wait their turn. A new run supersedes an older first attempt on the
  same ref, but a retry cannot displace a newer commit.
  For pushes and same-repository manual runs, [runner recovery](../.github/workflows/ci-retry.yml)
  retries up to twice only when GitHub confirms it never assigned an Apple
  runner. A failed build or test requires investigation, not another dispatch.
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

### Record a journey

`tools/check.sh` shows which apps build the changed code, using the SwiftPM
and XcodeGen graphs. Check the actual route on each affected surface. After
committing, record the [feature ID](features/README.md) and the `Test evidence:`
paths printed by `tools/xcbuild.sh test`:

```bash
python3 tools/verify-change.py --journey details-actions \
  --run "$PHONE_RESULT" --run "$PAD_RESULT" --run "$TV_RESULT" --run "$MAC_RESULT"
```

Use `--manual tv "$CAPTURE" "Selected Play; the matching movie started"`
for a probe or device check. Use distinct, private artifacts. Surface names
are `iphone`, `ipad`, `tv`, `mac`. For an overinclusive build graph, use
`--unaffected ipad "The changed button is iPhone-only"`. A blocked test
isn't an unaffected platform. For a purely internal change use `--internal`
with the reason instead of `--journey`.

The local `.githooks/pre-push` checks the exact update to `main`, not branch
pushes. It reopens the results, rejects skips and stale inputs, and checks
manual artifacts against the local record in `.build/verification/`. It
can't judge whether an assertion or a manual observation proves the journey.
After a rebase, record again. Never commit private evidence.

### Release checks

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
