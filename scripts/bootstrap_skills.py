#!/usr/bin/env python3
"""Verify vendored skills offline, or restore missing trees without overwriting edits."""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import shutil
import sys
import tempfile
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[1]
SKILLS = ROOT / ".agents" / "skills"
LOCK = ROOT / ".agents" / "skills.lock.json"
IGNORED = {".git", "__pycache__", ".DS_Store", ".pytest_cache", ".mypy_cache"}
PROJECT_SKILLS = {
    "revamped-plex-integration",
    "revamped-audio-fidelity",
    "revamped-playlist-sync",
    "revamped-player-experience",
    "revamped-native-typography",
}


def ignored(path: Path) -> bool:
    return any(part in IGNORED for part in path.parts) or path.suffix == ".pyc"


def fingerprint(directory: Path) -> dict:
    """Hash content plus relative paths; ignore only cache/metadata files."""
    files = {}
    for path in sorted(directory.rglob("*")):
        relative = path.relative_to(directory)
        if ignored(relative):
            continue
        if path.is_symlink():
            raise ValueError(f"Unexpected symlink in skill: {path}")
        if path.is_file():
            files[relative.as_posix()] = hashlib.sha256(path.read_bytes()).hexdigest()
    payload = "".join(f"{name}\0{digest}\n" for name, digest in files.items())
    return {"tree_sha256": hashlib.sha256(payload.encode()).hexdigest(), "files": files}


def skill_name(directory: Path) -> str:
    for line in (directory / "SKILL.md").read_text().splitlines()[1:]:
        if line == "---":
            break
        if line.startswith("name:"):
            return line.partition(":")[2].strip().strip("\"'")
    raise ValueError(f"Missing skill name: {directory / 'SKILL.md'}")


def load_lock() -> dict:
    manifest = json.loads(LOCK.read_text())
    if manifest.get("schema_version") != 1:
        raise ValueError("Unsupported skill lock schema")
    if manifest.get("hash_algorithm") != "sha256-file-and-path-v1":
        raise ValueError("Unsupported skill lock hash algorithm")
    names = [entry["directory"] for entry in manifest["skills"]]
    if len(names) != len(set(names)):
        raise ValueError("Duplicate skill directories in lock")
    for name in names:
        if not name or Path(name).name != name or name in {".", ".."}:
            raise ValueError(f"Invalid skill directory in lock: {name!r}")
    return manifest


def inspect_skill(entry: dict) -> list[str]:
    directory = SKILLS / entry["directory"]
    if not directory.is_dir():
        return [f"Missing: {entry['directory']}"]
    if not (directory / "SKILL.md").is_file():
        return [f"Missing SKILL.md: {entry['directory']}"]
    actual = fingerprint(directory)
    if actual == {key: entry.get(key) for key in ("tree_sha256", "files")}:
        return []
    expected = entry.get("files", {})
    changed = sorted(name for name in set(expected) | set(actual["files"])
                     if expected.get(name) != actual["files"].get(name))
    return [f"Hash mismatch: {entry['directory']} ({', '.join(changed[:5])}"
            f"{' …' if len(changed) > 5 else ''})"]


def download_pinned(entry: dict, destination: Path) -> None:
    """Restore only the selected upstream tree from an immutable GitHub commit."""
    repository = entry["repository"]
    prefix = "https://github.com/"
    if not repository.startswith(prefix):
        raise ValueError(f"Unsupported upstream repository: {repository}")
    repo = repository[len(prefix):]
    commit = entry["commit"]
    if len(repo.split("/")) != 2 or len(commit) != 40 or any(c not in "0123456789abcdef" for c in commit):
        raise ValueError("Repository or commit is not an immutable GitHub source")
    url = f"https://codeload.github.com/{repo}/zip/{commit}"
    request = urllib.request.Request(url, headers={"User-Agent": "RevAMPed-skill-bootstrap/1"})
    with urllib.request.urlopen(request, timeout=60) as response:
        archive = response.read()
    with zipfile.ZipFile(io.BytesIO(archive)) as zipped:
        root_prefix = f"{repo.split('/')[-1]}-{commit}/{entry['upstream_path']}/"
        selected = [item for item in zipped.infolist() if item.filename.startswith(root_prefix)]
        if not selected:
            raise ValueError("Pinned skill path missing from upstream archive")
        destination.mkdir()
        for item in selected:
            relative = PurePosixPath(item.filename[len(root_prefix):])
            if relative == PurePosixPath("."):
                continue
            if relative.is_absolute() or ".." in relative.parts or "\\" in str(relative):
                raise ValueError("Unsafe archive member")
            if ((item.external_attr >> 16) & 0o170000) == 0o120000:
                raise ValueError("Unexpected upstream symlink")
            output = destination.joinpath(*relative.parts)
            if item.is_dir():
                output.mkdir(parents=True, exist_ok=True)
            else:
                output.parent.mkdir(parents=True, exist_ok=True)
                output.write_bytes(zipped.read(item))
                mode = (item.external_attr >> 16) & 0o777
                if mode:
                    output.chmod(mode)


def restore(entry: dict) -> None:
    destination = SKILLS / entry["directory"]
    if destination.exists():
        raise ValueError(f"Refusing to overwrite existing skill: {destination}")
    # Stage beside destination, verify hashes, then rename atomically.
    SKILLS.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".restore-", dir=SKILLS.parent) as temp:
        staged = Path(temp) / entry["directory"]
        if entry["source_type"] == "local-installed":
            source = Path(entry["origin"])
            if not source.is_dir():
                raise ValueError(f"Original local source is unavailable for {entry['directory']}; "
                                 "restore its vendored directory from version control")
            shutil.copytree(source, staged, ignore=shutil.ignore_patterns(*IGNORED, "*.pyc"))
        elif entry["source_type"] == "upstream-download":
            download_pinned(entry, staged)
        else:
            raise ValueError(f"Restore project-authored skill {entry['directory']} from version control")
        if fingerprint(staged) != {key: entry[key] for key in ("tree_sha256", "files")}:
            raise ValueError(f"Restored source no longer matches lock: {entry['directory']}; nothing installed")
        staged.rename(destination)
    print(f"Restored {entry['directory']}")


def refresh_project_lock(manifest: dict) -> None:
    """Explicitly accept authored-skill changes; never re-pin modified vendor content."""
    for entry in manifest["skills"]:
        if entry["source_type"] != "project-authored":
            problems = inspect_skill(entry)
            if problems:
                raise ValueError("Cannot refresh while vendor content differs: " + "; ".join(problems))
    by_name = {entry["directory"]: entry for entry in manifest["skills"]}
    for name in sorted(PROJECT_SKILLS):
        directory = SKILLS / name
        if not (directory / "SKILL.md").is_file():
            raise ValueError(f"Required authored skill missing: {name}")
        by_name[name] = {
            "directory": name,
            "skill_name": skill_name(directory),
            "source_type": "project-authored",
            "origin": "RevAMPed prompt pack",
            **fingerprint(directory),
        }
    manifest["skills"] = sorted(by_name.values(), key=lambda entry: entry["directory"])
    manifest["generated_at_utc"] = dt.datetime.now(dt.timezone.utc).isoformat()
    LOCK.write_text(json.dumps(manifest, indent=2) + "\n")
    print("Refreshed project-authored skill hashes; vendor pins unchanged.")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    action = parser.add_mutually_exclusive_group()
    action.add_argument("--check", action="store_true", help="Offline integrity check only; make no changes")
    action.add_argument("--check-project", action="store_true",
                        help="Check the five project-authored skill trees offline without restoring mirrors")
    action.add_argument("--refresh-lock", action="store_true", help="Explicitly update only authored skill hashes")
    args = parser.parse_args()
    try:
        manifest = load_lock()
        entries = manifest["skills"]
        if args.check_project:
            entries = [entry for entry in entries if entry["source_type"] == "project-authored"]
            if {entry["directory"] for entry in entries} != PROJECT_SKILLS:
                raise ValueError("Project skill list and provenance must match the authored set")
            if any((SKILLS / entry["directory"]).is_symlink() for entry in entries):
                raise ValueError("Project skills must be local directories")
        elif args.refresh_lock:
            refresh_project_lock(manifest)
        elif not args.check:
            for entry in manifest["skills"]:
                if not (SKILLS / entry["directory"]).exists():
                    restore(entry)
        problems = [problem for entry in entries for problem in inspect_skill(entry)]
        registered = {entry["directory"] for entry in manifest["skills"]}
        if SKILLS.exists():
            problems.extend(f"Unregistered skill: {path.name} (review provenance before locking it)"
                            for path in SKILLS.iterdir()
                            if path.is_dir() and not path.name.startswith(".") and path.name not in registered)
        if problems:
            print("\n".join(problems), file=sys.stderr)
            print("Existing/edited skill trees were not overwritten.", file=sys.stderr)
            return 1
        if args.check_project:
            print(f"OK: {len(entries)} project-authored skill trees match the lock (offline verification).")
        else:
            print(f"OK: {len(manifest['skills'])} skill trees match the lock (offline verification).")
        return 0
    except (OSError, ValueError, KeyError, zipfile.BadZipFile) as error:
        print(f"Skill bootstrap failed: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
