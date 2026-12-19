#!/usr/bin/env bash
# Local incremental Debug builds only. Device deployment and distribution
# have their own entrypoints and never consume these products.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  echo "Usage: tools/xcbuild.sh macos|ios|tvos [--regen] [-scheme NAME] [build|build-for-testing|test] [-only-testing:TARGET[/CLASS[/METHOD]] ...]" >&2
  echo "For iOS or tvOS tests, set PLOZZ_SIM_ID to your own simulator UUID." >&2
}

platform="${1:-}"
case "$platform" in
  macos) scheme=PlozzMac; destination="platform=macOS,arch=arm64" ;;
  ios) scheme=PlozziOS; sdk="iOS Simulator" ;;
  tvos) scheme=Plozz; sdk="tvOS Simulator" ;;
  -h|--help) usage; exit 0 ;;
  *) usage; exit 2 ;;
esac
shift
action=build
regen=0
filters=()
while (( $# )); do
  case "$1" in
    --regen) regen=1 ;;
    -scheme)
      [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || { usage; exit 2; }
      scheme="$2"; shift ;;
    build|test|build-for-testing) action="$1" ;;
    -only-testing:?*|-skip-testing:?*) filters+=("$1") ;;
    *) usage; exit 2 ;;
  esac
  shift
done
if [[ "$action" == build && ${#filters[@]} -gt 0 ]]; then usage; exit 2; fi
if [[ "$platform" != macos ]]; then
  if [[ -n "${PLOZZ_SIM_ID:-}" ]]; then
    destination="platform=$sdk,id=$PLOZZ_SIM_ID"
  elif [[ "$action" == test ]]; then
    usage; exit 2
  else
    destination="generic/platform=$sdk"
  fi
fi

export GIT_CONFIG_PARAMETERS="'safe.bareRepository=all'"
source tools/lib/apple-build-lease.sh
acquire_apple_build_shared_lease "plozz/xcbuild-$platform"
install_apple_build_lease_traps
source tools/lib/swift-package-storage.sh
source tools/lib/local-build.sh
prepare_plozz_debug_project "$platform-debug" "$regen"
plozz_debug_storage "$platform"
args=(-project Plozz.xcodeproj -scheme "$scheme" -configuration Debug
      -destination "$destination" -derivedDataPath "$PLOZZ_DEBUG_ROOT"
      "${PACKAGE_RESOLUTION_ARGS[@]}" ARCHS=arm64 COMPILER_INDEX_STORE_ENABLE=NO)
if [[ "$action" != build ]]; then
  results="$PWD/.build/xcresults/$platform"
  mkdir -p "$results"
  run="$(mktemp -d "$results/Run-XXXXXXXX")"
  echo "Test evidence: $run/Test.xcresult"
  args+=(-parallel-testing-enabled NO -resultBundlePath "$run/Test.xcresult")
fi
echo "Incremental Debug products: $PLOZZ_DEBUG_ROOT"
python3 tools/run-bounded.py "${PLOZZ_BUILD_TIMEOUT:-2400}" "$scheme $action" -- \
  xcodebuild "$action" "${args[@]}" ${filters[@]+"${filters[@]}"}
if [[ "$action" == test ]]; then
  python3 tools/run-bounded.py 60 "hosted test summary" -- \
    xcrun xcresulttool get test-results summary --path "$run/Test.xcresult" > "$run/summary.json"
  python3 tools/xcresult-summary.py verdict "$run/summary.json"
fi
