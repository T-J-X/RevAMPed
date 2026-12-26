#!/usr/bin/env python3
"""Check prompt-pack completeness, authored Markdown links, and vendored skill integrity."""

from __future__ import annotations

from pathlib import Path
import re
import sys
import urllib.parse

sys.dont_write_bytecode = True
import bootstrap_skills

ROOT = Path(__file__).resolve().parents[1]
REQUIRED_DOCS = (
    "README.md", "AGENTS.md", "skills.md",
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


def check_links(path: Path) -> list[str]:
    # Ignore fenced examples so planned future code/file snippets aren't treated as links.
    body = re.sub(r"(?ms)^\s*(`{3,}|~{3,}).*?^\s*\1\s*$",
                  lambda match: "\n" * match.group(0).count("\n"), path.read_text())
    errors = []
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
        resolved = (path.parent / location).resolve()
        if not resolved.exists():
            line = body.count("\n", 0, match.start()) + 1
            errors.append(f"Broken local link: {path.relative_to(ROOT)}:{line} -> {target}")
    return errors


def check_frontmatter(path: Path, expected_name: str) -> list[str]:
    text = path.read_text()
    relative = path.relative_to(ROOT)
    if not text.startswith("---\n"):
        return [f"Missing YAML frontmatter: {relative}"]
    pieces = text.split("---", 2)
    if len(pieces) != 3:
        return [f"Unclosed YAML frontmatter: {relative}"]
    frontmatter = pieces[1]
    errors = []
    for key in ("name", "description"):
        if not re.search(rf"(?m)^{key}:\s*\S", frontmatter):
            errors.append(f"Missing/empty {key}: {relative}")
    if bootstrap_skills.skill_name(path.parent) != expected_name:
        errors.append(f"Skill name differs from lock: {relative}")
    return errors


def main() -> int:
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
                errors.extend(check_frontmatter(path, entry["skill_name"]))
            if entry["source_type"] == "project-authored":
                authored_paths.extend(path.parent.rglob("*.md"))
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
