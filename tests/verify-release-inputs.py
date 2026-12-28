#!/usr/bin/env python3
"""Exercise the release preflight with synthetic inputs and the checked-in import manifest."""
from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path
import posixpath
import runpy
import stat
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
import zipfile


ROOT = Path(__file__).resolve().parents[1]
V = runpy.run_path(str(ROOT / "scripts/verify-release-inputs.py"))
DIGEST = sha256(b"sample").hexdigest()


def archive(name, mode=stat.S_IFREG, comment=b""):
    data = BytesIO()
    with zipfile.ZipFile(data, "w") as z:
        entry = zipfile.ZipInfo(name)
        entry.external_attr = mode << 16
        z.writestr(entry, b"sample")
        z.comment = comment
    return data.getvalue()


class ReleaseChecks(unittest.TestCase):
    def reject(self, reason, function, *args):
        with self.assertRaises(V["Refusal"]) as failure:
            function(*args)
        self.assertEqual(str(failure.exception), reason)

    def test_import(self):
        raw = (ROOT / V["IMPORT_MANIFEST"]).read_bytes()
        baseline = V["load_baseline"](raw)
        self.assertEqual(len(baseline), 464)
        self.assertIn("README.recovered.md", baseline)
        self.assertNotIn("README.md", baseline)
        self.reject("importManifest", V["load_baseline"], raw + b" ")
        self.reject("importManifest", V["load_baseline"], None)
        index = dict(baseline)
        del index["README.recovered.md"]
        index["project.yml"] = DIGEST
        index["README.md"] = DIGEST
        diff = V["difference"](index, baseline)
        self.assertEqual([diff[k]["total"] for k in ("missing", "changed", "added", "unchanged")],
                         [1, 1, 1, 462])

    def test_cloud_source_coverage(self):
        names = ["apps/" + item for item in ("android/Test.java", "ios/Test.swift", "macos/Test.swift",
                                               "shared/Test.swift", "windows/Test.cs")]
        index = dict.fromkeys(names, DIGEST)
        digest = V["cloud_digest"](index)
        self.assertEqual(digest["files"], len(names))
        self.assertEqual(digest["sha256"], V["inventory"](index))
        self.assertEqual(digest, V["cloud_digest"]({**index, "apps/android/README.md": DIGEST}))
        for name in names:
            with self.subTest(name):
                self.assertNotEqual(digest, V["cloud_digest"]({**index, name: "0" * 64}))

    def test_source_only(self):
        for name in (".git/config", ".codex/extra.md", "docs/../extra.md", "docs//extra.md",
                     "docs/nul.md", "docs/extra.flac", "docs/build/report.md", "docs/items.json",
                     "apps/android/evidence/run.md", "apps/windows/evidence/result.md", "docs/session.lock",
                     ".agents/skills/unknown/SKILL.md", "apps/android/Evidence/run.md",
                     "apps/macos/Tests/CloudEvidence/session.md", "apps/windows/obj/Output.cs",
                     "docs/extra.zip", "docs/access.log", "apps/android/keys.jks"):
            with self.subTest(name), self.assertRaises(V["Refusal"]):
                V["Paths"]().add(name, False, 1)
        paths = V["Paths"]()
        paths.add("TASKS.md", False, 1)
        self.reject("root", paths.add, "TASKS.backup.md", False, 1)
        paths.add("docs/File.md", False, 1)
        self.reject("pathCollision", paths.add, "docs/file.md", False, 1)
        self.reject("pathCollision", paths.add, "docs/File.md/a.md", False, 1)
        self.reject("duplicateOrCount", paths.add, "docs/File.md", False, 1)
        self.reject("size", paths.add, "docs/large.md", False, V["MAX_FILE"] + 1)

    def test_archive(self):
        def scan(data):
            return list(V["scan_zip"](data))
        for prefix in ("", "RevAMPed/"):
            self.assertEqual(scan(archive(prefix + "docs/check.md")), [("docs/check.md", b"sample")])
        self.reject("path", scan, archive("docs/../File.md"))
        self.reject("linkOrSpecialFile", scan, archive("docs/File.md", stat.S_IFLNK))
        self.reject("zipEnvelope", scan, archive("docs/File.md", comment=b"extra"))

    def test_links(self):
        with TemporaryDirectory() as temp:
            root = Path(temp)
            sample = root / "README.md"
            sample.write_bytes(b"sample")
            self.assertEqual(list(V["scan_tree"](root)), [("README.md", b"sample")])
            (root / "link.md").symlink_to("README.md")
            self.reject("linkOrSpecialFile", V["safe_open"], root / "link.md")
            (root / "alias.md").hardlink_to(sample)
            self.reject("linkOrSpecialFile", V["safe_open"], sample)

    def test_contents(self):
        review = {k: [] for k in V["REVIEW"]}
        self.reject("binary", V["check_contents"], "docs/sample.md", b"a\0b", review)
        self.reject("encodedPayload", V["check_contents"], "docs/sample.md", b"x" * 2048, review)
        self.reject("sensitiveOrEmbeddedData", V["check_contents"], "docs/sample.md",
                    b"data:" + b"audio/example;base64,", review)
        V["check_contents"]("docs/sample.md", b"https://example.invalid/?" + b"pin=sample", review)
        self.assertEqual(V["reviewed_facts"](review)["urlParameter"][0], 1)

    def test_external_receipts(self):
        # Construct the three synthetic input lists, including a shared artwork file.
        index = dict.fromkeys(("apps/android/src/main/App.java", "apps/android/src/connected/Extra.java",
                               "apps/android/src/offline/Local.java", "apps/windows/Desktop/Sample.cs"), DIGEST)
        rows = {}
        for platform in ("windows", "offline", "connected"):
            rows[platform] = dict.fromkeys(V["expected_inputs"](index, platform), DIGEST)
            index.update(rows[platform])
        self.assertNotIn("apps/android/src/connected/Extra.java", rows["offline"])
        self.assertNotIn("apps/android/src/offline/Local.java", rows["connected"])
        with TemporaryDirectory() as temp:
            root = Path(temp)
            args = SimpleNamespace(windows_inputs=root / "sources.sha256", android_offline=root / "offline.json",
                                   android_connected=root / "connected.json", require_current=True)
            args.windows_inputs.write_text("".join(
                f"{digest}  {posixpath.relpath(path, 'apps/windows')}\n"
                for path, digest in rows["windows"].items()))
            for flavor in ("offline", "connected"):
                (root / (flavor + ".json")).write_text(json.dumps({
                    "scope": "synthetic", "flavor": flavor, "inputs": rows[flavor],
                }))
            report = {}
            check = V["inspect_evidence"]
            check(args, index, report)
            self.assertEqual(sum(row["current"] for row in report["evidenceInputs"].values()), 3)
            for name in ("apps/windows/Tests/New.cs", "apps/android/src/main/New.java",
                         "apps/android/src/testConnected/New.java", "apps/android/src/testOffline/New.java"):
                self.reject("olderEvidence", check, args, {**index, name: DIGEST}, {})
            altered = dict(index)
            altered["apps/android/src/main/App.java"] = "0" * 64
            self.reject("olderEvidence", check, args, altered, {})
            del altered["apps/android/src/main/App.java"]
            self.reject("olderEvidence", check, args, altered, {})
            args.android_connected = args.android_offline
            self.reject("evidenceScope", check, args, index, {})
            args.android_connected = None
            self.reject("missingEvidence", check, args, index, {})
            args.require_current = False
            check(args, index, {})
            self.reject("olderEvidence", check, args, altered, {})

    def test_invalid_rows(self):
        row = DIGEST.encode() + b"  "
        self.reject("evidenceFormat", V["windows_inputs"], (row + b"A.cs\n") * 2)
        self.reject("evidenceFormat", V["windows_inputs"], row + b"./A.cs\n")
        self.reject("evidenceFormat", V["windows_inputs"], row + b"../../../A.cs\n")
        self.reject("duplicateField", V["unique_object"], [("x", 1), ("x", 2)])
        self.reject("evidenceFormat", V["input_counts"], {}, {"A.cs": 0}, "windows")


if __name__ == "__main__":
    unittest.main()
