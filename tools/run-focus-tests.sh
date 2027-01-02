#!/usr/bin/env bash
# App-hosted tvOS focus tests. Package logic tests do not have an application scene.
set -euo pipefail
cd "$(dirname "$0")/.."
export GIT_CONFIG_PARAMETERS="${GIT_CONFIG_PARAMETERS-'safe.bareRepository=all'}"

source tools/lib/apple-build-lease.sh
acquire_apple_build_shared_lease "plozz/focus-tests"
install_apple_build_lease_traps
source tools/lib/swift-package-storage.sh
source tools/lib/local-build.sh
prepare_plozz_debug_project focus-tests
configure_plozz_package_resolution "${PLOZZ_FOCUS_PACKAGES:-${PLOZZ_CLONED_SOURCE_PACKAGES:-$PWD/.build/package-workspaces/focus-tests}}"
configure_plozz_shared_build_caches
configure_plozz_build_concurrency

if [[ -z "${PLOZZ_SIM_ID:-}" ]]; then
  PLOZZ_SIM_ID="$(xcrun simctl list devices available -j | python3 -c '
import json,sys
devices=[d for runtime,items in json.load(sys.stdin)["devices"].items()
         if "tvOS" in runtime for d in items if d.get("isAvailable")]
devices.sort(key=lambda d: d.get("state") != "Booted")
if not devices: sys.exit("No available tvOS simulator")
print(devices[0]["udid"])
')"
fi
python3 tools/run-bounded.py 300 "focus simulator startup" -- \
  xcrun simctl bootstatus "$PLOZZ_SIM_ID" -b

RESULTS="${PLOZZ_FOCUS_RESULTS:-$PWD/.build/focus-test-results}"
mkdir -p "$RESULTS"
RUN_DIR="$(mktemp -d "$RESULTS/Run-XXXXXXXX")"
BUILD_ARGS=(
  -project Plozz.xcodeproj -scheme PlozzFocusTests
  -destination "platform=tvOS Simulator,id=$PLOZZ_SIM_ID"
  -parallel-testing-enabled NO
  -derivedDataPath "${PLOZZ_FOCUS_DERIVED_DATA:-$PWD/.build/focus-shared-root-derived-data}"
  # Hosted timing assertions exercise optimized code while retaining DEBUG test seams.
  "${PACKAGE_RESOLUTION_ARGS[@]}" \
  ${PLOZZ_SHARED_CACHE_ARGS[@]+"${PLOZZ_SHARED_CACHE_ARGS[@]}"} \
  SWIFT_OPTIMIZATION_LEVEL=-O "$@" CODE_SIGNING_ALLOWED=NO
)
set +e
plozz_run_in_host_build_slot \
  python3 tools/run-bounded.py "${PLOZZ_FOCUS_BUILD_TIMEOUT:-2400}" "hosted focus build" -- \
  xcodebuild build-for-testing "${BUILD_ARGS[@]}" \
  ${PLOZZ_XCODE_JOBS_ARGS[@]+"${PLOZZ_XCODE_JOBS_ARGS[@]}"} \
  -resultBundlePath "$RUN_DIR/Build.xcresult" 2>&1 | tee "$RUN_DIR/build.log"
PIPE_STATUSES=("${PIPESTATUS[@]}")
if [[ "${PIPE_STATUSES[0]}" -ne 0 ]]; then exit "${PIPE_STATUSES[0]}"; fi
if [[ "${PIPE_STATUSES[1]}" -ne 0 ]]; then exit "${PIPE_STATUSES[1]}"; fi

set -e
release_plozz_project_lock
FILTERS=()
PLAYER=()
PLAYBACK=()
OTHER=()
for argument in "$@"; do
  case "$argument" in
    -only-testing:PlozzFocusTests/Player*) PLAYER+=("$argument") ;;
    -only-testing:PlozzFocusTests/Playback*|-only-testing:PlozzFocusTests/NativeSubtitlePresentationTests*) PLAYBACK+=("$argument") ;;
    -only-testing:PlozzFocusTests/*) OTHER+=("$argument") ;;
    -only-testing:*|-skip-testing:*) ;;
    *) continue ;;
  esac
  FILTERS+=("$argument")
done
MANIFEST="$(plozz_test_manifest "${PLOZZ_FOCUS_DERIVED_DATA:-$PWD/.build/focus-shared-root-derived-data}" PlozzFocusTests)"
DEADLINE=$((SECONDS + ${PLOZZ_FOCUS_TEST_TIMEOUT:-2400}))

run_host() {
  local RUN_DIR="$1" remaining=$((DEADLINE - SECONDS)) status
  shift
  if (( remaining <= 0 )); then echo "Hosted focus budget exhausted" >&2; return 124; fi
  mkdir -p "$RUN_DIR" || return 1
  DEVELOPER_DIR="$(plozz_test_developer_dir)" \
    python3 tools/run-bounded.py "$remaining" "hosted focus tests" -- \
    xcodebuild test-without-building -xctestrun "$MANIFEST" \
    -destination "platform=tvOS Simulator,id=$PLOZZ_SIM_ID" -parallel-testing-enabled NO \
    "$@" -collect-test-diagnostics on-failure \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 600 \
    -maximum-test-execution-time-allowance 600 \
    -resultBundlePath "$RUN_DIR/Test.xcresult" \
    2>&1 | tee "$RUN_DIR/xcodebuild.log"
  PIPE_STATUSES=("${PIPESTATUS[@]}")
  status=${PIPE_STATUSES[0]}
  if [[ "$status" -eq 0 ]]; then status=${PIPE_STATUSES[1]}; fi
  echo "Focus result bundle: $RUN_DIR/Test.xcresult"
  if ! python3 tools/run-bounded.py 30 "focus result summary" -- \
    xcrun xcresulttool get test-results summary --path "$RUN_DIR/Test.xcresult" > "$RUN_DIR/summary.json"; then
    echo "No readable hosted-test result; preserving the original failure and raw log." >&2
    if [[ "$status" -ne 0 ]]; then return "$status"; fi
    return 1
  fi
  python3 tools/xcresult-summary.py verdict "$RUN_DIR/summary.json" || return 1
  return "$status"
}

# Keep player focus, general UI and long-lived media sessions in separate processes.
if [[ "${GITHUB_ACTIONS:-}" == true ]] && (( ${#FILTERS[@]} &&
    ${#PLAYER[@]} + ${#PLAYBACK[@]} + ${#OTHER[@]} == ${#FILTERS[@]} )); then
  status=0
  if (( ${#PLAYER[@]} )); then run_host "$RUN_DIR/player" "${PLAYER[@]}" || status=$?; fi
  if (( ${#OTHER[@]} )); then run_host "$RUN_DIR/ui" "${OTHER[@]}" || status=$?; fi
  if (( ${#PLAYBACK[@]} )); then run_host "$RUN_DIR/playback" "${PLAYBACK[@]}" || status=$?; fi
  exit "$status"
fi
run_host "$RUN_DIR" ${FILTERS[@]+"${FILTERS[@]}"} || exit $?
