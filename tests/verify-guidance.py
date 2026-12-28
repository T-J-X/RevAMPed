#!/usr/bin/env python3
"""Offline controls for guidance verification. Never install or run archived code."""
import contextlib
from hashlib import sha256
import io
import json
from pathlib import Path
import stat
import sys
import tempfile
import unittest
from unittest.mock import patch
import warnings
import zipfile

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import bootstrap_skills as skills
import validate_pack as pack

PREFIX = ".agents/skills/"
LOCK = ".agents/skills.lock.json"
VENDOR = PREFIX + "vendor/SKILL.md"
HANDOFF = "docs/polish/handoffs/review.md"


class Guidance(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.multiple(skills, ROOT=self.root, SKILLS=self.root / PREFIX,
                                        LOCK=self.root / LOCK, PROJECT_SKILLS={"project"}))
        self.enterContext(patch.multiple(pack, ROOT=self.root, REQUIRED_DOCS=("AGENTS.md", "TASKS.md")))
        self.archive = self.root / "sample.zip"
        self.tasks = self.root / "TASKS.md"
        self.project = self.root / PREFIX / "project"
        self.project.mkdir(parents=True)
        self.members = {HANDOFF: b"historical reference", "TASKS.md": b"cannot replace local file",
                        PREFIX + "vendor/other.md": b"reference"}
        for name in ("project", "vendor"):
            body = f"---\nname: {name}-name\ndescription: Example\n---\n"
            if name == "vendor":
                body += "[reference](other.md)"
            self.members[PREFIX + name + "/SKILL.md"] = body.encode()
        (self.project / "SKILL.md").write_bytes(self.members[PREFIX + "project/SKILL.md"])
        (self.root / "AGENTS.md").write_text(f"[vendor]({VENDOR})")
        self.tasks.write_text(f"[review]({HANDOFF})")
        self.lock()
        self.bundle()

    def lock(self):
        entries = []
        for name in ("project", "vendor"):
            prefix = PREFIX + name + "/"
            files = {p[len(prefix):]: sha256(b).hexdigest() for p, b in sorted(self.members.items())
                     if p.startswith(prefix)}
            body = "".join(f"{p}\0{d}\n" for p, d in files.items())
            entries.append(dict(directory=name, skill_name=name + "-name", files=files,
                                tree_sha256=sha256(body.encode()).hexdigest(),
                                source_type="project-authored" if name == "project" else "local-installed"))
        self.members[LOCK] = json.dumps(dict(schema_version=1, hash_algorithm="sha256-file-and-path-v1",
                                             skills=entries)).encode()
        skills.LOCK.write_bytes(self.members[LOCK])

    def bundle(self, *, missing=None, duplicate=None, link=None):
        with zipfile.ZipFile(self.archive, "w") as z, warnings.catch_warnings():
            warnings.simplefilter("ignore", UserWarning)
            for path, data in self.members.items():
                if path == missing:
                    continue
                entry = zipfile.ZipInfo(path)
                entry.external_attr = (stat.S_IFLNK if path == link else stat.S_IFREG) << 16
                z.writestr(entry, data)
                if path == duplicate:
                    z.writestr(path, data)
        # Pin only this process's synthetic input to exercise inner validation.
        self.enterContext(patch.object(skills, "ARCHIVE_SHA256", sha256(self.archive.read_bytes()).hexdigest()))

    def reject(self):
        with self.assertRaises(ValueError):
            pack.archive_pack(self.archive)

    def test_read_only(self):
        before = set(self.root.rglob("*"))
        read = zipfile.ZipFile.read

        def checked(archive, key):
            self.assertTrue(key.startswith(".agents/"))
            return read(archive, key)

        with patch.object(zipfile.ZipFile, "read", checked):
            facts = pack.archive_pack(self.archive)
        keys = ("lockedFiles", "localTrees", "archivedOnlyTrees", "archivedOnlyFiles",
                "archivedLinkTargets", "archivedHandoffLinks", "vendorMarkdownLinks")
        self.assertEqual([facts[k] for k in keys], [3, 1, 1, 2, 1, 1, 1])
        self.assertEqual(before, set(self.root.rglob("*")))

    def test_never_restore_or_refresh(self):
        with patch.object(skills, "restore") as restore, patch.object(skills, "refresh_project_lock") as refresh:
            for args in ([], ["--check-project"], ["--refresh-lock"]):
                with patch.object(sys, "argv", ["check", *args, "--archive", str(self.archive)]), \
                        contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                    skills.main()
            restore.assert_not_called()
            refresh.assert_not_called()

    def test_pins(self):
        self.archive.write_bytes(self.archive.read_bytes() + b"changed")
        self.reject()
        self.bundle()
        skills.LOCK.write_bytes(self.members[LOCK] + b" ")
        self.reject()

    def test_exact_members(self):
        for key in (LOCK, VENDOR, HANDOFF):
            for kind in ("missing", "duplicate", "link"):
                with self.subTest(key=key, kind=kind):
                    self.bundle(**{kind: key})
                    self.reject()
        self.members[PREFIX + "vendor/unlocked.md"] = b"extra"
        self.bundle()
        self.reject()

    def test_matching_bytes_tree_and_name(self):
        self.members[VENDOR] += b"changed"
        self.bundle()
        self.reject()
        self.lock()
        lock = json.loads(self.members[LOCK])
        lock["skills"][1]["tree_sha256"] = "0" * 64
        self.members[LOCK] = json.dumps(lock).encode()
        skills.LOCK.write_bytes(self.members[LOCK])
        self.bundle()
        self.reject()
        for data in (b"no header", b"---\nname: other\ndescription: OK\n---\n",
                     b"---\nname: vendor-name\ndescription: |-\n---\n",
                     b"---\nname: vendor-name\ndescription: \n---\n"):
            self.members[VENDOR] = data
            self.lock()
            self.bundle()
            self.reject()

    def test_required_local_source(self):
        self.tasks.write_text("")
        self.reject()
        self.tasks.rename(self.root / "missing.md")
        self.reject()
        self.tasks.write_text("local")
        self.project.rename(self.root / "elsewhere")
        self.reject()
        self.project.symlink_to(self.root / "elsewhere", target_is_directory=True)
        self.reject()

    def test_no_substitution_for_local_edits(self):
        (self.root / VENDOR).parent.mkdir()
        self.reject()
        for name, data in self.members.items():
            if name.startswith(PREFIX + "vendor/"):
                (self.root / name).write_bytes(data)
        self.assertEqual(pack.archive_pack(self.archive)["archivedOnlyTrees"], 0)
        (self.root / VENDOR).write_bytes(b"changed")
        self.reject()
        (self.root / VENDOR).write_bytes(self.members[VENDOR])
        (self.project / "SKILL.md").write_bytes(b"changed")
        self.reject()

    def test_local_links(self):
        (self.root / "alias.md").symlink_to(VENDOR)
        for target in ("alias.md", "missing.md", "../TASKS.md", VENDOR + ".missing", "missing/../AGENTS.md"):
            self.tasks.write_text(f"[invalid]({target})")
            self.reject()
        self.tasks.write_text("local")
        (self.root / VENDOR).parent.symlink_to("project")
        self.reject()

    def test_handoff_scope(self):
        self.members[HANDOFF] = b""
        self.bundle()
        self.reject()
        for name in ("docs/other.md", HANDOFF + ".log", "docs/polish/handoffs/extra/handoff.md"):
            self.members[name] = b"present but outside scope"
            self.bundle()
            self.tasks.write_text(f"[unavailable]({name})")
            self.reject()


if __name__ == "__main__":
    unittest.main()
