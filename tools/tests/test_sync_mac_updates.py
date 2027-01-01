#!/usr/bin/env python3
"""Offline tests for Mac Direct Sparkle feed promotion."""

from __future__ import annotations

import base64
import hashlib
import importlib.util
from pathlib import Path
import runpy
import tempfile
import unittest


HAS_CRYPTO = importlib.util.find_spec("cryptography") is not None
ROOT = Path(__file__).resolve().parents[2]
SYNC = runpy.run_path(str(ROOT / "tools/sync-mac-updates.py"))
Error = SYNC["Error"]


def make_signed_feed(
    private_key,
    *,
    arch: str,
    platform_name: str,
    tag: str,
    marketing: str,
    build: str,
    dmg_size: int,
    bundle_id: str = "com.thatcube.Plozz.Direct",
) -> bytes:
    hw = f"\n            <sparkle:hardwareRequirements>{arch}</sparkle:hardwareRequirements>" if arch == "arm64" else ""
    dmg_sig = base64.b64encode(private_key.sign(b"dmg")).decode("ascii")
    payload = (
        f'<?xml version="1.0" standalone="yes"?>'
        f'<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">\n'
        f"    <channel>\n"
        f"        <title>Plozz</title>\n"
        f"        <sparkle:bundleIdentifier>{bundle_id}</sparkle:bundleIdentifier>\n"
        f"        <item>\n"
        f"            <title>{marketing}</title>\n"
        f"            <sparkle:version>{build}</sparkle:version>\n"
        f"            <sparkle:shortVersionString>{marketing}</sparkle:shortVersionString>{hw}\n"
        f'            <enclosure url="https://github.com/brandomoore/Plozz/releases/download/{tag}/Plozz-{platform_name}.dmg"'
        f' length="{dmg_size}" type="application/octet-stream" sparkle:edSignature="{dmg_sig}"></enclosure>\n'
        f"        </item>\n"
        f"    </channel>\n"
        f"</rss>"
    ).encode("utf-8")
    sig = base64.b64encode(private_key.sign(payload)).decode("ascii")
    trailer = f"<!-- sparkle-signatures:\nedSignature: {sig}\nlength: {len(payload)}\n-->".encode("utf-8")
    return payload + trailer


def release_with_assets(tag: str, names: tuple[str, ...], *, draft: bool = False) -> dict:
    return {
        "tag_name": tag,
        "draft": draft,
        "assets": [
            {
                "name": name,
                "size": 100,
                "browser_download_url": f"https://github.com/brandomoore/Plozz/releases/download/{tag}/{name}",
            }
            for name in names
        ],
    }


class SyncMacUpdatesTests(unittest.TestCase):
    def setUp(self) -> None:
        if HAS_CRYPTO:
            from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
            from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

            self.key = Ed25519PrivateKey.generate()
            self.pub_b64 = base64.b64encode(
                self.key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
            ).decode("ascii")

    @unittest.skipUnless(HAS_CRYPTO, "cryptography is installed in the live sync job")
    def test_committed_mac_feeds_pass_real_pinned_signature_check(self) -> None:
        feeds_dir = ROOT / "docs/mac-updates"
        marketing, build = SYNC["parse_feed_identity"]((feeds_dir / "arm64.xml").read_bytes())
        tag = SYNC["NOTES"].release_tag(build)
        for arch, platform_name in SYNC["ARCHES"]:
            raw = (feeds_dir / f"{arch}.xml").read_bytes()
            idx = raw.index(SYNC["SIG_MARKER"])
            import xml.etree.ElementTree as ET
            enclosure = ET.fromstring(raw[:idx]).find("channel/item/enclosure")
            SYNC["verify_feed"](
                raw,
                arch=arch,
                platform_name=platform_name,
                tag=tag,
                marketing=marketing,
                build=build,
                expected_dmg_size=int(enclosure.get("length")),
            )

    @unittest.skipUnless(HAS_CRYPTO, "cryptography is installed in the live sync job")
    def test_verify_feed_accepts_valid_and_rejects_tampered_or_mismatched(self) -> None:
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
        from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat
        raw = make_signed_feed(
            self.key,
            arch="arm64",
            platform_name="AppleSilicon",
            tag="release/083",
            marketing="2027.1.2",
            build="83",
            dmg_size=12345,
        )
        SYNC["verify_feed"](
            raw,
            arch="arm64",
            platform_name="AppleSilicon",
            tag="release/083",
            marketing="2027.1.2",
            build="83",
            expected_dmg_size=12345,
            public_key=self.pub_b64,
        )
        with self.assertRaises(Error):
            SYNC["verify_feed"](
                raw.replace(b"Plozz</title>", b"Other</title>"),
                arch="arm64",
                platform_name="AppleSilicon",
                tag="release/083",
                marketing="2027.1.2",
                build="83",
                expected_dmg_size=12345,
                public_key=self.pub_b64,
            )
        with self.assertRaises(Error):
            SYNC["verify_feed"](
                raw,
                arch="arm64",
                platform_name="AppleSilicon",
                tag="release/083",
                marketing="2027.1.2",
                build="83",
                expected_dmg_size=99999,
                public_key=self.pub_b64,
            )
        other_key = base64.b64encode(
            Ed25519PrivateKey.generate().public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
        ).decode("ascii")
        with self.assertRaises(Error):
            SYNC["verify_feed"](
                raw,
                arch="arm64",
                platform_name="AppleSilicon",
                tag="release/083",
                marketing="2027.1.2",
                build="83",
                expected_dmg_size=12345,
                public_key=other_key,
            )

    def test_select_candidate_picks_newest_complete_and_never_downgrades(self) -> None:
        all_assets = SYNC["required_asset_names"]()
        available = [
            {"marketing": "2026.12.27", "build": "82.7", "platforms": {"MAC_OS"}},
            {"marketing": "2026.12.27", "build": "82.8", "platforms": {"MAC_OS"}},
            {"marketing": "2026.12.27", "build": "82.9", "platforms": {"MAC_OS"}},
        ]
        releases = [
            release_with_assets("release/082.7", all_assets),
            release_with_assets("release/082.8", all_assets),
            release_with_assets("release/082.9", ("Plozz-AppleSilicon.dmg",)),
        ]
        current = ((2026, 12, 27), (82, 7, 0))
        candidate, rel, skipped = SYNC["select_candidate"](available, releases, current)
        self.assertEqual(candidate["build"], "82.8")
        self.assertEqual(rel["tag_name"], "release/082.8")
        self.assertEqual(len(skipped), 1)
        self.assertIn("release/082.9", skipped[0])

        none_cand, none_rel, _ = SYNC["select_candidate"](available[:1], releases[:1], current)
        self.assertIsNone(none_cand)
        self.assertIsNone(none_rel)

    def test_verify_sha256_file_and_download_checks(self) -> None:
        body = b"hello-dmg"
        digest = hashlib.sha256(body).hexdigest()
        asset = {
            "name": "Plozz-Intel.dmg",
            "size": len(body),
            "digest": f"sha256:{digest}",
            "browser_download_url": "https://github.com/brandomoore/Plozz/releases/download/release/083/Plozz-Intel.dmg",
        }
        SYNC["verify_sha256_file"](f"{digest}  Plozz-Intel.dmg\n".encode(), asset, "Plozz-Intel.dmg")
        with self.assertRaises(Error):
            SYNC["verify_sha256_file"](f"{'0' * 64}  Plozz-Intel.dmg\n".encode(), asset, "Plozz-Intel.dmg")
        self.assertEqual(SYNC["download_verified_asset"](asset, fetcher=lambda _: body), body)
        with self.assertRaises(Error):
            SYNC["download_verified_asset"](asset, fetcher=lambda _: b"tampered!")

    def test_update_readme_links_updates_all_three_mac_links_only(self) -> None:
        readme = (ROOT / "README.md").read_text(encoding="utf-8")
        updated = SYNC["update_readme_links"](readme, "release/083.1")
        self.assertIn("/releases/download/release/083.1/Plozz-AppleSilicon.dmg", updated)
        self.assertIn("/releases/download/release/083.1/Plozz-Intel.dmg", updated)
        self.assertIn("/releases/tag/release/083.1", updated)
        with self.assertRaises(Error):
            SYNC["update_readme_links"]("no links here", "release/083.1")

    @unittest.skipUnless(HAS_CRYPTO, "cryptography is installed in the live sync job")
    def test_current_published_identity_reads_directory_and_rejects_mismatch(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            feeds = Path(tmp)
            (feeds / "arm64.xml").write_bytes(
                make_signed_feed(
                    self.key, arch="arm64", platform_name="AppleSilicon",
                    tag="release/083", marketing="2027.1.2", build="83", dmg_size=10,
                )
            )
            (feeds / "x86_64.xml").write_bytes(
                make_signed_feed(
                    self.key, arch="x86_64", platform_name="Intel",
                    tag="release/083", marketing="2027.1.2", build="83", dmg_size=20,
                )
            )
            self.assertEqual(SYNC["current_published_identity"](feeds), ((2027, 1, 2), (83, 0, 0)))
            (feeds / "x86_64.xml").write_bytes(
                make_signed_feed(
                    self.key, arch="x86_64", platform_name="Intel",
                    tag="release/084", marketing="2027.1.2", build="84", dmg_size=20,
                )
            )
            with self.assertRaises(Error):
                SYNC["current_published_identity"](feeds)


if __name__ == "__main__":
    unittest.main()
