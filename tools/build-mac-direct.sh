#!/usr/bin/env bash
# Direct-download Mac builds are separate from both Preview and App Store archives.
set -euo pipefail
umask 022
cd "$(dirname "$0")/.."
export GIT_CONFIG_PARAMETERS="'safe.bareRepository=all'"
source tools/lib/apple-build-lease.sh
acquire_apple_build_shared_lease "plozz/mac-direct"
install_apple_build_lease_traps
source tools/lib/local-build.sh
source tools/lib/swift-package-storage.sh
lock_plozz_build mac-direct write

case "${1:-}" in
    arm64) platform=AppleSilicon ;;
    x86_64) platform=Intel ;;
    *) echo "Usage: $0 arm64|x86_64 [--verify-cloud | --distribution]" >&2; exit 2 ;;
esac
arch=$1
shift
name="Plozz-$platform"
derived="$PWD/.build/mac-direct"
mkdir -p "$derived"
version=2.11.0
archive="$derived/Sparkle-$version.tar.xz"
if [[ ! -f "$archive" ]]; then
    curl -fsSL --retry 3 "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$archive.tmp"
    mv "$archive.tmp" "$archive"
fi
echo "34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e  $archive" | shasum -a 256 -c -
sparkle="$(mktemp -d "$derived/sparkle-XXXXXXXX")"
tar -xf "$archive" -C "$sparkle" Sparkle.framework bin LICENSE
account=com.thatcube.Plozz.Direct

distribute=false
if [[ $# == 0 || ( $# == 1 && "$1" == --verify-cloud ) ]]; then
    unset PLOZZ_RELEASE_ID PLOZZ_RELEASE_CHANNEL PLOZZ_BUILD_NUMBER PLOZZ_MARKETING_VERSION
    identity=-
    if [[ $# == 1 ]]; then identity="Developer ID Application"; fi
    name="$name-testing"
    # A disposable pair exercises both signatures without touching the release Keychain.
    pair="$(swift -e 'import CryptoKit
        let key = Curve25519.Signing.PrivateKey()
        print(key.publicKey.rawRepresentation.base64EncodedString(), key.rawRepresentation.base64EncodedString())')"
    key="${pair%% *}"
    prefix=https://example.invalid/testing/
elif [[ $# == 1 && "$1" == --distribution ]]; then
    distribute=true
    : "${PLOZZ_RELEASE_ID:?Select an approved Mac release}"
    : "${PLOZZ_BUILD_NUMBER:?Select the approved build number}"
    [[ "$PLOZZ_RELEASE_ID" != release/080 ]] || { echo 'Build 80 already shipped without Sparkle. Select a new release.' >&2; exit 1; }
    [[ "$PLOZZ_RELEASE_ID" =~ ^release/[0-9]{3,4}(\.[0-9]{1,2}){0,2}$ ]] || {
        echo 'Expected a release tag such as release/080.1' >&2; exit 1;
    }
    export PLOZZ_RELEASE_PLATFORM=macOS
    source_tag="$(python3 - "$PLOZZ_BUILD_NUMBER" <<'PY'
import runpy, sys
tool = runpy.run_path("tools/release-notes.py")
print(tool["source_tag"](tool["load_catalog"](tool["DEFAULT_CATALOG"]), sys.argv[1], "macOS"))
PY
)"
    apple_source="$(git rev-parse --verify "refs/tags/$source_tag^{commit}")" || {
        echo 'Fetch the Mac Apple release tag before building direct updates.' >&2; exit 1;
    }
    [[ "$apple_source" == "$(git rev-parse HEAD)" ]] || {
        echo 'Direct updates must use the exact tagged Apple release commit.' >&2; exit 1;
    }
    prefix="https://github.com/brandomoore/Plozz/releases/download/$PLOZZ_RELEASE_ID/"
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
    identity="Developer ID Application"
    key="$("$sparkle/bin/generate_keys" --account "$account" -p)"
    # Pin the public key shipped in 80.2, including its trailing newline.
    [[ "$(printf '%s\n' "$key" | shasum -a 256 | awk '{print $1}')" == 329493f41ddaefe29e231fb77550616a905a14b260a0f4f6a2884483b839fe22 ]] || {
        echo 'Sparkle signing identity changed' >&2; exit 1;
    }
else
    echo "Usage: $0 arm64|x86_64 [--verify-cloud | --distribution]" >&2
    exit 2
fi

[[ "$key" =~ ^[a-zA-Z0-9+/]{43}=$ ]] || { echo 'Invalid Sparkle public key' >&2; exit 1; }
configure_plozz_package_resolution "$PWD/.build/package-workspaces/mac-direct"
python3 - "$derived/ReleaseNotes.json" "$arch" <<'PY'
import json
import os
from pathlib import Path
import runpy
import sys

tool = runpy.run_path("tools/release-notes.py")
catalog = tool["load_catalog"](Path("App/Resources/ReleaseNotes.json"))
direct = tool["load_catalog"](Path("App/Resources/Direct/ReleaseNotes.json"))
if release_id := os.environ.get("PLOZZ_RELEASE_ID"):
    apple = tool["selected_release"](catalog, release_id, None, os.environ["PLOZZ_BUILD_NUMBER"])
    if not tool["render"](apple, "macOS"):
        raise SystemExit("The tagged release has no Mac Apple notes")
for release in direct["releases"]:
    if release["id"] == "release/080" and sys.argv[2] != "x86_64":
        continue
    original = tool["selected_release"](catalog, release["id"], release["marketingVersion"], release["build"], "macOS")
    if original["version"] != release["version"]:
        raise SystemExit("Direct and TestFlight public versions differ")
    original["sections"] = release["sections"]
path = Path(sys.argv[1])
path.parent.mkdir(exist_ok=True, parents=True)
path.write_text(json.dumps(tool["validate_catalog"](catalog), ensure_ascii=False) + "\n")
PY
if [[ "$distribute" == true ]]; then
    notes="$(python3 tools/release-notes.py --catalog "$derived/ReleaseNotes.json" render --release-id "$PLOZZ_RELEASE_ID" --platform macOS)"
    [[ -n "$notes" ]] || { echo 'The selected release has no Mac notes' >&2; exit 1; }
fi
export PLOZZ_SPARKLE_PATH="${sparkle#"$PWD/"}"
restore_project() {
    unset PLOZZ_RELEASE_ID PLOZZ_RELEASE_CHANNEL PLOZZ_BUILD_NUMBER PLOZZ_MARKETING_VERSION
    tools/generate-project.sh >/dev/null
}
settings=(-project Plozz.xcodeproj -scheme PlozzMac -configuration Release
          -destination 'generic/platform=macOS' -derivedDataPath "$derived"
          "${PACKAGE_RESOLUTION_ARGS[@]}" "ARCHS=$arch" ONLY_ACTIVE_ARCH=NO
          COMPILER_INDEX_STORE_ENABLE=NO DEAD_CODE_STRIPPING=YES
          CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=$identity"
          PLOZZ_MAC_APP_ID=com.thatcube.Plozz.Direct
          "PLOZZ_SPARKLE_KEY=$key" "PLOZZ_UPDATE_ARCH=$arch")
# Keep local service credentials out of every downloadable image, including CI.
settings+=(PLOZZ_SENTRY_DSN= OMDB_API_KEY= TMDB_BEARER_TOKEN= TMDB_PROXY_BASE_URL= TVDB_API_KEY= FANART_API_KEY=
           TRAKT_CLIENT_ID= WETRAKR_CLIENT_ID= MDBLIST_DEVICE_CLIENT_ID= MDBLIST_PKCE_CLIENT_ID=
           MAL_CLIENT_ID= SIMKL_CLIENT_ID= ANILIST_CLIENT_ID= ANILIST_CLIENT_SECRET=
           LASTFM_API_KEY= LASTFM_SHARED_SECRET=)
settings+=(ENABLE_HARDENED_RUNTIME=YES CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO)
validation=()
if [[ "$identity" != - ]]; then
    profile="${PLOZZ_DIRECT_PROFILE:-$HOME/.config/plozz/mac-direct.provisionprofile}"
    [[ -r "$profile" ]] || { echo 'Install the Developer ID profile and set PLOZZ_DIRECT_PROFILE to its path.' >&2; exit 1; }
    profile_id="$(python3 tools/validate-mac-package.py --direct-profile "$profile")"
    python3 - "$derived/DirectCloud.entitlements" <<'PY'
from pathlib import Path
import plistlib
import sys

direct = plistlib.loads(Path("Config/MacDirect.entitlements").read_bytes())
apple = plistlib.loads(Path("App/PlozzMac/PlozzMac.entitlements").read_bytes())
for name in ("icloud-container-identifiers", "icloud-services", "ubiquity-kvstore-identifier"):
    key = "com.apple.developer." + name
    direct[key] = apple[key]
direct["com.apple.developer.icloud-container-environment"] = "Production"
direct["com.apple.developer.aps-environment"] = "production"
Path(sys.argv[1]).write_bytes(plistlib.dumps(direct))
PY
    settings+=("PLOZZ_DIRECT_PROFILE=$profile_id" "PLOZZ_DIRECT_ENTITLEMENTS=$derived/DirectCloud.entitlements")
    validation+=(--cloud-profile "$profile_id")
    # SwiftPM resource bundles do not inherit the app project's team.
    team="$(awk '$1 == "DEVELOPMENT_TEAM:" { print $2 }' project.yml)"
    [[ "$team" =~ ^[A-Z0-9]{10}$ ]] || { echo 'Expected one development team in project.yml' >&2; exit 1; }
    settings+=("DEVELOPMENT_TEAM=$team" OTHER_CODE_SIGN_FLAGS=--timestamp)
    # Xcode's CodeSignOnCopy signs the framework, not its embedded executables.
    framework="$sparkle/Sparkle.framework/Versions/B"
    for helper in Autoupdate Updater.app XPCServices/Installer.xpc XPCServices/Downloader.xpc; do
        codesign --force --sign "$identity" --options runtime --timestamp "$framework/$helper"
    done
    codesign --force --sign "$identity" --options runtime --timestamp "$sparkle/Sparkle.framework"
fi

(
    trap restore_project EXIT
    tools/generate-project.sh --mac-direct
    python3 tools/run-bounded.py 2400 'Direct Mac Release build' -- xcodebuild -quiet "${settings[@]}" build
)
app="$derived/Build/Products/Release/Plozz.app"
if [[ "$identity" != - ]]; then
    for helper in Autoupdate Updater.app XPCServices/Installer.xpc XPCServices/Downloader.xpc; do
        codesign --verify --strict -R "=anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$team\"" \
            "$app/Contents/Frameworks/Sparkle.framework/Versions/B/$helper"
    done
fi
python3 tools/validate-disc-runtime.py --app "$app" --require-arch "$arch"
python3 tools/validate-mac-package.py --direct "$app" "${PLOZZ_RELEASE_ID:-}" "${PLOZZ_BUILD_NUMBER:-}" \
    --arch "$arch" --public-key "$key" ${validation[@]+"${validation[@]}"}
out="$(mktemp -d "$derived/package-XXXXXXXX")"
mkdir "$out/volume"
ditto "$app" "$out/volume/Plozz.app"
licenses="$out/volume/Licenses"
packages="$PWD/.build/package-workspaces/mac-direct/checkouts"
mkdir "$licenses"
cp LICENSE LICENSE-EXCEPTION.md NOTICE.md App/Resources/{LibassNotices,LibblurayNotices}.txt "$licenses/"
cp "$packages/AetherEngine/LICENSE" "$licenses/AetherEngine.txt"
cp "$packages/LibDovi/LICENSE" "$licenses/LibDovi.txt"
cp "$sparkle/LICENSE" "$licenses/Sparkle.txt"
ditto "$packages/FFmpegBuild-SPM/LICENSES" "$licenses/FFmpegBuild"
git rev-parse HEAD > "$out/volume/Source-revision.txt"
ln -s /Applications "$out/volume/Applications"
dmg="$out/$name.dmg"
hdiutil create -volname 'Plozz' -srcfolder "$out/volume" -format UDZO "$dmg"
if [[ "$distribute" == true ]]; then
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
    echo "Testing only: disposable update key, not notarized. Do not publish."
fi
hdiutil verify -quiet "$dmg"
(cd "$out" && shasum -a 256 "$name.dmg" > "$name.dmg.sha256")
sparkle_tool() {
    local tool="$sparkle/bin/$1"
    shift
    if [[ "$distribute" == false ]]; then
        printf '%s' "${pair#* }" | "$tool" --ed-key-file - "$@"
    else
        "$tool" --account "$account" "$@"
    fi
}
feed="$out/$arch.xml"
printf '%s\n' "${notes:-Local update test}" > "$out/$name.txt"
sparkle_tool generate_appcast --embed-release-notes --download-url-prefix "$prefix" -o "$feed" "$out"
sparkle_tool sign_update --verify "$feed"
signature="$(python3 - "$feed" "$dmg" "$prefix" "${PLOZZ_BUILD_NUMBER:-}" <<'PY'
from pathlib import Path
import sys
import xml.etree.ElementTree as ET

feed, dmg, prefix, build = sys.argv[1:]
ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
channel = ET.parse(feed).find("channel")
item, = channel.findall("item")
asset = item.find("enclosure")
if (channel.findtext(ns + "bundleIdentifier") != "com.thatcube.Plozz.Direct"
        or (build and item.findtext(ns + "version") != build)
        or asset.get("url") != prefix + Path(dmg).name
        or int(asset.get("length")) != Path(dmg).stat().st_size):
    raise SystemExit("Appcast does not match the direct release")
print(asset.attrib[ns + "edSignature"])
PY
)"
sparkle_tool sign_update --verify "$dmg" "$signature"
echo "Signed update feed: $feed"
echo "Direct disk image: $dmg"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf 'dmg=%s\n' "$dmg" >> "$GITHUB_OUTPUT"
    printf 'feed=%s\n' "$feed" >> "$GITHUB_OUTPUT"
fi
