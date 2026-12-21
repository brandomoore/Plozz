#!/usr/bin/env bash
# Direct-download Mac builds are separate from both Preview and App Store archives.
set -euo pipefail
cd "$(dirname "$0")/.."
export GIT_CONFIG_PARAMETERS="'safe.bareRepository=all'"
source tools/lib/apple-build-lease.sh
acquire_apple_build_shared_lease "plozz/mac-intel"
install_apple_build_lease_traps
source tools/lib/local-build.sh
source tools/lib/swift-package-storage.sh
lock_plozz_build mac-intel write

configuration=Release
if [[ $# == 0 || ( $# == 1 && "$1" == --build-tests ) ]]; then
    unset PLOZZ_RELEASE_ID PLOZZ_RELEASE_CHANNEL PLOZZ_BUILD_NUMBER PLOZZ_MARKETING_VERSION
    identity=-
    name=Plozz-Intel-testing
    if [[ $# == 1 ]]; then configuration=Debug; fi
elif [[ $# == 1 && "$1" == --distribution ]]; then
    : "${PLOZZ_RELEASE_ID:?Select an approved Mac release}"
    : "${PLOZZ_BUILD_NUMBER:?Select the approved build number}"
    if [[ -n "${PLOZZ_NOTARY_PROFILE:-}" ]]; then
        notary_args=(--keychain-profile "$PLOZZ_NOTARY_PROFILE")
    else
        : "${ASC_KEY_PATH:?Select a notarytool profile or an existing App Store Connect team key}"
        : "${ASC_KEY_ID:?Missing team key ID}" "${ASC_ISSUER_ID:?Missing team key issuer}"
        [[ -r "$ASC_KEY_PATH" ]] || { echo 'Cannot read the configured team key' >&2; exit 1; }
        notary_args=(--key "$ASC_KEY_PATH" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")
        unset ASC_KEY_PATH ASC_KEY_ID ASC_ISSUER_ID
    fi
    [[ -z "$(git status --porcelain)" ]] || { echo 'Distribution requires a clean checkout' >&2; exit 1; }
    export PLOZZ_RELEASE_CHANNEL=production
    notes="$(python3 tools/release-notes.py --catalog App/Resources/Intel/ReleaseNotes.json render --release-id "$PLOZZ_RELEASE_ID" --platform macOS)"
    [[ -n "$notes" ]] || { echo 'The selected release has no Mac notes' >&2; exit 1; }
    identity="Developer ID Application"
    name=Plozz-Intel
else
    echo "Usage: $0 [--build-tests | --distribution]" >&2
    exit 2
fi

derived="$PWD/.build/mac-intel"
configure_plozz_package_resolution "$PWD/.build/package-workspaces/mac-intel"
export PLOZZ_MAC_NOTES_PATH=".build/mac-intel/ReleaseNotes.json"
python3 - "$PLOZZ_MAC_NOTES_PATH" <<'PY'
import json
from pathlib import Path
import runpy
import sys

tool = runpy.run_path("tools/release-notes.py")
catalog = tool["load_catalog"](Path("App/Resources/ReleaseNotes.json"))
direct = tool["load_catalog"](Path("App/Resources/Intel/ReleaseNotes.json"))
for release in direct["releases"]:
    original = tool["selected_release"](catalog, release["id"], release["marketingVersion"], release["build"])
    if original["version"] != release["version"]:
        raise SystemExit("Intel and TestFlight public versions differ")
    original["sections"] = release["sections"]
path = Path(sys.argv[1])
path.parent.mkdir(exist_ok=True, parents=True)
path.write_text(json.dumps(tool["validate_catalog"](catalog), ensure_ascii=False) + "\n")
PY
tools/generate-project.sh
settings=(-project Plozz.xcodeproj -scheme PlozzMac -configuration "$configuration"
          -destination 'generic/platform=macOS' -derivedDataPath "$derived"
          "${PACKAGE_RESOLUTION_ARGS[@]}" ARCHS=x86_64 ONLY_ACTIVE_ARCH=NO
          COMPILER_INDEX_STORE_ENABLE=NO DEAD_CODE_STRIPPING=YES
          CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=$identity"
          PLOZZ_MAC_APP_ID=com.thatcube.Plozz.Direct
          PLOZZ_MAC_APP_ENTITLEMENTS=Widgets/PlozzMacWidgets.entitlements)
# Keep local service credentials out of every downloadable image, including CI.
settings+=(PLOZZ_SENTRY_DSN= OMDB_API_KEY= TMDB_BEARER_TOKEN= TMDB_PROXY_BASE_URL= TVDB_API_KEY=
           TRAKT_CLIENT_ID= WETRAKR_CLIENT_ID= MDBLIST_DEVICE_CLIENT_ID= MDBLIST_PKCE_CLIENT_ID=
           MAL_CLIENT_ID= SIMKL_CLIENT_ID= ANILIST_CLIENT_ID= ANILIST_CLIENT_SECRET=
           LASTFM_API_KEY= LASTFM_SHARED_SECRET=)
if [[ "$configuration" == Debug ]]; then
    python3 tools/run-bounded.py 3000 'Intel Mac hosted tests' -- \
        xcodebuild -quiet "${settings[@]}" build-for-testing
    products="$derived/Build/Products"
    manifest=("$products"/PlozzMac_macosx*-x86_64.xctestrun)
    if [[ ${#manifest[@]} != 1 || ! -f "${manifest[0]}" ]]; then
        echo "Expected one Intel Mac XCTest manifest" >&2
        exit 1
    fi
    out="$(mktemp -d "$derived/tests-XXXXXXXX")"
    mkdir -p "$out/suite/Debug"
    cp "${manifest[0]}" "$out/suite/PlozzMac.xctestrun"
    for bundle in PlozzMac.app PlozzMacWidgets.appex; do
        ditto "$products/Debug/$bundle" "$out/suite/Debug/$bundle"
    done
    app="$out/suite/Debug/PlozzMac.app"
    lipo -verify_arch x86_64 "$app/Contents/MacOS/PlozzMac"
    lipo -verify_arch x86_64 "$app/Contents/PlugIns/PlozzMacTests.xctest/Contents/MacOS/PlozzMacTests"
    git rev-parse HEAD > "$out/suite/revision"
    ditto -c -k --keepParent "$out/suite" "$out/tests.zip"
    echo "Intel Mac test products: $out/tests.zip"
    if [[ -n "${GITHUB_OUTPUT:-}" ]]; then printf 'tests=%s\n' "$out/tests.zip" >> "$GITHUB_OUTPUT"; fi
    exit 0
fi
settings+=(ENABLE_HARDENED_RUNTIME=YES CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO)
if [[ "$identity" != - ]]; then
    # SwiftPM resource bundles do not inherit the app project's team.
    team="$(awk '$1 == "DEVELOPMENT_TEAM:" { print $2 }' project.yml)"
    [[ "$team" =~ ^[A-Z0-9]{10}$ ]] || { echo 'Expected one development team in project.yml' >&2; exit 1; }
    settings+=("DEVELOPMENT_TEAM=$team" OTHER_CODE_SIGN_FLAGS=--timestamp)
fi

python3 tools/run-bounded.py 2400 'Intel Mac Release build' -- xcodebuild -quiet "${settings[@]}" build
app="$(python3 tools/run-bounded.py 120 'Locate Intel app' -- \
    xcodebuild "${settings[@]}" -showBuildSettings -json | python3 -c '
import json, sys
target, = (row for row in json.load(sys.stdin) if row["target"] == "PlozzMac")
print(target["buildSettings"]["CODESIGNING_FOLDER_PATH"])
')"
[[ "$app" == "$derived/Build/Products/Release/PlozzMac.app" ]] || { echo 'Unexpected product path' >&2; exit 1; }
python3 tools/validate-disc-runtime.py --app "$app" --require-arch x86_64
python3 tools/validate-mac-package.py --direct "$app" "${PLOZZ_RELEASE_ID:-}" "${PLOZZ_BUILD_NUMBER:-}"
out="$(mktemp -d "$derived/package-XXXXXXXX")"
mkdir "$out/volume"
ditto "$app" "$out/volume/Plozz.app"
licenses="$out/volume/Licenses"
packages="$PWD/.build/package-workspaces/mac-intel/checkouts"
mkdir "$licenses"
cp LICENSE LICENSE-EXCEPTION.md NOTICE.md App/Resources/{LibassNotices,LibblurayNotices}.txt "$licenses/"
cp "$packages/AetherEngine/LICENSE" "$licenses/AetherEngine.txt"
cp "$packages/LibDovi/LICENSE" "$licenses/LibDovi.txt"
ditto "$packages/FFmpegBuild/LICENSES" "$licenses/FFmpegBuild"
git rev-parse HEAD > "$out/volume/Source-revision.txt"
ln -s /Applications "$out/volume/Applications"
dmg="$out/$name.dmg"
hdiutil create -volname 'Plozz for Intel Mac' -srcfolder "$out/volume" -format UDZO "$dmg"
if [[ "$identity" != - ]]; then
    codesign --sign "$identity" --timestamp "$dmg"
    xcrun notarytool submit "$dmg" "${notary_args[@]}" --wait --timeout 30m --output-format json > "$out/notarization.json"
    python3 - "$out/notarization.json" <<'PY'
import json, sys
with open(sys.argv[1]) as receipt:
    result = json.load(receipt)
if result.get("status") != "Accepted":
    raise SystemExit(f"Notarization was not accepted: {result.get('status')} ({result.get('id')})")
PY
    xcrun stapler staple "$dmg"
    xcrun stapler validate "$dmg"
    spctl --assess --type open --context context:primary-signature "$dmg"
else
    echo "Testing only: ad-hoc signed, not notarized. Do not publish."
fi
hdiutil verify -quiet "$dmg"
(cd "$out" && shasum -a 256 "$name.dmg" > "$name.dmg.sha256")
echo "Intel disk image: $dmg"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf 'dmg=%s\n' "$dmg" >> "$GITHUB_OUTPUT"
fi
