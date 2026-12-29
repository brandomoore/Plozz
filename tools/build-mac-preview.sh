#!/usr/bin/env bash
# Build a standalone Preview without SwiftPM's Debug-only PackageFrameworks runpaths.
set -euo pipefail
cd "$(dirname "$0")/.."
export GIT_CONFIG_PARAMETERS="${GIT_CONFIG_PARAMETERS-'safe.bareRepository=all'}"

REGEN=0
for arg in "$@"; do
    case "$arg" in
        --regen) REGEN=1 ;;
        -h|--help)
            echo "Usage: tools/build-mac-preview.sh [--regen]"
            exit 0
            ;;
        *)
            echo "build-mac-preview.sh: unknown option: $arg" >&2
            exit 2
            ;;
    esac
done

source tools/lib/apple-build-lease.sh
acquire_apple_build_shared_lease "plozz/mac-preview"
install_apple_build_lease_traps
source tools/lib/local-build.sh
lock_plozz_build mac-preview write
configure_plozz_shared_build_caches
configure_plozz_build_concurrency

source tools/lib/swift-package-storage.sh
configure_plozz_package_resolution "$PWD/.build/package-workspaces/mac-preview"
unset PLOZZ_RELEASE_ID PLOZZ_RELEASE_CHANNEL PLOZZ_BUILD_NUMBER PLOZZ_MARKETING_VERSION
if [[ "$REGEN" == "1" || ! -f Plozz.xcodeproj/project.pbxproj ]]; then
    tools/generate-project.sh
else
    tools/generate-project.sh --bake-only
fi

preview_id=com.thatcube.Plozz.Mac
derived="$PWD/.build/mac-preview"
settings=(-project Plozz.xcodeproj -scheme PlozzMac -configuration Release
          -destination 'generic/platform=macOS' -derivedDataPath "$derived"
          "${PACKAGE_RESOLUTION_ARGS[@]}"
          COMPILER_INDEX_STORE_ENABLE=NO
          ${PLOZZ_SHARED_CACHE_ARGS[@]+"${PLOZZ_SHARED_CACHE_ARGS[@]}"}
          ARCHS=arm64 DEAD_CODE_STRIPPING=YES
          "PLOZZ_MAC_APP_ID=$preview_id")
plozz_run_in_host_build_slot python3 tools/run-bounded.py 1800 'Build standalone Mac Preview' -- \
    xcodebuild -quiet ${PLOZZ_XCODE_JOBS_ARGS[@]+"${PLOZZ_XCODE_JOBS_ARGS[@]}"} "${settings[@]}" build
app="$(python3 tools/run-bounded.py 90 'Resolve Mac Preview product' -- \
    xcodebuild "${settings[@]}" -showBuildSettings -json | python3 -c '
import json, sys
target, = (row for row in json.load(sys.stdin) if row["target"] == "PlozzMac")
print(target["buildSettings"]["CODESIGNING_FOLDER_PATH"])
')"
widget="$app/Contents/PlugIns/PlozzMacWidgets.appex"
if [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" != "$preview_id" ||
      "$(plutil -extract CFBundleIdentifier raw "$widget/Contents/Info.plist")" != "$preview_id.Widgets" ]]; then
    echo "Unexpected Mac Preview app or widget identity" >&2
    exit 1
fi
python3 tools/validate-disc-runtime.py --app "$app"
echo "Standalone Mac Preview: $app"
