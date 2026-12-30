#!/usr/bin/env python3
"""Verify vendored skills offline, or restore missing trees without overwriting edits."""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import re
import stat
import shutil
import sys
import tempfile
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[1]
SKILLS = ROOT / ".agents" / "skills"
LOCK = ROOT / ".agents" / "skills.lock.json"
# Same immutable recovery input as verify-decode-lineage.py. No user-supplied pins.
ARCHIVE_SHA256 = "799d4d32b38cdb1ee16491aa5fe231d2fc289b8945fc8062dcd4466f745d0e1b"
IGNORED = {".git", "__pycache__", ".DS_Store", ".pytest_cache", ".mypy_cache"}
PROJECT_SKILLS = {
    "revamped-plex-integration",
    "revamped-audio-fidelity",
    "revamped-playlist-sync",
    "revamped-player-experience",
    "revamped-native-typography",
}

# Current project guidance lives beside the original five. These reviewed
# Markdown-only additions never change the historical lock or archive pins.
CODEC_SKILLS = {
    "revamped-codec-qualification": "cad32c7c25ee5d5e2aed4138265170028f2cfcffd31046f99b83e242afd8af5e",
    "revamped-ffmpeg-transport": "b63767bacd982d409aa946eb444d502a3be9d2b5397464e2ec2cb709dbd6ae57",
    "revamped-spatial-audio": "61c14ca92e382c3533ba2a9e3856a275c6345a6c0e6e8d7dba1ec9319f07ec29",
}


EXPERIENCE_SKILLS = {
    "revamped-library-intelligence": "460f4f4cdea851c1581e34b55d48195c175a6bc428cba0d0e5e260727dea649a",
    "revamped-playback-motion": "c9870d100f6bff1970d0521c8e6a05e4af79bc62bde7d0e6d5ad0884e29dad7d",
    "revamped-prism-materials": "b1b9ea07c569990c31c5b1768fd70d3ffc38cb4c2b283afcfda788e2d182172d",
}


def current_skills() -> dict[str, str]:
    if CODEC_SKILLS.keys() & EXPERIENCE_SKILLS.keys() or PROJECT_SKILLS & (CODEC_SKILLS.keys() | EXPERIENCE_SKILLS.keys()):
        raise ValueError("Overlapping project skill names")
    return CODEC_SKILLS | EXPERIENCE_SKILLS


def check_current_skills() -> None:
    if SKILLS.is_symlink() or SKILLS.parent.is_symlink():
        raise ValueError("Expected a local skill root")
    for name, digest in current_skills().items():
        directory = SKILLS / name
        file = directory / "SKILL.md"
        if (directory.is_symlink() or not directory.is_dir() or list(directory.iterdir()) != [file]
                or file.is_symlink() or not file.is_file() or file.stat().st_nlink != 1
                or file.stat().st_size > 8192 or file.stat().st_mode & 0o111
                or hashlib.sha256(file.read_bytes()).hexdigest() != digest
                or check_header(file.read_text(), name, file)):
            raise ValueError(f"Expected a reviewed Markdown-only skill: {name}")


def ignored(path: Path) -> bool:
    return any(part in IGNORED for part in path.parts) or path.suffix == ".pyc"


def tree_digest(files: dict[str, str]) -> str:
    payload = "".join(f"{name}\0{files[name]}\n" for name in sorted(files, key=PurePosixPath))
    return hashlib.sha256(payload.encode()).hexdigest()


def fingerprint(directory: Path, *, strict: bool = False) -> dict:
    """Hash content plus relative paths; ignore only cache/metadata files."""
    files = {}
    for path in sorted(directory.rglob("*")):
        relative = path.relative_to(directory)
        if not strict and ignored(relative):
            continue
        if path.is_symlink():
            raise ValueError(f"Unexpected symlink in skill: {path}")
        if strict and not path.is_dir() and (not path.is_file() or path.stat().st_nlink != 1):
            raise ValueError("Expected a regular skill file")
        if path.is_file():
            files[relative.as_posix()] = hashlib.sha256(path.read_bytes()).hexdigest()
    return {"tree_sha256": tree_digest(files), "files": files}


def skill_name(directory: Path) -> str:
    for line in (directory / "SKILL.md").read_text().splitlines()[1:]:
        if line == "---":
            break
        if line.startswith("name:"):
            return line.partition(":")[2].strip().strip("\"'")
    raise ValueError(f"Missing skill name: {directory / 'SKILL.md'}")


def load_lock(raw: bytes | None = None) -> dict:
    manifest = json.loads(LOCK.read_text() if raw is None else raw)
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


def check_header(text: str, expected: str, relative: Path) -> list[str]:
    """Read the two required fields without loading YAML extensions or skill code."""
    if not text.startswith("---\n"):
        return [f"Missing YAML frontmatter: {relative}"]
    header, end, _ = (text[4:] + "\n").partition("\n---\n")
    if not end:
        return [f"Unclosed YAML frontmatter: {relative}"]
    errors = []
    for key in ("name", "description"):
        fields = re.findall(rf"(?m)^{key}:[ \t]*(.*(?:\n[ \t]+.*)*)$", header)
        value = fields[0].strip().strip("\"'").strip() if len(fields) == 1 else ""
        if not value or re.fullmatch(r"[|>][-+]?", value):
            errors.append(f"Missing/empty {key}: {relative}")
        elif key == "name" and value != expected:
            errors.append(f"Skill name differs from lock: {relative}")
    return errors


def archive_evidence(path: Path) -> tuple[dict, dict[Path, bytes], set[Path]]:
    """Validate the pinned snapshot, but supply only wholly absent vendor trees."""
    if path.is_symlink() or not path.is_file():
        raise ValueError("Expected a regular archive")
    # Read once, bound the input, and verify it before parsing any archive data.
    with path.open("rb") as source:
        raw = source.read(32 * 1024 * 1024 + 1)
    if hashlib.sha256(raw).hexdigest() != ARCHIVE_SHA256:
        raise ValueError("Unrecognized recovery archive")
    if (SKILLS.parent.is_symlink() or SKILLS.is_symlink() or not SKILLS.is_dir()
            or LOCK.is_symlink() or not LOCK.is_file() or LOCK.stat().st_nlink != 1):
        raise ValueError("Local skill root or lock missing or linked")
    lock = LOCK.read_bytes()
    prefix = SKILLS.relative_to(ROOT).as_posix() + "/"
    lock_name = LOCK.relative_to(ROOT).as_posix()
    absent = {}
    archived_trees = 0
    with zipfile.ZipFile(io.BytesIO(raw)) as archive:
        if (len(set(archive.namelist())) != len(archive.infolist())
                or any(i.filename != i.orig_filename for i in archive.infolist())):
            raise ValueError("Ambiguous archive path")
        # The prompt pack references omitted historical handoffs. Validate
        # exact member metadata only. Never load their contents as guidance.
        handoffs = {ROOT / i.filename for i in archive.infolist()
                    if re.fullmatch(r"docs/polish/handoffs/[^/\\]+\.md", i.filename)
                    and stat.S_ISREG(i.external_attr >> 16) and i.file_size > 0}
        members = [i for i in archive.infolist() if i.filename == lock_name or i.filename.startswith(prefix)]
        if any(not stat.S_ISREG(i.external_attr >> 16) for i in members):
            raise ValueError("Unexpected archive member type")
        names = {i.filename for i in members}
        if lock_name not in names or archive.read(lock_name) != lock:
            raise ValueError("Archive lock mismatch")
        entries = load_lock(lock)["skills"]
        authored = {e["directory"] for e in entries if e["source_type"] == "project-authored"}
        if authored != PROJECT_SKILLS:
            raise ValueError("Authored skill set mismatch")
        check_current_skills()
        registered = {e["directory"] for e in entries} | current_skills().keys()
        if any(p.is_symlink() or p.name not in registered for p in SKILLS.iterdir()):
            raise ValueError("Unexpected local skill or link")
        for entry in entries:
            name = entry["directory"]
            local = SKILLS / name
            present = local.exists()
            if present:
                expected = {k: entry[k] for k in ("tree_sha256", "files")}
                if not local.is_dir() or fingerprint(local, strict=True) != expected:
                    raise ValueError("Local skill differs from lock")
            elif name in authored:
                raise ValueError("Required authored skill missing")
            else:
                archived_trees += 1
            digests = {}
            for relative, digest in entry["files"].items():
                key = prefix + name + "/" + relative
                member = PurePosixPath(key)
                if key not in names or member.as_posix() != key or ".." in member.parts or "\\" in key:
                    raise ValueError("Invalid or missing locked path")
                names.remove(key)
                data = archive.read(key)
                digests[relative] = hashlib.sha256(data).hexdigest()
                if digests[relative] != digest:
                    raise ValueError("Archived skill file mismatch")
                if relative == "SKILL.md" and check_header(data.decode(), entry["skill_name"], Path(key)):
                    raise ValueError("Invalid archived frontmatter")
                if not present:
                    absent[ROOT / key] = data
            if "SKILL.md" not in digests or tree_digest(digests) != entry["tree_sha256"]:
                raise ValueError("Archived skill tree mismatch")
        if names != {lock_name}:
            raise ValueError("Unexpected archived skill file")
    return dict(schema=1, scope="offline-guidance-archive", archiveSHA256=ARCHIVE_SHA256,
                lockSHA256=hashlib.sha256(lock).hexdigest(), lockedTrees=len(entries),
                lockedFiles=len(members) - 1, localTrees=len(entries) - archived_trees,
                archivedOnlyTrees=archived_trees, archivedOnlyFiles=len(absent),
                projectTrees=len(authored), frontmatter=len(entries), codecTrees=len(CODEC_SKILLS),
                experienceTrees=len(EXPERIENCE_SKILLS)), absent, handoffs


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
                        help="Check the original and current project skills offline without restoring mirrors")
    action.add_argument("--refresh-lock", action="store_true", help="Explicitly update only authored skill hashes")
    parser.add_argument("--archive", type=Path, help="Check missing vendor trees in a pinned recovery ZIP with --check")
    args = parser.parse_args()
    if args.archive is not None:
        if not args.check:
            parser.error("--archive requires --check")
        try:
            facts, _, _ = archive_evidence(args.archive)
        except (OSError, ValueError, KeyError, zipfile.BadZipFile):
            print("Archive skill verification failed.", file=sys.stderr)
            return 1
        print(json.dumps(facts, sort_keys=True))
        return 0
    try:
        check_current_skills()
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
        registered = {entry["directory"] for entry in manifest["skills"]} | current_skills().keys()
        if SKILLS.exists():
            problems.extend(f"Unregistered skill: {path.name} (review provenance before locking it)"
                            for path in SKILLS.iterdir()
                            if path.is_dir() and not path.name.startswith(".") and path.name not in registered)
        if problems:
            print("\n".join(problems), file=sys.stderr)
            print("Existing/edited skill trees were not overwritten.", file=sys.stderr)
            return 1
        if args.check_project:
            print(f"OK: {len(entries)} original project skills, {len(CODEC_SKILLS)} codec skills "
                  f"and {len(EXPERIENCE_SKILLS)} experience skills verified offline.")
        else:
            print(f"OK: {len(manifest['skills'])} skill trees match the lock (offline verification).")
        return 0
    except (OSError, ValueError, KeyError, zipfile.BadZipFile) as error:
        print(f"Skill bootstrap failed: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
