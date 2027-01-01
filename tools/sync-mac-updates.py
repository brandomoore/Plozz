#!/usr/bin/env python3
"""Promote signed Mac Direct Sparkle feeds once Apple confirms external availability."""

from __future__ import annotations

import argparse
import base64
import hashlib
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[1]
ANN = runpy.run_path(str(Path(__file__).with_name("testflight-discord.py")))
BRIDGE, NOTES = ANN["BRIDGE"], ANN["NOTES"]
Error = BRIDGE.BridgeError
RELEASES = f"/repos/{BRIDGE.REPO}/releases"
SPARKLE_NS = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
BUNDLE_ID = "com.thatcube.Plozz.Direct"
SPARKLE_PUBLIC_KEY = "uj41zu8Y1l3ZeHTir/c+jh1FFBA4pJZD7qi+qEOTZS0="
SPARKLE_PUBLIC_KEY_SHA256 = "329493f41ddaefe29e231fb77550616a905a14b260a0f4f6a2884483b839fe22"
MIN_MAC_BUILD = (82, 0, 0)
ARCHES = (("arm64", "AppleSilicon"), ("x86_64", "Intel"))
SIG_MARKER = b"<!-- sparkle-signatures:\n"
ALLOWED_DOWNLOAD_HOSTS = frozenset({
    "github.com",
    "objects.githubusercontent.com",
    "release-assets.githubusercontent.com",
    "raw.githubusercontent.com",
})
TAG_PATTERN = r"release/[0-9]{3,4}(?:\.[0-9]{1,2}){0,2}"


class _AllowlistedRedirectHandler(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        host = urlsplit(newurl).hostname
        if urlsplit(newurl).scheme != "https" or host not in ALLOWED_DOWNLOAD_HOSTS:
            raise Error(f"Refused redirect to untrusted host: {host or newurl}")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _fetch_bytes(url: str) -> bytes:
    parsed = urlsplit(url)
    if parsed.scheme != "https" or parsed.hostname not in ALLOWED_DOWNLOAD_HOSTS:
        raise Error(f"Refused download from untrusted URL: {url}")
    opener = build_opener(_AllowlistedRedirectHandler)
    request = Request(url, headers={"User-Agent": "Plozz-Mac-Updates-Sync/1.0"})
    with opener.open(request, timeout=60) as response:
        return response.read()


def _pinned_public_key(public_key_b64: str = SPARKLE_PUBLIC_KEY):
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

    if public_key_b64 == SPARKLE_PUBLIC_KEY:
        digest = hashlib.sha256((public_key_b64 + "\n").encode("ascii")).hexdigest()
        if digest != SPARKLE_PUBLIC_KEY_SHA256:
            raise Error("Pinned Sparkle public key checksum mismatch.")
    try:
        return Ed25519PublicKey.from_public_bytes(base64.b64decode(public_key_b64, validate=True))
    except Exception as exc:
        raise Error(f"Invalid Sparkle public key: {exc}") from None


def parse_feed_identity(raw: bytes) -> tuple[str, str]:
    idx = raw.find(SIG_MARKER)
    payload = raw[:idx] if idx != -1 else raw
    try:
        root = ET.fromstring(payload)
    except ET.ParseError as exc:
        raise Error(f"Invalid Sparkle feed XML: {exc}") from None
    channel = root.find("channel")
    if channel is None:
        raise Error("Sparkle feed is missing <channel>.")
    items = channel.findall("item")
    if len(items) != 1:
        raise Error(f"Expected 1 item in Sparkle feed, found {len(items)}.")
    item = items[0]
    marketing = (item.findtext(SPARKLE_NS + "shortVersionString") or "").strip()
    build = (item.findtext(SPARKLE_NS + "version") or "").strip()
    NOTES.version_parts(marketing, (3,))
    NOTES.build_parts(build)
    return marketing, build


def current_published_identity(feeds_dir: Path) -> tuple[tuple[int, ...], tuple[int, ...]]:
    identities = {}
    for arch, _ in ARCHES:
        path = feeds_dir / f"{arch}.xml"
        if not path.is_file():
            return ((0, 0, 0), (0, 0, 0))
        marketing, build = parse_feed_identity(path.read_bytes())
        identities[arch] = (NOTES.version_parts(marketing, (3,)), NOTES.build_parts(build))
    if len(set(identities.values())) != 1:
        raise Error("Published arm64.xml and x86_64.xml disagree on release identity.")
    return next(iter(identities.values()))


def verify_feed(
    raw: bytes,
    *,
    arch: str,
    platform_name: str,
    tag: str,
    marketing: str,
    build: str,
    expected_dmg_size: int,
    public_key: str = SPARKLE_PUBLIC_KEY,
) -> None:
    if raw.count(SIG_MARKER) != 1:
        raise Error(f"{arch}.xml is missing a single Sparkle signature block.")
    idx = raw.index(SIG_MARKER)
    payload = raw[:idx]
    trailer = raw[idx:].decode("utf-8", errors="strict")
    if not trailer.rstrip().endswith("-->"):
        raise Error(f"{arch}.xml has trailing bytes after Sparkle signature block.")
    sig_match = re.search(r"^edSignature:\s*([A-Za-z0-9+/=]+)\s*$", trailer, re.M)
    len_match = re.search(r"^length:\s*(\d+)\s*$", trailer, re.M)
    if not sig_match or not len_match:
        raise Error(f"{arch}.xml signature block is incomplete.")
    if int(len_match.group(1)) != len(payload):
        raise Error(f"{arch}.xml signed length does not match payload byte length.")
    from cryptography.exceptions import InvalidSignature

    try:
        signature = base64.b64decode(sig_match.group(1), validate=True)
        _pinned_public_key(public_key).verify(signature, payload)
    except (ValueError, InvalidSignature):
        raise Error(f"{arch}.xml failed Sparkle Ed25519 signature verification.") from None

    try:
        channel = ET.fromstring(payload).find("channel")
    except ET.ParseError as exc:
        raise Error(f"{arch}.xml XML parse error: {exc}") from None
    if channel is None:
        raise Error(f"{arch}.xml is missing <channel>.")
    if channel.findtext(SPARKLE_NS + "bundleIdentifier") != BUNDLE_ID:
        raise Error(f"{arch}.xml bundleIdentifier mismatch.")
    items = channel.findall("item")
    if len(items) != 1:
        raise Error(f"{arch}.xml expected 1 item, found {len(items)}.")
    item = items[0]
    if item.findtext(SPARKLE_NS + "version") != build:
        raise Error(f"{arch}.xml build does not match {build}.")
    if item.findtext(SPARKLE_NS + "shortVersionString") != marketing:
        raise Error(f"{arch}.xml marketing version does not match {marketing}.")
    hw = item.findtext(SPARKLE_NS + "hardwareRequirements")
    if arch == "arm64" and hw != "arm64":
        raise Error("arm64.xml is missing arm64 hardwareRequirements.")
    if arch == "x86_64" and hw not in (None, "x86_64"):
        raise Error(f"x86_64.xml has unexpected hardwareRequirements: {hw!r}.")
    enclosure = item.find("enclosure")
    if enclosure is None:
        raise Error(f"{arch}.xml is missing <enclosure>.")
    expected_url = f"https://github.com/{BRIDGE.REPO}/releases/download/{tag}/Plozz-{platform_name}.dmg"
    if enclosure.get("url") != expected_url:
        raise Error(f"{arch}.xml enclosure URL does not match {expected_url}.")
    if int(enclosure.get("length") or "-1") != expected_dmg_size:
        raise Error(f"{arch}.xml enclosure length does not match DMG size {expected_dmg_size}.")
    enclosure_sig = enclosure.attrib.get(SPARKLE_NS + "edSignature", "")
    try:
        if len(base64.b64decode(enclosure_sig, validate=True)) != 64:
            raise ValueError
    except ValueError:
        raise Error(f"{arch}.xml enclosure has an invalid Ed25519 signature.") from None


def verify_sha256_file(raw: bytes, dmg_asset: dict, filename: str) -> None:
    line = raw.decode("utf-8", errors="strict").strip()
    match = re.fullmatch(r"([0-9a-f]{64})  (.+)", line)
    if not match or match.group(2) != filename:
        raise Error(f"{filename}.sha256 has an unexpected format.")
    digest = dmg_asset.get("digest") or ""
    if digest.startswith("sha256:") and digest.removeprefix("sha256:") != match.group(1):
        raise Error(f"{filename}.sha256 does not match GitHub's recorded asset digest.")


def required_asset_names() -> tuple[str, ...]:
    names = []
    for arch, platform_name in ARCHES:
        names.extend((f"Plozz-{platform_name}.dmg", f"Plozz-{platform_name}.dmg.sha256", f"{arch}.xml"))
    return tuple(names)


def select_candidate(
    available_mac_builds: list[dict],
    github_releases: list[dict],
    current_identity: tuple[tuple[int, ...], tuple[int, ...]],
) -> tuple[dict | None, dict | None, list[str]]:
    by_tag = {
        rel["tag_name"]: rel
        for rel in github_releases
        if rel.get("draft") is False and rel.get("tag_name")
    }
    needed = set(required_asset_names())
    newer = [
        row for row in available_mac_builds
        if "MAC_OS" in row.get("platforms", ())
        and (NOTES.version_parts(row["marketing"], (3,)), NOTES.build_parts(row["build"])) > current_identity
    ]
    newer.sort(
        key=lambda row: (NOTES.version_parts(row["marketing"], (3,)), NOTES.build_parts(row["build"])),
        reverse=True,
    )
    skipped = []
    for row in newer:
        tag = NOTES.release_tag(row["build"])
        rel = by_tag.get(tag)
        if rel is None:
            skipped.append(f"{tag}: no published GitHub release")
            continue
        assets = {asset["name"]: asset for asset in rel.get("assets", [])}
        missing = sorted(needed - set(assets))
        if missing:
            skipped.append(f"{tag}: missing assets ({', '.join(missing)})")
            continue
        return row, rel, skipped
    return None, None, skipped


def download_verified_asset(asset: dict, fetcher=_fetch_bytes) -> bytes:
    url = asset.get("browser_download_url") or ""
    if not url.startswith(f"https://github.com/{BRIDGE.REPO}/releases/download/"):
        raise Error(f"Unexpected asset download URL for {asset.get('name')}: {url}")
    data = fetcher(url)
    if len(data) != int(asset["size"]):
        raise Error(f"Downloaded size mismatch for {asset['name']}.")
    digest = asset.get("digest") or ""
    if digest.startswith("sha256:"):
        actual = hashlib.sha256(data).hexdigest()
        if actual != digest.removeprefix("sha256:"):
            raise Error(f"Downloaded SHA-256 mismatch for {asset['name']}.")
    return data


def update_readme_links(text: str, tag: str) -> str:
    replacements = (
        (
            rf"https://github\.com/{re.escape(BRIDGE.REPO)}/releases/download/{TAG_PATTERN}/Plozz-AppleSilicon\.dmg",
            f"https://github.com/{BRIDGE.REPO}/releases/download/{tag}/Plozz-AppleSilicon.dmg",
            "Apple silicon DMG link",
        ),
        (
            rf"https://github\.com/{re.escape(BRIDGE.REPO)}/releases/download/{TAG_PATTERN}/Plozz-Intel\.dmg",
            f"https://github.com/{BRIDGE.REPO}/releases/download/{tag}/Plozz-Intel.dmg",
            "Intel DMG link",
        ),
        (
            rf"https://github\.com/{re.escape(BRIDGE.REPO)}/releases/tag/{TAG_PATTERN}",
            f"https://github.com/{BRIDGE.REPO}/releases/tag/{tag}",
            "Mac release tag link",
        ),
    )
    updated = text
    for pattern, replacement, label in replacements:
        updated, count = re.subn(pattern, replacement, updated)
        if count != 1:
            raise Error(f"Expected exactly 1 {label} in README.md, found {count}.")
    return updated


def _git(*args: str, env: dict[str, str] | None = None) -> str:
    result = subprocess.run(
        ["git", *args],
        cwd=ROOT,
        env=env,
        text=True,
        capture_output=True,
        check=True,
        timeout=60,
    )
    return result.stdout.strip()


def commit_and_push(build: str, feeds: dict[str, bytes], readme_text: str, token: str, fetcher=_fetch_bytes) -> str:
    if os.environ.get("GITHUB_REPOSITORY") != BRIDGE.REPO:
        raise Error("Publication requires this repository.")
    if _git("rev-parse", "--abbrev-ref", "HEAD") != "main":
        raise Error("Publication requires a checkout of main.")
    if _git("status", "--porcelain"):
        raise Error("Refusing to publish Mac feeds from a dirty checkout.")

    for arch, raw in feeds.items():
        (ROOT / "docs/mac-updates" / f"{arch}.xml").write_bytes(raw)
    (ROOT / "README.md").write_text(readme_text, encoding="utf-8")

    _git("add", "docs/mac-updates/arm64.xml", "docs/mac-updates/x86_64.xml", "README.md")
    _git(
        "-c", "user.name=github-actions[bot]",
        "-c", "user.email=41898282+github-actions[bot]@users.noreply.github.com",
        "commit", "-m", f"Publish signed Mac {build} Sparkle feeds and update README download links",
    )
    sha = _git("rev-parse", "HEAD")

    auth = base64.b64encode(f"x-access-token:{token}".encode("ascii")).decode("ascii")
    push_env = {
        **os.environ,
        "GIT_TERMINAL_PROMPT": "0",
        "GIT_CONFIG_COUNT": "2",
        "GIT_CONFIG_KEY_0": "credential.helper",
        "GIT_CONFIG_VALUE_0": "",
        "GIT_CONFIG_KEY_1": "http.https://github.com/.extraHeader",
        "GIT_CONFIG_VALUE_1": f"Authorization: Basic {auth}",
    }
    _git("push", "origin", "HEAD:main", env=push_env)

    for arch, raw in feeds.items():
        live_url = f"https://raw.githubusercontent.com/{BRIDGE.REPO}/{sha}/docs/mac-updates/{arch}.xml"
        live = fetcher(live_url)
        if live != raw:
            raise Error(f"Published {arch}.xml at {sha} does not match the signed feed.")
    return sha


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true", help="Commit and push promoted feeds to main.")
    args = parser.parse_args()

    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    if args.apply and not token:
        raise Error("Missing GitHub token for Mac feed publication.")

    github = BRIDGE.API("GitHub", token, write=False)
    apple = BRIDGE.API("App Store Connect", ANN["apple_token"]())
    available = ANN["available_builds"](apple, MIN_MAC_BUILD, platforms={"MAC_OS"})
    current = current_published_identity(ROOT / "docs/mac-updates")
    candidate, release, skipped = select_candidate(available, github.pages(RELEASES), current)

    for note in skipped:
        print(f"Skipped {note}", flush=True)
    if candidate is None or release is None:
        print("Mac Direct feeds are already up to date.", flush=True)
        return

    tag = release["tag_name"]
    assets = {asset["name"]: asset for asset in release["assets"]}
    feeds: dict[str, bytes] = {}
    for arch, platform_name in ARCHES:
        dmg_name = f"Plozz-{platform_name}.dmg"
        dmg_asset = assets[dmg_name]
        sha_bytes = download_verified_asset(assets[f"{dmg_name}.sha256"])
        verify_sha256_file(sha_bytes, dmg_asset, dmg_name)
        feed_bytes = download_verified_asset(assets[f"{arch}.xml"])
        verify_feed(
            feed_bytes,
            arch=arch,
            platform_name=platform_name,
            tag=tag,
            marketing=candidate["marketing"],
            build=candidate["build"],
            expected_dmg_size=int(dmg_asset["size"]),
        )
        feeds[arch] = feed_bytes

    readme_text = update_readme_links((ROOT / "README.md").read_text(encoding="utf-8"), tag)
    print(f"Verified Mac Direct feeds for {tag} ({candidate['marketing']} build {candidate['build']}).", flush=True)
    if not args.apply:
        return
    sha = commit_and_push(candidate["build"], feeds, readme_text, token)
    print(f"Published signed Mac {candidate['build']} feeds to main ({sha[:9]}).", flush=True)


if __name__ == "__main__":
    try:
        main()
    except (Error, ValueError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
