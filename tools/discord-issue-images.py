#!/usr/bin/env python3
"""Read current Discord screenshot links from a Plozz issue and its replies."""

import argparse
import json
from pathlib import Path
import re
import runpy
import subprocess
import sys
import tempfile


BRIDGE = runpy.run_path(str(Path(__file__).with_name("discord-bridge.py")))
IMAGE = re.compile(
    r"^- \[[^\]\n]*\]\(<(https://(?:cdn\.discordapp\.com|media\.discordapp\.net)"
    r"/attachments/[0-9]+/([0-9]+)/[^\s/<>\"\\?]+?\.(?:jpe?g|png|gif|webp)"
    r"(?:\?[^\s<>\"\\]*)?)>\)\r?$", re.MULTILINE | re.IGNORECASE
)


def images(record):
    body = record.get("body") or ""
    if (record.get("user") or {}).get("login") != BRIDGE["GITHUB_BOT"]:
        return {}
    meta = BRIDGE["metadata"](body)
    if not meta or meta["kind"] not in ("report", "reply"):
        return {}
    _, start, rest = body.partition(BRIDGE["START"])
    region, end, _ = rest.partition(BRIDGE["END"])
    if not start or not end:
        return {}
    return {identifier: url for url, identifier in IMAGE.findall(region)}


def download(url):
    # Keep signed URLs off the command line and out of diagnostics. No redirects.
    result = subprocess.run(
        ["curl", "-q", "--silent", "--fail", "--globoff", "--max-time", "20",
         "--max-filesize", "10485760", "--config", "-"],
        input=f'url = "{url}"\n'.encode(), capture_output=True, timeout=25
    )
    data = result.stdout
    if result.returncode or len(data) > 10485760:
        return None
    for signature, suffix in [(b"\xff\xd8\xff", "jpg"), (b"\x89PNG\r\n\x1a\n", "png"),
                              (b"GIF87a", "gif"), (b"GIF89a", "gif")]:
        if data.startswith(signature):
            return suffix, data
    if data.startswith(b"RIFF") and data[8:12] == b"WEBP":
        return "webp", data
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("issue", type=int)
    number = parser.parse_args().issue
    if number < 1:
        parser.error("Expected a positive issue number")
    path = f"repos/{BRIDGE['REPO']}/issues/{number}"
    links = images(json.loads(subprocess.check_output(["gh", "api", path], timeout=30)))
    pages = subprocess.check_output(["gh", "api", "--paginate", "--slurp", path + "/comments"], timeout=60)
    for page in json.loads(pages):
        for comment in page:
            links.update(images(comment))
    if not links:
        sys.exit("No mirrored JPEG, PNG, GIF or WebP images found.")
    directory = Path(tempfile.mkdtemp(prefix=f"plozz-{number}-"))
    failed = False
    for identifier, url in links.items():
        image = download(url)
        if not image:
            print(f"Image {identifier} unavailable. Check the original Discord message or retry after sync.", file=sys.stderr)
            failed = True
            continue
        suffix, data = image
        destination = directory / f"{identifier}.{suffix}"
        destination.write_bytes(data)
        print(destination)
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
