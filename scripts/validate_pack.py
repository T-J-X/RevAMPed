#!/usr/bin/env python3
"""Check prompt-pack completeness, authored Markdown links, and vendored skill integrity."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys
import urllib.parse
import zipfile

sys.dont_write_bytecode = True
import bootstrap_skills

ROOT = Path(__file__).resolve().parents[1]
REQUIRED_DOCS = (
    "README.md", "AGENTS.md", "TASKS.md", "skills.md",
    "prompts/IOS_ORCHESTRATOR.md", "prompts/MACOS_ORCHESTRATOR.md",
    "apps/ios/AGENTS.md", "apps/ios/skills.md",
    "apps/macos/AGENTS.md", "apps/macos/skills.md",
    "docs/ARCHITECTURE.md", "docs/DESIGN_DIRECTION.md", "docs/ACCEPTANCE.md",
    "docs/PLEX_AND_AUDIO_RESEARCH.md", "docs/TOOLCHAIN_BASELINE.md", "docs/WORK_PACKETS.md",
    "docs/UI_GUI_RESEARCH.md", "docs/CODEC_DEPENDENCY_AUDIT.md",
    "docs/SETTINGS_AND_PLAYBACK_SPEC.md", "docs/FEATURES_AND_OPTIONS.md",
    "docs/PRODUCTION_POLISH_HANDOVER.md", "docs/POLISH_WORK_QUEUE.md",
    "prompts/PRODUCTION_POLISH_ORCHESTRATOR.md", "prompts/PRODUCTION_POLISH_WORKER.md",
    "docs/POLISH_STATUS.md",
    "docs/evidence/IOS_POLISH_HANDOVER_AUDIT_2026-09-30.md",
    "docs/evidence/HANDOVER_VALIDATION_2026-09-30.md",
    "docs/evidence/MACOS_POLISH_HANDOVER_CHECKS_2026-09-30.md",
)
# These are documentation checks, not an attempt to parse all CommonMark syntax.
LINK = re.compile(r"!?\[[^\]\n]*\]\((<[^>]+>|[^\s)]+)(?:\s+[^)]*)?\)")
REFERENCE = re.compile(r"^\s{0,3}\[[^\]\n]+\]:\s*(<[^>]+>|[^\s]+)", re.MULTILINE)


def local_links(text: str):
    # Ignore fenced examples so planned future code/file snippets aren't treated as links.
    body = re.sub(r"(?ms)^\s*(`{3,}|~{3,}).*?^\s*\1\s*$",
                  lambda match: "\n" * match.group(0).count("\n"), text)
    for match in list(LINK.finditer(body)) + list(REFERENCE.finditer(body)):
        target = match.group(1).strip("<>")
        parsed = urllib.parse.urlsplit(target)
        if parsed.scheme or target.startswith(("#", "//")):
            continue
        location = urllib.parse.unquote(parsed.path)
        if not location:
            continue
        # Markdown documentation may link a file at a line number.
        location = re.sub(r":\d+$", "", location)
        yield body.count("\n", 0, match.start()) + 1, target, location


def check_links(path: Path) -> list[str]:
    return [f"Broken local link: {path.relative_to(ROOT)}:{line} -> {target}"
            for line, target, location in local_links(path.read_text())
            if not (path.parent / location).resolve().exists()]


def archive_pack(archive: Path) -> dict:
    facts, absent, handoffs = bootstrap_skills.archive_evidence(archive)
    skills = bootstrap_skills.SKILLS
    directories = {parent for path in (*absent, *handoffs) for parent in path.parents}

    def target(parent: Path, relative: str) -> Path:
        # Resolve one component at a time. A local symlink, even a dangling
        # one, cannot redirect a document into an approved missing skill.
        if Path(relative).anchor:
            raise ValueError("Expected a relative link")
        for part in Path(relative).parts:
            if parent not in directories and not parent.is_dir():
                raise ValueError("Invalid link directory")
            parent = parent.parent if part == ".." else parent / part
            if not parent.is_relative_to(ROOT) or parent.is_symlink():
                raise ValueError("Link outside checkout or through a symlink")
        if parent in handoffs and parent.exists() and (not parent.is_file() or not parent.stat().st_size):
            raise ValueError("Invalid local handoff")
        if parent not in absent and parent not in handoffs and not parent.exists():
            raise ValueError("Unresolved local link")
        return parent

    authored = [target(ROOT, name) for name in REQUIRED_DOCS]
    for path in authored:
        if path in absent or not path.is_file() or path.stat().st_nlink != 1 or not path.read_text().strip():
            raise ValueError("Missing, linked or empty required document")
    vendor = []
    for path in [*skills.rglob("*.md"), *absent]:
        if path.suffix == ".md":
            project = path.relative_to(skills).parts[0] in (
                bootstrap_skills.PROJECT_SKILLS | bootstrap_skills.current_skills().keys())
            (authored if project else vendor).append(path)
    linked = historical = vendor_links = 0
    for path in [*authored, *vendor]:
        text = absent[path].decode() if path in absent else path.read_text()
        for _, _, location in local_links(text):
            destination = target(path.parent, location)
            if path in vendor:
                vendor_links += 1
            elif destination in absent:
                linked += 1
            elif destination in handoffs and not destination.exists():
                historical += 1
    return dict(facts, requiredDocuments=len(REQUIRED_DOCS), authoredMarkdown=len(authored),
                archivedLinkTargets=linked, archivedHandoffLinks=historical, vendorMarkdownLinks=vendor_links)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", type=Path, help="Check absent vendor skill trees and historical handoff links against a pinned recovery ZIP")
    args = parser.parse_args()
    if args.archive is not None:
        try:
            facts = archive_pack(args.archive)
        except (OSError, ValueError, KeyError, zipfile.BadZipFile):
            print("Archive prompt-pack verification failed.", file=sys.stderr)
            return 1
        print(json.dumps(facts, sort_keys=True))
        return 0
    errors = []
    authored_paths = []
    for relative in REQUIRED_DOCS:
        path = ROOT / relative
        if not path.is_file():
            errors.append(f"Required document missing: {relative}")
        elif not path.read_text().strip():
            errors.append(f"Required document empty: {relative}")
        else:
            authored_paths.append(path)
    try:
        manifest = bootstrap_skills.load_lock()
        directories = {entry["directory"] for entry in manifest["skills"]}
        for name in sorted(bootstrap_skills.PROJECT_SKILLS - directories):
            errors.append(f"Required project skill not locked: {name}")
        for entry in manifest["skills"]:
            if entry["directory"] in bootstrap_skills.PROJECT_SKILLS and entry["source_type"] != "project-authored":
                errors.append(f"Required project skill has non-authored provenance: {entry['directory']}")
            errors.extend(bootstrap_skills.inspect_skill(entry))
            path = bootstrap_skills.SKILLS / entry["directory"] / "SKILL.md"
            if path.is_file():
                errors.extend(bootstrap_skills.check_header(path.read_text(), entry["skill_name"], path.relative_to(ROOT)))
            if entry["source_type"] == "project-authored":
                authored_paths.extend(path.parent.rglob("*.md"))
        bootstrap_skills.check_current_skills()
        directories.update(bootstrap_skills.current_skills())
        authored_paths.extend(bootstrap_skills.SKILLS / name / "SKILL.md" for name in bootstrap_skills.current_skills())
        for path in bootstrap_skills.SKILLS.iterdir():
            if path.is_dir() and not path.name.startswith(".") and path.name not in directories:
                errors.append(f"Unregistered skill directory: {path.name}")
    except (OSError, KeyError, ValueError) as error:
        errors.append(f"Skill lock validation failed: {error}")
    for path in authored_paths:
        errors.extend(check_links(path))
    if errors:
        print("\n".join(errors), file=sys.stderr)
        print(f"FAILED: {len(errors)} pack issue(s).", file=sys.stderr)
        return 1
    print(f"OK: {len(REQUIRED_DOCS)} required documents, {len(authored_paths)} authored Markdown files, "
          f"{len(manifest['skills'])} locked skill trees, frontmatter and local links.")
    print("This validates the prompt pack, not app builds, playback, OS availability, or CarPlay entitlement approval.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
