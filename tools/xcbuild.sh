#!/usr/bin/env bash
# Local incremental Debug builds only. Device deployment and distribution
# have their own entrypoints and never consume these products.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  echo "Usage: tools/xcbuild.sh macos|ios|tvos [--regen] [-scheme NAME] [build|build-for-testing|test|test-without-building] [-only-testing:TARGET[/CLASS[/METHOD]] ...]" >&2
  echo "For iOS or tvOS tests, set PLOZZ_SIM_ID to your own simulator UUID (or wrap with tools/with-sim.py)." >&2
  echo "Internal: --probe RUN prepares a fixture for tools/ui-probe.py." >&2
  echo "Use tvos --iptv-lab for the optimized physical TV benchmark host (build only)." >&2
}

platform="${1:-}"
case "$platform" in
  macos) scheme=; destination="platform=macOS,arch=arm64" ;;
  ios) scheme=PlozziOS; sdk="iOS Simulator" ;;
  tvos) scheme=Plozz; sdk="tvOS Simulator" ;;
  -h|--help) usage; exit 0 ;;
  *) usage; exit 2 ;;
esac
shift
action=build
iptv=0
regen=0
filters=()
probe=""
additional=()
while (( $# )); do
  case "$1" in
    --iptv-lab) iptv=1 ;;
    --regen) regen=1 ;;
    --probe)
      [[ $# -ge 2 && "$2" =~ ^run-[a-z0-9_]+$ ]] || { usage; exit 2; }
      probe="$2"; shift ;;
    --probe-install)
      [[ $# -ge 2 && "$2" =~ ^[0-9A-F-]{36}$ ]] || { usage; exit 2; }
      additional+=("$2"); shift ;;
    -scheme)
      [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || { usage; exit 2; }
      scheme="$2"; shift ;;
    build|test|build-for-testing|test-without-building) action="$1" ;;
    -only-testing:?*|-skip-testing:?*) filters+=("$1") ;;
    *) usage; exit 2 ;;
  esac
  shift
done
device_args=()
if (( iptv )); then
  [[ "$platform:$scheme:$action:$probe" == "tvos:Plozz:build:" && ${#filters[@]} == 0 ]] || { usage; exit 2; }
  scheme=PlozzFocusTests
  action=build-for-testing
  destination=generic/platform=tvOS
  platform=tvos-iptv
  device_args=(SWIFT_OPTIMIZATION_LEVEL=-O GCC_OPTIMIZATION_LEVEL=s DEVELOPMENT_TEAM=N8Z5T4AK3X)
fi
if [[ "$action" == build && ${#filters[@]} -gt 0 ]]; then usage; exit 2; fi
if [[ -z "$scheme" ]]; then
  # The offscreen scheme has no app to build.
  if [[ "$action" == build ]]; then scheme=PlozzMac; else scheme=PlozzMacOffscreenTests; fi
fi
if (( ${#additional[@]} )) && [[ -z "$probe" || "$platform" != ios ]]; then usage; exit 2; fi
if [[ -n "$probe" ]]; then
  case "$platform:$scheme:$action" in
    macos:PlozzMacOffscreenTests:test) ;;
    tvos:PlozzTVProbeTests:build|ios:PlozziOSProbeTests:build)
      [[ "${PLOZZ_SIM_ID:-}" =~ ^[0-9A-F-]{36}$ ]] || { usage; exit 2; } ;;
    *) usage; exit 2 ;;
  esac
fi
if [[ "$platform" != macos && "$platform" != tvos-iptv ]]; then
  if [[ -n "${PLOZZ_SIM_ID:-}" ]]; then
    destination="platform=$sdk,id=$PLOZZ_SIM_ID"
  elif [[ "$action" == test || "$action" == test-without-building ]]; then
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
if [[ "$action" == test-without-building ]]; then
  plozz_debug_storage "$platform"
  results="$PWD/.build/xcresults/$platform"
  mkdir -p "$results"
  run="$(mktemp -d "$results/Run-XXXXXXXX")"
  echo "Test evidence: $run/Test.xcresult"
  echo "Incremental Debug products: $PLOZZ_DEBUG_ROOT"
  manifest="$(plozz_test_manifest "$PLOZZ_DEBUG_ROOT" "$scheme")" || {
    echo "No built test manifest for $scheme under $PLOZZ_DEBUG_ROOT; run build-for-testing or test first." >&2
    exit 1
  }
  DEVELOPER_DIR="$(plozz_test_developer_dir)" \
    python3 tools/run-bounded.py "${PLOZZ_BUILD_TIMEOUT:-2400}" "$scheme tests" -- \
    xcodebuild test-without-building -xctestrun "$manifest" -destination "$destination" \
    -parallel-testing-enabled NO -collect-test-diagnostics never \
    -resultBundlePath "$run/Test.xcresult" ${filters[@]+"${filters[@]}"}
  exit 0
fi

prepare_plozz_debug_project "$platform-debug" "$regen"
plozz_debug_storage "$platform"
configure_plozz_shared_build_caches
configure_plozz_build_concurrency
if [[ -n "$probe" ]]; then
  probe_dir="$PWD/.build/ui-probes/$probe"
  [[ -d "$probe_dir" && ! -L "$probe_dir" && ! -L .build/ui-probes ]] || exit 75
  python3 tools/run-bounded.py 60 "UI probe client" -- xcrun clang -O2 -Wall -Werror \
    tools/probe-client.c -o "$probe_dir/client"
fi
args=(-project Plozz.xcodeproj -scheme "$scheme" -configuration Debug
      ${device_args[@]+"${device_args[@]}"}
      -destination "$destination" -derivedDataPath "$PLOZZ_DEBUG_ROOT"
      "${PACKAGE_RESOLUTION_ARGS[@]}"
      ${PLOZZ_SHARED_CACHE_ARGS[@]+"${PLOZZ_SHARED_CACHE_ARGS[@]}"}
      ${PLOZZ_XCODE_JOBS_ARGS[@]+"${PLOZZ_XCODE_JOBS_ARGS[@]}"}
      ARCHS=arm64 COMPILER_INDEX_STORE_ENABLE=NO DEBUG_INFORMATION_FORMAT=dwarf)
if [[ "$action" != build ]]; then
  results="$PWD/.build/xcresults/$platform"
  mkdir -p "$results"
  run="$(mktemp -d "$results/Run-XXXXXXXX")"
  echo "Test evidence: $run/Test.xcresult"
  args+=(-parallel-testing-enabled NO -resultBundlePath "$run/Test.xcresult")
fi
echo "Incremental Debug products: $PLOZZ_DEBUG_ROOT"
build_action="$action"
if [[ "$action" == test ]]; then
  build_action=build-for-testing
  build_args=("${args[@]:0:${#args[@]}-1}" "$run/Build.xcresult")
else
  build_args=("${args[@]}")
fi
plozz_run_in_host_build_slot \
  python3 tools/run-bounded.py "${PLOZZ_BUILD_TIMEOUT:-2400}" "$scheme $build_action" -- \
  xcodebuild "$build_action" "${build_args[@]}" ${filters[@]+"${filters[@]}"}
if [[ "$action" == test ]]; then
  release_plozz_project_lock
  manifest="$(plozz_test_manifest "$PLOZZ_DEBUG_ROOT" "$scheme")"
  DEVELOPER_DIR="$(plozz_test_developer_dir)" \
    python3 tools/run-bounded.py "${PLOZZ_BUILD_TIMEOUT:-2400}" "$scheme tests" -- \
    xcodebuild test-without-building -xctestrun "$manifest" -destination "$destination" \
    -parallel-testing-enabled NO -collect-test-diagnostics never \
    -resultBundlePath "$run/Test.xcresult" ${filters[@]+"${filters[@]}"}
fi
if [[ -n "$probe" && "$platform" != macos ]]; then
  jpeg="${PLOZZ_JPEG_PREFIX:-/opt/homebrew/opt/jpeg-turbo}"
  python3 tools/run-bounded.py 60 "Simulator probe bridge" -- xcrun clang -O2 -Wall -Werror -fobjc-arc \
    -framework Foundation -framework IOSurface -framework CoreGraphics -I"$jpeg/include" \
    tools/simulator-probe.m "$jpeg/lib/libturbojpeg.a" -o "$probe_dir/bridge"
  if [[ "$platform" == tvos ]]; then
    host="$PLOZZ_DEBUG_ROOT/Build/Products/Debug-appletvsimulator/PlozzFocusHost.app"
    bundle=com.thatcube.Plozz.FocusHost
    executable=FocusHost
  else
    host="$PLOZZ_DEBUG_ROOT/Build/Products/Debug-iphonesimulator/PlozziOSPresentationHost.app"
    bundle=com.thatcube.Plozz.PresentationHost
    executable=PlozziOSPresentationHost
  fi
  [[ "$(plutil -extract CFBundleIdentifier raw -o - "$host/Info.plist")" == "$bundle" &&
     "$(plutil -extract CFBundleExecutable raw -o - "$host/Info.plist")" == "$executable" ]] || exit 75
  for device in "$PLOZZ_SIM_ID" ${additional[@]+"${additional[@]}"}; do
    python3 tools/run-bounded.py 120 "Simulator fixture install" -- xcrun simctl install "$device" "$host"
  done
fi
if [[ "$action" == test ]]; then
  python3 tools/run-bounded.py 60 "hosted test summary" -- \
    xcrun xcresulttool get test-results summary --path "$run/Test.xcresult" > "$run/summary.json"
  python3 tools/xcresult-summary.py verdict "$run/summary.json"
fi
