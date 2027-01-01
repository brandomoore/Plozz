#!/usr/bin/env bash
# Run Plozz's Swift Package unit tests on a tvOS Simulator — BUILD ONCE, RUN MANY.
#
# `swift test` cannot be used on macOS because AetherEngine's FFmpeg xcframeworks
# are tvOS-only. Instead we drive xcodebuild on a tvOS Simulator destination.
#
# ── Strategy (the speed win) ─────────────────────────────────────────────────
# The tests themselves execute in <1s; essentially all wall-clock is compile +
# simulator orchestration. Two things dominate a subset run's cost, and this
# runner cuts both:
#   1. Build scope. `xcodebuild -only-testing:<S>` filters which tests EXECUTE
#      but still BUILDS the whole `Plozz-Package` scheme (~30 modules + ~29 test
#      bundles + every heavy external dep). So a 2-suite run used to compile the
#      entire graph — ~90% of it wasted.
#   2. Redundant per-worktree work (dSYMs, index store, inactive archs).
# Strategy:
#   * Full sweep (no args, or every target): build Plozz-Package for testing,
#     then execute its xctestrun without reopening the package graph.
#   * Subset (any 1..N suites): synthesise an ephemeral SCOPED scheme whose
#     build+test actions list exactly the requested test targets, then
#     build that scheme for testing. Only those suites' dependency subtrees
#     compile — e.g. `CoreModelsTests ProviderPlexTests` builds ~7 targets, not
#     ~96. The scheme lives in the gitignored `.swiftpm/` and is removed on exit.
#   * All builds also pass lean settings (no dSYM / no index store / active arch
#     only); set PLOZZ_LEAN=0 to opt out.
# The list of test targets is discovered from `swift package dump-package`, so it
# is DATA-DRIVEN and stays correct as targets are added (e.g. the WebDAV work's
# MediaTransportWebDAVTests) — nothing here is hardcoded.
#
# ── Self-heal (preserved) ────────────────────────────────────────────────────
# The always-present `Plozz-Package` scheme is what makes build-once possible, but
# a stray generated `Plozz.xcodeproj` in the working copy shadows the Swift package
# so `Plozz-Package` won't resolve. When we need it and it's shadowed, we move the
# project aside and restore it on exit (normal, error, or signal).
#
# ── Flake handling ───────────────────────────────────────────────────────────
# If the run reports specific failed suite bundles, each failed suite is retried
# ONCE in isolation (covers the ProviderPlexTests StubHTTPClient timing race). A
# suite only counts as failed if it fails twice. A build/compile failure (no
# per-suite result) is NOT retried.
#
# Usage:
#   ./tools/run-tests.sh                       # full matrix, build-once
#   ./tools/run-tests.sh CoreModelsTests …     # named suites, build-once
#   PLOZZ_SIM_ID=<udid> ./tools/run-tests.sh   # pin a specific simulator
#   PLOZZ_PARALLEL=YES ./tools/run-tests.sh    # opt into parallel test execution
#                                              #   (default NO — see docs/testing-policy.md)
set -euo pipefail

cd "$(dirname "$0")/.."

# Keep the git config workaround that the rest of the build chain expects.
export GIT_CONFIG_PARAMETERS="${GIT_CONFIG_PARAMETERS-'safe.bareRepository=all'}"

source tools/lib/apple-build-lease.sh
acquire_apple_build_shared_lease "plozz/run-tests"
install_apple_build_lease_traps
source tools/lib/swift-package-storage.sh
source tools/lib/local-build.sh
# Package scheme discovery can temporarily move the generated project.
lock_plozz_build package-tests write

PARALLEL="${PLOZZ_PARALLEL:-NO}"
# Xcode's launcher can hang before any test starts. Locally, run the built bundles directly;
# CI keeps the xcresult.
PLOZZ_TEST_LAUNCHER="${PLOZZ_TEST_LAUNCHER:-${CI:+xcode}}"
PLOZZ_TEST_LAUNCHER="${PLOZZ_TEST_LAUNCHER:-direct}"

# --- Lean build settings for the test build (P3) ------------------------------
# These trim work that a simulator test build never needs: the index-while-
# building store (COMPILER_INDEX_STORE_ENABLE=NO), dSYM generation
# (DEBUG_INFORMATION_FORMAT=dwarf, not dwarf-with-dsym), and building for
# inactive architectures (ONLY_ACTIVE_ARCH=YES). They shave cold-build time and
# reduce CPU/IO footprint (which matters most when several worktrees build in
# parallel). Set PLOZZ_LEAN=0 to opt out (e.g. to profile with a dSYM).
LEAN_SETTINGS=()
if [[ "${PLOZZ_LEAN:-1}" != "0" ]]; then
  LEAN_SETTINGS=(
    COMPILER_INDEX_STORE_ENABLE=NO
    DEBUG_INFORMATION_FORMAT=dwarf
    ONLY_ACTIVE_ARCH=YES
  )
fi

# --- Hang watchdog + isolated DerivedData ------------------------------------
# xcodebuild can WEDGE indefinitely (0% CPU, no output) when it inherits a
# poisoned/contended build database — most often the shared
# ~/Library/Developer/Xcode/DerivedData when several worktrees or a previously
# force-killed build left it in a bad state. Because `xcodebuild test` has no
# built-in timeout, that manifests as a "build" that silently hangs forever.
#
# Two defenses, both here:
#   1. A locked per-worktree DerivedData dir, reused across suite selections.
#   2. A phase-specific no-output watchdog. A timeout fails the run without
#      deleting incremental products or retrying an expensive cold build.
PLOZZ_TEST_PLATFORM="${PLOZZ_TEST_PLATFORM:-tvos}"
PARSED_ARGS=()
for _arg in "$@"; do
  case "$_arg" in
    --macos) PLOZZ_TEST_PLATFORM=macos ;;
    --tvos) PLOZZ_TEST_PLATFORM=tvos ;;
    *) PARSED_ARGS+=("$_arg") ;;
  esac
done
if [[ "$PLOZZ_TEST_PLATFORM" != "tvos" && "$PLOZZ_TEST_PLATFORM" != "macos" ]]; then
  echo "run-tests.sh: unsupported PLOZZ_TEST_PLATFORM=$PLOZZ_TEST_PLATFORM (expected tvos or macos)" >&2
  exit 2
fi

if [[ "$PLOZZ_TEST_PLATFORM" == "macos" ]]; then
  PLOZZ_DERIVED_DATA="${PLOZZ_DERIVED_DATA:-$PWD/.build/test-derived-data-macos}"
else
  PLOZZ_DERIVED_DATA="${PLOZZ_DERIVED_DATA:-$PWD/.build/test-derived-data}"
fi
PLOZZ_TEST_RESULTS_DIR="${PLOZZ_TEST_RESULTS_DIR:-$PWD/.build/test-results}"
PLOZZ_CLONED_SOURCE_PACKAGES="${PLOZZ_CLONED_SOURCE_PACKAGES:-$PLOZZ_DERIVED_DATA/SourcePackages}"
configure_plozz_package_resolution "$PLOZZ_CLONED_SOURCE_PACKAGES"
configure_plozz_shared_build_caches
configure_plozz_build_concurrency
PLOZZ_HANG_SECS="${PLOZZ_HANG_SECS:-180}"
# Cold Swift batch compilation can stay quiet longer than a running test.
PLOZZ_COMPILE_HANG_SECS="${PLOZZ_COMPILE_HANG_SECS:-600}"
# How long to let xcodebuild wind down AFTER every test bundle has reported its
# result. Surviving tests can report success after a crash/restart, so these
# lines only start the teardown grace period; xcresult decides the verdict.
PLOZZ_VERDICT_GRACE="${PLOZZ_VERDICT_GRACE:-6}"
# Xcode can run simctl diagnose with a 600-second timeout before finalizing.
PLOZZ_RESULT_TIMEOUT="${PLOZZ_RESULT_TIMEOUT:-660}"
# Watchdog/grace poll granularity. Must divide into both budgets sensibly.
POLL_SECS="${PLOZZ_POLL_SECS:-2}"

# Recursively kill a process and all its descendants (xcodebuild's swift-frontend
# children don't die with the parent otherwise).
kill_tree() {
  local pid="$1" child
  for child in $(pgrep -P "$pid" 2>/dev/null || true); do kill_tree "$child"; done
  kill "$pid" 2>/dev/null || true
}


# --- Architecture layering guard (fast, data-driven) -------------------------
# Enforce the module-layering invariants before any (slow) compile/simulator
# orchestration. This is the chokepoint both CI and tools/test-fast.sh funnel
# through, so a forbidden module edge fails here too. Set PLOZZ_SKIP_ARCH_GUARD=1
# to bypass (the standalone CI step still runs it). See tools/arch-guard.py.
if [[ "${PLOZZ_SKIP_ARCH_GUARD:-0}" != "1" ]]; then
  python3 "$(dirname "$0")/arch-guard.py" || {
    echo "run-tests.sh: architecture layering guard FAILED — fix the module graph before testing."
    exit 1
  }
fi

# --- Test hygiene guard (fast, source-level) ---------------------------------
# Catches tests XCTest will never run — most importantly a `func testX` nested
# inside another function, which compiles, reads like a real test in review, and
# is silently never executed. Runs here so it costs ~0.5s before the expensive
# compile rather than being discovered months later. See tools/test-hygiene.py.
if [[ "${PLOZZ_SKIP_TEST_HYGIENE:-0}" != "1" ]]; then
  python3 "$(dirname "$0")/test-hygiene.py" || {
    echo "run-tests.sh: test hygiene guard FAILED — those tests do not run."
    exit 1
  }
fi

# --- Discover all test targets (data-driven) ---------------------------------
ALL_TESTS=()
while IFS= read -r T; do
  [[ -n "$T" ]] && ALL_TESTS+=("$T")
done < <(
  swift package dump-package | python3 -c '
import json,sys
manifest=json.load(sys.stdin)
for target in manifest.get("targets", []):
    if target.get("type") == "test":
        print(target["name"])
'
)
if [[ ${#ALL_TESTS[@]} -eq 0 ]]; then
  echo "run-tests.sh: FAILED to discover any test targets from Package.swift."
  exit 1
fi

SCHEMES=(${PARSED_ARGS[@]+"${PARSED_ARGS[@]}"})
if [[ ${#SCHEMES[@]} -eq 0 ]]; then
  SCHEMES=("${ALL_TESTS[@]}")
else
  ALL_TESTS_CSV="$(IFS=,; echo "${ALL_TESTS[*]}")"
  RESOLVED_SCHEMES=()
  while IFS= read -r T; do
    [[ -n "$T" ]] && RESOLVED_SCHEMES+=("$T")
  done < <(python3 tools/run-test-bundles.py --resolve-targets --tests-root "$PWD/Tests" --all-targets "$ALL_TESTS_CSV" "${SCHEMES[@]}")
  if [[ ${#RESOLVED_SCHEMES[@]} -gt 0 ]]; then
    SCHEMES=("${RESOLVED_SCHEMES[@]}")
  fi
fi

if [[ "$PLOZZ_TEST_PLATFORM" == "macos" ]]; then
  TEST_DESTINATION="platform=macOS,arch=arm64"
  PRODUCTS_SUBDIR="Debug"
  echo "Using native macOS arm64 (no simulator)"
else
  # --- Pick a tvOS simulator --------------------------------------------------
  if [[ -z "${PLOZZ_SIM_ID-}" ]]; then
    PLOZZ_SIM_ID=$(xcrun simctl list devices booted -j 2>/dev/null \
      | python3 -c 'import json,sys
d=json.load(sys.stdin)
for runtime,devs in d["devices"].items():
  if "tvOS" not in runtime: continue
  for dev in devs:
    if dev.get("state")=="Booted": print(dev["udid"]); sys.exit(0)' || true)
  fi
  if [[ -z "${PLOZZ_SIM_ID-}" ]]; then
    PLOZZ_SIM_ID=$(xcrun simctl list devices available -j \
      | python3 -c 'import json,sys
d=json.load(sys.stdin)
for runtime,devs in d["devices"].items():
  if "tvOS" not in runtime: continue
  for dev in devs:
    if dev.get("isAvailable") and "Apple TV" in dev["name"]:
      print(dev["udid"]); sys.exit(0)')
  fi
  echo "Using tvOS Simulator: $PLOZZ_SIM_ID"
  python3 tools/run-bounded.py "${PLOZZ_SIM_BOOT_TIMEOUT:-300}" "simulator startup" -- \
    xcrun simctl bootstatus "$PLOZZ_SIM_ID" -b
  TEST_DESTINATION="platform=tvOS Simulator,id=$PLOZZ_SIM_ID"
  PRODUCTS_SUBDIR="Debug-appletvsimulator"
fi

# --- Scheme resolution + self-heal -------------------------------------------
list_schemes() {
  xcodebuild "${PACKAGE_RESOLUTION_ARGS[@]}" -list -json 2>/dev/null | python3 -c '
import json,sys
try:
    d=json.load(sys.stdin)
except Exception:
    sys.exit(0)
for container in ("project","workspace"):
    info=d.get(container) or {}
    for s in info.get("schemes",[]):
        print(s)
'
}

MOVED_PROJECT=""
restore_project() {
  if [[ -n "$MOVED_PROJECT" && -e "$MOVED_PROJECT" ]]; then
    mv "$MOVED_PROJECT" "Plozz.xcodeproj"
    MOVED_PROJECT=""
  fi
}

# --- Scoped-scheme support (the subset speed win) ----------------------------
# `xcodebuild ... -only-testing:<S>` filters which tests EXECUTE but still BUILDS
# the entire `Plozz-Package` scheme (all ~30 library modules + all ~29 test
# bundles + every heavy external dep: swift-nio, swift-crypto/BoringSSL,
# AetherEngine, SMBClient, …). For a subset run that is ~90% wasted compile.
# SwiftPM only auto-exposes per-PRODUCT schemes (no per-test-target scheme), so
# to build ONLY the requested suites' dependency subtrees we synthesise an
# ephemeral shared scheme whose Build + Test actions list exactly those test
# targets; their subtrees resolve automatically. `.swiftpm/` is gitignored and
# each scheme is removed on exit, so nothing is left behind or committed.
SCOPED_SCHEME_DIR=".swiftpm/xcode/xcshareddata/xcschemes"
CREATED_SCHEMES=()
cleanup_scoped_schemes() {
  local s
  for s in "${CREATED_SCHEMES[@]:-}"; do
    [[ -n "$s" ]] && rm -f "$SCOPED_SCHEME_DIR/$s.xcscheme"
  done
  return 0   # never let the loop's last (possibly-false) test set the EXIT status
}

# make_scoped_scheme <scheme-name> <test-target>...
# Writes an ephemeral shared scheme that builds+tests only the given test
# targets (and, transitively, only the modules they depend on).
make_scoped_scheme() {
  local name="$1"; shift
  mkdir -p "$SCOPED_SCHEME_DIR"
  local build_entries="" testables="" s
  for s in "$@"; do
    build_entries+="         <BuildActionEntry buildForTesting = \"YES\" buildForRunning = \"NO\" buildForProfiling = \"NO\" buildForArchiving = \"NO\" buildForAnalyzing = \"NO\">
            <BuildableReference BuildableIdentifier = \"primary\" BlueprintIdentifier = \"${s}\" BuildableName = \"${s}\" BlueprintName = \"${s}\" ReferencedContainer = \"container:\"></BuildableReference>
         </BuildActionEntry>
"
    testables+="         <TestableReference skipped = \"NO\">
            <BuildableReference BuildableIdentifier = \"primary\" BlueprintIdentifier = \"${s}\" BuildableName = \"${s}\" BlueprintName = \"${s}\" ReferencedContainer = \"container:\"></BuildableReference>
         </TestableReference>
"
  done
  cat > "$SCOPED_SCHEME_DIR/$name.xcscheme" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion = "1600" version = "1.7">
   <BuildAction parallelizeBuildables = "YES" buildImplicitDependencies = "YES">
      <BuildActionEntries>
${build_entries}      </BuildActionEntries>
   </BuildAction>
   <TestAction buildConfiguration = "Debug" selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
${testables}      </Testables>
   </TestAction>
</Scheme>
EOF
  CREATED_SCHEMES+=("$name")
}

# True if every argument is a known test target (safe to build a scoped scheme).
all_are_test_targets() {
  local want found t
  for want in "$@"; do
    found=0
    for t in "${ALL_TESTS[@]}"; do [[ "$t" == "$want" ]] && { found=1; break; }; done
    [[ $found -eq 1 ]] || return 1
  done
  return 0
}

# Raw xcodebuild logs. Ephemeral by default; set PLOZZ_LOG_DIR to keep them (the
# per-test `Test Case ... passed (N seconds)` lines only exist in the raw log, so
# this is how you profile which individual tests are slow).
REMOVE_LOG_DIR=0
if [[ -n "${PLOZZ_LOG_DIR:-}" ]]; then
  LOG_DIR="$PLOZZ_LOG_DIR"
  mkdir -p "$LOG_DIR"
else
  LOG_DIR="$(mktemp -d)"
  REMOVE_LOG_DIR=1
fi

cleanup_run_tests() {
  local status=$?
  trap - EXIT HUP INT TERM
  restore_project
  cleanup_scoped_schemes
  if [[ "$REMOVE_LOG_DIR" == "1" ]]; then
    rm -rf "$LOG_DIR"
  fi
  if [[ "${APPLE_BUILD_LEASE_SIGNALLED:-0}" == "1" || "$status" -ne 0 ]]; then
    abandon_apple_build_lease
  elif ! release_apple_build_lease; then
    status=75
  fi
  exit "$status"
}
trap cleanup_run_tests EXIT

if ! AVAILABLE_SCHEMES="$(list_schemes)"; then
  echo "run-tests.sh: FAILED — Xcode couldn't read the package:" >&2
  xcodebuild "${PACKAGE_RESOLUTION_ARGS[@]}" -list 2>&1 | tail -8 >&2 || true
  exit 1
fi
scheme_exists() { grep -qxF -- "$1" <<<"$AVAILABLE_SCHEMES"; }

# Ensure `Plozz-Package` resolves; move a shadowing generated project aside if it
# blocks resolution (restored on exit). Returns 0 if Plozz-Package is usable.
ensure_package_scheme() {
  scheme_exists "Plozz-Package" && return 0
  if [[ -d "Plozz.xcodeproj" ]]; then
    echo "run-tests.sh: Plozz.xcodeproj is shadowing the Swift package — moving it aside so 'Plozz-Package' resolves (restored on exit)."
    MOVED_PROJECT="$(pwd)/.Plozz.xcodeproj.run-tests-aside"
    if [[ -e "$MOVED_PROJECT" || -L "$MOVED_PROJECT" ]]; then
      echo "run-tests.sh: existing project backup at $MOVED_PROJECT; refusing to overwrite it." >&2
      MOVED_PROJECT=""
      return 1
    fi
    mv "Plozz.xcodeproj" "$MOVED_PROJECT"
    AVAILABLE_SCHEMES="$(list_schemes)"
  fi
  scheme_exists "Plozz-Package"
}

# --- Run helpers --------------------------------------------------------------
SUMMARY_RE="Test Suite '.*\.xctest'|Executed [0-9]+ test|TEST (SUCCEEDED|FAILED)|^(PASS|FAIL|SKIP) |^     [^ ^]|^Not checked|packages passed|Failing tests:|error:|XCTAssert"

# A restarted bundle can print "passed" after skipping a crashed test.
failed_bundles_from_result() {
  if [[ -s "$1.summary.json" ]]; then
    python3 tools/xcresult-summary.py failed-targets "$1.summary.json"
  fi
}

# Count the distinct test bundles that have reported a bundle-level result.
# Unlike xcodebuild's final "** TEST FAILED **" banner — which is block-buffered
# and often only reaches the log when the process is killed — these lines are
# flushed as each bundle finishes, so they are a signal we can act on live.
reported_bundles_count() {
  grep -Eo "Test Suite '[A-Za-z0-9_]+\.xctest' (passed|failed)" "$1" 2>/dev/null \
    | sed -E "s/Test Suite '([A-Za-z0-9_]+)\.xctest'.*/\1/" | sort -u | grep -c . || true
}

# Running from the built manifest keeps SwiftPM graph refreshes from invalidating
# test-bundle blueprints while Xcode 27 launches later bundles in a long matrix.
_xcb_build_and_test() {
  local result_dir="$1"; shift
  local scheme="" previous="" arg
  local test_args=(-collect-test-diagnostics never) manifests=()
  for arg in "$@"; do
    if [[ "$previous" == "-scheme" ]]; then scheme="$arg"; fi
    case "$arg" in
      -only-testing:*|-skip-testing:*) test_args+=("$arg") ;;
    esac
    previous="$arg"
  done
  if [[ -z "$scheme" ]]; then
    echo "run-tests.sh: missing scheme for build-for-testing." >&2
    return 1
  fi
  plozz_run_in_host_build_slot xcodebuild build-for-testing "$@" \
    -resultBundlePath "$result_dir/Build.xcresult" \
    -destination "$TEST_DESTINATION" \
    -parallel-testing-enabled "$PARALLEL" \
    -derivedDataPath "$PLOZZ_DERIVED_DATA" \
    "${PACKAGE_RESOLUTION_ARGS[@]}" \
    ${PLOZZ_SHARED_CACHE_ARGS[@]+"${PLOZZ_SHARED_CACHE_ARGS[@]}"} \
    ${PLOZZ_XCODE_JOBS_ARGS[@]+"${PLOZZ_XCODE_JOBS_ARGS[@]}"} \
    ${LEAN_SETTINGS[@]+"${LEAN_SETTINGS[@]}"} \
    CODE_SIGNING_ALLOWED=NO || return $?

  for arg in "$PLOZZ_DERIVED_DATA/Build/Products/${scheme}_"*.xctestrun; do
    [[ ! -f "$arg" ]] || manifests+=("$arg")
  done
  if [[ ${#manifests[@]} -ne 1 ]]; then
    echo "run-tests.sh: expected exactly one built xctestrun for $scheme; found ${#manifests[@]}." >&2
    return 1
  fi
  touch "$result_dir/executing-tests" || return 1
  if [[ "${PLOZZ_TEST_LAUNCHER:-xcode}" == direct ]]; then
    bundle_args=(--platform "$PLOZZ_TEST_PLATFORM" --products "$PLOZZ_DERIVED_DATA/Build/Products/$PRODUCTS_SUBDIR" --results "$result_dir" --silence "$PLOZZ_HANG_SECS")
    if [[ "$PLOZZ_TEST_PLATFORM" == "tvos" ]]; then
      bundle_args+=(--simulator "$PLOZZ_SIM_ID")
    fi
    python3 tools/run-test-bundles.py "${bundle_args[@]}" "${SCHEMES[@]}"
    return
  fi
  xcodebuild test-without-building -xctestrun "${manifests[0]}" \
    -destination "$TEST_DESTINATION" \
    -parallel-testing-enabled "$PARALLEL" \
    -resultBundlePath "$result_dir/Test.xcresult" \
    "${test_args[@]}"
}

# _xcb_once <log> <xcb-arg>...  -> runs one xcodebuild test invocation with a
# no-progress watchdog. Returns xcodebuild's exit status, or 124 if the watchdog
# killed it for exceeding the current phase's no-output budget.
_xcb_once() {
  local log="$1"; shift
  local result_dir result_bundle summary="$log.summary.json"
  mkdir -p "$PLOZZ_TEST_RESULTS_DIR" || return 1
  result_dir=$(mktemp -d "$PLOZZ_TEST_RESULTS_DIR/Run-XXXXXXXX") || return 1
  result_bundle="$result_dir/Test.xcresult"
  : > "$log"
  : > "$summary"
  _xcb_build_and_test "$result_dir" "$@" > "$log" 2>&1 &
  local xcb_pid=$!

  # Live-stream the summary lines so the run always shows progress (never a
  # silent multi-minute hang with no feedback).
  /usr/bin/python3 tools/lib/follow-test-log.py "$log" "$SUMMARY_RE" &
  local tail_pid=$!

  # Reset the silence clock when the newly built manifest starts executing.
  #
  # Console summaries start the grace period, not a success verdict. Do not
  # interrupt result finalization: only reap teardown once xcresult is readable.
  local last_size=-1 stalled=0 hung=0 size verdict_wait=0 reported_at=-1 reaped_after_verdict=0
  local phase=compile silence_limit=$PLOZZ_COMPILE_HANG_SECS
  while kill -0 "$xcb_pid" 2>/dev/null; do
    sleep "$POLL_SECS"
    if [[ $phase == compile && -f "$result_dir/executing-tests" ]]; then
      phase=test
      silence_limit=$PLOZZ_HANG_SECS
      # The bundle runner enforces its own limit for each bundle.
      [[ "${PLOZZ_TEST_LAUNCHER:-xcode}" != direct ]] || silence_limit=86400
      last_size=-1
      stalled=0
    fi
    if [[ ${EXPECTED_BUNDLES:-0} -gt 0 ]] \
       && [[ $(reported_bundles_count "$log") -ge ${EXPECTED_BUNDLES} ]]; then
      [[ $reported_at -lt 0 ]] && reported_at=$SECONDS
      verdict_wait=$(( SECONDS - reported_at ))
      if [[ $verdict_wait -ge $PLOZZ_VERDICT_GRACE ]]; then
        if [[ -f "$result_bundle/Info.plist" ]] \
           && python3 tools/run-bounded.py 30 "xcresult finalization" -- \
                xcrun xcresulttool get test-results summary --path "$result_bundle" \
                > "$summary" 2> "$log.result-error.log" \
           && python3 tools/xcresult-summary.py failed-targets "$summary" \
                > /dev/null 2>> "$log.result-error.log"; then
          echo "" >&2
          echo "run-tests.sh: all ${EXPECTED_BUNDLES} test bundle(s) reported and xcresult is readable — reaping stalled teardown." >&2
          kill_tree "$xcb_pid"
          reaped_after_verdict=1
          break
        fi
        if [[ $verdict_wait -ge $PLOZZ_RESULT_TIMEOUT ]]; then
          echo "run-tests.sh: FAILURE — xcresult did not finalize within ${PLOZZ_RESULT_TIMEOUT}s." >&2
          kill_tree "$xcb_pid"
          hung=1
          break
        fi
      fi
    fi
    size=$(stat -f%z "$log" 2>/dev/null || echo 0)
    if [[ "$size" == "$last_size" ]]; then
      stalled=$(( stalled + POLL_SECS ))
      if [[ $stalled -ge $silence_limit ]]; then
        echo "" ; echo "run-tests.sh: WATCHDOG — no $phase output for ${silence_limit}s; stopping xcodebuild." >&2
        kill_tree "$xcb_pid"
        hung=1
        break
      fi
    else
      stalled=0
      last_size="$size"
    fi
  done

  local status
  wait "$xcb_pid" 2>/dev/null; status=$?
  # The follower has no children and exits on its own if the runner dies.
  kill "$tail_pid" 2>/dev/null || true
  wait "$tail_pid" 2>/dev/null || true
  if [[ $hung -eq 1 ]]; then
    return 124
  fi
  if [[ "${PLOZZ_TEST_LAUNCHER:-xcode}" == direct ]]; then
    return "$status"
  fi
  echo "run-tests.sh: result bundle: $result_bundle"
  if [[ $reaped_after_verdict -ne 1 ]] \
     && ! python3 tools/run-bounded.py 180 "xcresult summary" -- \
       xcrun xcresulttool get test-results summary --path "$result_bundle" > "$summary"; then
    echo "run-tests.sh: FAILURE — no readable xcresult; console summaries cannot prove success." >&2
    return 1
  fi
  python3 tools/xcresult-summary.py verdict "$summary" || return 1
  if [[ $reaped_after_verdict -eq 1 ]]; then
    [[ ${EXPECTED_BUNDLES:-0} -gt 0 ]] \
      && [[ $(reported_bundles_count "$log") -ge ${EXPECTED_BUNDLES} ]] && return 0
    echo "run-tests.sh: FAILURE — the interrupted run did not report every requested bundle." >&2
    return 1
  fi
  return $status
}

# xcodebuild_test preserves the watchdog's failure and all incremental products.
xcodebuild_test() {
  local status=0
  _xcb_once "$@" || status=$?
  if [[ $status -eq 124 ]]; then
    echo "run-tests.sh: watchdog timeout; keeping DerivedData for the next run." >&2
  fi
  return "$status"
}

# --- Decide the build strategy ------------------------------------------------
# A set is "full" if it equals every discovered test target.
is_full_set() {
  [[ ${#SCHEMES[@]} -eq ${#ALL_TESTS[@]} ]] || return 1
  local sorted_req sorted_all
  sorted_req="$(printf '%s\n' "${SCHEMES[@]}" | sort -u)"
  sorted_all="$(printf '%s\n' "${ALL_TESTS[@]}" | sort -u)"
  [[ "$sorted_req" == "$sorted_all" ]]
}

MAIN_LOG="$LOG_DIR/main.log"
STATUS=0

if is_full_set; then
  # Full matrix (CI / pre-merge gate): build the whole package once — one
  # compile, one orchestration, every suite.
  if ! ensure_package_scheme; then
    echo "run-tests.sh: FAILED — 'Plozz-Package' scheme is unavailable and could not be resolved (needed for a build-once run)."
    exit 1
  fi
  echo "=== FULL matrix via Plozz-Package (build once, ${#ALL_TESTS[@]} suites) ==="
  EXPECTED_BUNDLES=${#ALL_TESTS[@]}
  xcodebuild_test "$MAIN_LOG" -scheme "Plozz-Package" || STATUS=$?
elif all_are_test_targets "${SCHEMES[@]}"; then
  # Subset: build ONLY the requested suites' dependency subtrees via an
  # ephemeral scoped scheme. Skips the ~90% of the module graph (and all the
  # heavy external deps) that the requested suites don't touch. The scoped
  # scheme lives in the package's .swiftpm dir, so the package must be the
  # resolved container — move a shadowing generated Plozz.xcodeproj aside first.
  if ! ensure_package_scheme; then
    echo "run-tests.sh: FAILED — could not resolve the Swift package (needed to build a scoped subset)."
    exit 1
  fi
  SCOPED_SCHEME="_PlozzScoped_$$"
  make_scoped_scheme "$SCOPED_SCHEME" "${SCHEMES[@]}"
  echo "=== ${#SCHEMES[@]} suite(s) via scoped scheme (build only their subtrees): ${SCHEMES[*]} ==="
  EXPECTED_BUNDLES=${#SCHEMES[@]}
  xcodebuild_test "$MAIN_LOG" -scheme "$SCOPED_SCHEME" || STATUS=$?
else
  # At least one requested name isn't a known test target — fall back to the
  # safe build-once path (which tolerates/filters via -only-testing).
  if ! ensure_package_scheme; then
    echo "run-tests.sh: FAILED — 'Plozz-Package' scheme is unavailable and could not be resolved (needed for a build-once run)."
    exit 1
  fi
  XCB=(-scheme "Plozz-Package")
  echo "=== ${#SCHEMES[@]} suite(s) via Plozz-Package (build once): ${SCHEMES[*]} ==="
  for S in "${SCHEMES[@]}"; do XCB+=(-only-testing:"$S"); done
  EXPECTED_BUNDLES=${#SCHEMES[@]}
  xcodebuild_test "$MAIN_LOG" "${XCB[@]}" || STATUS=$?
fi

# --- Retry-once for flaky suites ---------------------------------------------
if [[ $STATUS -ne 0 ]]; then
  if [[ $STATUS -eq 124 ]]; then exit 124; fi
  if [[ "$PLOZZ_TEST_LAUNCHER" == direct ]]; then
    echo "FAILURE: see the errors above."
    exit 1
  fi
  if [[ $(reported_bundles_count "$MAIN_LOG") -lt ${EXPECTED_BUNDLES} ]]; then
    echo "FAILURE: the run did not finish every requested bundle. An isolated retry cannot complete the matrix."
    exit 1
  fi
  FAILED=()
  while IFS= read -r S; do
    [[ -n "$S" ]] && FAILED+=("$S")
  done < <(failed_bundles_from_result "$MAIN_LOG")
  if [[ ${#FAILED[@]} -eq 0 ]]; then
    echo "FAILURE: the test run failed but no per-suite result was found (build/compile error, or the run was aborted). Not retrying."
    exit 1
  fi
  echo ""
  echo "run-tests.sh: ${#FAILED[@]} suite(s) failed: ${FAILED[*]} — retrying each once in isolation (flake guard)."
  if ! ensure_package_scheme; then
    echo "FAILURE: cannot retry — 'Plozz-Package' scheme is unavailable."
    exit 1
  fi
  STILL_FAILED=()
  for S in "${FAILED[@]}"; do
    echo "=== retry: $S ==="
    RETRY_LOG="$LOG_DIR/retry-$S.log"
    # Retry the single failing suite in isolation. Prefer a scoped scheme (build
    # only that suite's subtree); fall back to Plozz-Package if it isn't a known
    # test target (e.g. an unexpected bundle name in the log).
    if all_are_test_targets "$S"; then
      RETRY_SCHEME="_PlozzRetry_${$}_${S}"
      make_scoped_scheme "$RETRY_SCHEME" "$S"
      RETRY_ARGS=(-scheme "$RETRY_SCHEME")
    else
      RETRY_ARGS=(-scheme "Plozz-Package" -only-testing:"$S")
    fi
    EXPECTED_BUNDLES=1
    if xcodebuild_test "$RETRY_LOG" "${RETRY_ARGS[@]}"; then
      echo "  -> $S PASSED on retry (flake)."
    else
      echo "  -> $S FAILED again."
      STILL_FAILED+=("$S")
    fi
  done
  if [[ ${#STILL_FAILED[@]} -ne 0 ]]; then
    echo "FAILURE: ${#STILL_FAILED[@]} suite(s) failed twice: ${STILL_FAILED[*]}"
    exit 1
  fi
  echo "All previously-failing suites passed on retry."
fi

if [[ "$PLOZZ_TEST_LAUNCHER" == direct ]]; then
  echo "No failures. Check the lines above for skipped packages."
else
  echo "All test suites passed."
fi
