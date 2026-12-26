#!/usr/bin/env python3
"""Verify or restore locked codec research archives; never extract, build, or install."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import urllib.parse
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = ROOT / "research/codecs/manifest.json"
CACHE = ROOT / ".cache/codec-sources"


def verify(path: Path, source: dict) -> None:
    if path.stat().st_size != source["bytes"]:
        raise ValueError(f"Size mismatch: {path.name}")
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    if digest.hexdigest() != source["sha256"]:
        raise ValueError(f"SHA-256 mismatch: {path.name}")


def restore(source: dict, destination: Path) -> None:
    destination.parent.mkdir(parents=True, exist_ok=True)
    request = urllib.request.Request(source["url"], headers={"User-Agent": "RevAMPed-source-research/1"})
    staged = None
    try:
        with urllib.request.urlopen(request, timeout=45) as response:
            if urllib.parse.urlsplit(response.geturl()).scheme != "https":
                raise ValueError("Refusing a non-HTTPS download destination")
            with tempfile.NamedTemporaryFile(dir=destination.parent, prefix=".source-", delete=False) as handle:
                staged = Path(handle.name)
                received = 0
                while chunk := response.read(1024 * 1024):
                    received += len(chunk)
                    if received > source["bytes"]:
                        raise ValueError(f"Download exceeds locked size: {destination.name}")
                    handle.write(chunk)
        verify(staged, source)
        # Same-filesystem hard link atomically publishes complete bytes without replacement.
        os.link(staged, destination)
    finally:
        if staged is not None:
            staged.unlink(missing_ok=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Offline, read-only hash verification; missing files fail.")
    args = parser.parse_args()
    try:
        manifest = json.loads(MANIFEST.read_text())
        if manifest.get("schema_version") != 1:
            raise ValueError("Unsupported codec manifest schema")
        cache = CACHE.resolve()
        if not cache.is_relative_to(ROOT.resolve()):
            raise ValueError("Codec cache must stay inside the project")
        records = []
        seen = set()
        for dependency in manifest["dependencies"]:
            source = dependency["downloaded_release_source"]
            destination = (ROOT / source["cache_path"]).resolve()
            if not destination.is_relative_to(cache) or destination == cache or destination in seen:
                raise ValueError("Invalid or repeated codec cache path")
            if not re.fullmatch(r"[a-f0-9]{64}", source["sha256"]):
                raise ValueError("Invalid locked source hash")
            if not isinstance(source["bytes"], int) or source["bytes"] <= 0:
                raise ValueError("Invalid locked source size")
            if urllib.parse.urlsplit(source["url"]).scheme != "https":
                raise ValueError("Codec source URLs must use HTTPS")
            seen.add(destination)
            records.append((dependency["repository"], source, destination))
        # Validate all existing artifacts before performing any missing-file downloads.
        for _, source, destination in records:
            if destination.exists():
                verify(destination, source)
            elif args.check:
                raise ValueError(f"Missing archive: {destination.relative_to(ROOT)}")
        for repository, source, destination in records:
            if not destination.exists():
                print(f"Downloading {repository} {source['version']} ...", flush=True)
                restore(source, destination)
        print(f"OK: {len(records)} locked codec source archives; {sum(s['bytes'] for _, s, _ in records):,} bytes verified.")
        print("Source identity only: no archive extracted, dependency installed, decoder built, or playback qualified.")
        return 0
    except (OSError, KeyError, ValueError) as error:
        print(f"FAILED: {error}. Existing archives were not replaced; review the manifest or restore the missing source.", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
