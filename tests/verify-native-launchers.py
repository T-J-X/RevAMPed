#!/usr/bin/env python3
"""Verify the Apple launcher arguments without an SDK, an app or a device."""
import io
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
IOS, MAC, RUN = "build-ios.sh", "build_macos.sh", "run_macos.sh"
DEVICE = "00000000-0000-4000-a000-000000000001"
TARGET = "-only-testing:RevAMPedUITests"
CLASS = TARGET + "/NavigationTests"
METHOD = CLASS + "/testUnauthenticatedDestinationsRemainReachable"


class Launchers(unittest.TestCase):
    def test_mac_portable_runner_requires_actor_isolated_and_parameterized_names(self):
        coverage = runpy.run_path(str(ROOT / "apps/macos/Tests/verify-cloud.py"))["portable_coverage"]
        fixture = ["@MainActor @Test func menu() throws {}\n@Test func plain() {}",
                   "@Test(arguments: [true, false])\n    func order(end: Bool) {}"]
        good = ("✔ Test menu() passed after 0.1 seconds.\n"
                "✔ Test order(end:) with 2 test cases passed after 0.1 seconds.\n"
                "✔ Test plain() passed after 0.1 seconds.\n"
                "✔ Test run with 3 tests in 2 suites passed after 0.3 seconds.\n")
        self.assertEqual(coverage(fixture, good), (3, [3, 2], True))
        for bad in (good.replace("menu()", "plain()"), good.replace("menu()", "other()"),
                    good.replace("3 tests", "2 tests"), good.replace("2 suites", "1 suite"),
                    good.split("\n", 1)[1], good + good):
            self.assertFalse(coverage(fixture, bad)[2])
        self.assertFalse(coverage(fixture + ["@Test @Unreviewed func omitted() {}"], good)[2])

    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="launcher checks ")
        self.addCleanup(temp.cleanup)
        root = Path(temp.name).resolve()
        self.repo = root / "synthetic checkout"
        scripts = self.repo / "scripts"
        scripts.mkdir(parents=True)
        for script in (IOS, MAC, RUN):
            shutil.copy2(ROOT / "scripts" / script, scripts / script)
        self.cwd = root / "unrelated folder"
        self.parent = root / "private output ($choice) 'studies'"
        self.tmp = root / "temporary files"
        tools = root / "inert tools"
        for path in (self.cwd, self.parent, self.tmp, tools):
            path.mkdir()
        # There is no system fallback in PATH, even on a native host.
        for name in ("dirname", "mktemp"):
            (tools / name).symlink_to(shutil.which(name))
        for name in ("xcodebuild", "open"):
            spy = tools / name
            spy.write_text('#!/bin/sh\nprintf "%s\\0" "${0##*/}" "$@" >> "$CAPTURE"\nexit "$SPY_EXIT"\n')
            spy.chmod(0o700)
        self.capture = root / "arguments"
        self.env = dict(PATH=str(tools), HOME=str(root), TMPDIR=str(self.tmp),
                        CAPTURE=str(self.capture), SPY_EXIT="0")

    def invoke(self, script, *args, status=0, prefix=(), **variables):
        self.capture.unlink(missing_ok=True)
        result = subprocess.run([*prefix, self.repo / "scripts" / script, *args], cwd=self.cwd,
                                env=self.env | variables, text=True, capture_output=True, timeout=10)
        self.assertEqual(result.returncode, status, result.stderr)
        if not self.capture.exists():
            self.assertNotEqual(status, 0)
            self.assertTrue(result.stderr.strip())
            return [], result.stderr
        data = self.capture.read_bytes().split(b"\0")
        self.assertEqual(data.pop(), b"")
        return [item.decode() for item in data], result.stderr

    def refuse(self, script, *args, status=2, **variables):
        argv, message = self.invoke(script, *args, status=status, **variables)
        self.assertEqual(argv, [])
        return message

    def derived(self, argv, parent):
        output = Path(argv[argv.index("-derivedDataPath") + 1])
        self.assertEqual(output.parent, parent)
        self.assertTrue(output.is_dir())
        self.assertEqual(output.stat().st_mode & 0o077, 0)
        return output

    def app(self, derived, configuration="Provisional27"):
        app = derived / "Build" / "Products" / configuration / "RevAMPed.app"
        binary = app / "Contents/MacOS/RevAMPed"
        binary.parent.mkdir(parents=True)
        binary.touch(mode=0o700)
        return app

    def test_explicit_simulator(self):
        self.assertIn("REVAMPED_SIMULATOR_ID", self.refuse(IOS, "test"))
        for invalid in ["", "iPhone", DEVICE[:-1], DEVICE + "\n", DEVICE + ",OS=latest", "x" + DEVICE[1:]]:
            self.assertIn("REVAMPED_SIMULATOR_ID", self.refuse(IOS, "build", REVAMPED_SIMULATOR_ID=invalid))
        self.assertFalse(list(self.tmp.iterdir()))

    def test_phone_and_tablet_arguments(self):
        for args in [(), ("build",), ("test",), ("test", TARGET), ("test", CLASS), ("test", METHOD)]:
            argv, message = self.invoke(IOS, *args, REVAMPED_SIMULATOR_ID=DEVICE,
                                        REVAMPED_DERIVED_DATA_ROOT=str(self.parent))
            dest = self.derived(argv, self.parent)
            self.assertIn(str(dest), message)
            action = args[0] if args else "build"
            result = ["-resultBundlePath", str(dest / "Test.xcresult")] if action == "test" else []
            self.assertEqual(argv, ["xcodebuild", "-project", str(self.repo / "RevAMPed.xcodeproj"),
                "-scheme", "RevAMPed-Provisional27", "-configuration", "Provisional27",
                "-destination", "platform=iOS Simulator,id=" + DEVICE, "-derivedDataPath", str(dest),
                "CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-", *result, *args[1:], action])

    def test_mac_build_and_open(self):
        for args in [(), ("Provisional27",), ("Release27_2",)]:
            argv, message = self.invoke(MAC, *args, REVAMPED_DERIVED_DATA_ROOT=str(self.parent))
            dest = self.derived(argv, self.parent)
            config = args[0] if args else "Provisional27"
            # Never execute arbitrary diagnostic text. Require just the quoted
            # assignment for this known private child before trying a fresh shell.
            expected = subprocess.check_output(
                ["/bin/bash", "-c", r'printf "export REVAMPED_MAC_DERIVED_DATA=%q\n" "$1"', "quote", str(dest)],
                cwd=self.cwd, env=self.env, text=True)
            self.assertEqual(message, expected)
            self.assertEqual(argv, ["xcodebuild", "-project", str(self.repo / "apps/macos/RevAMPed.xcodeproj"),
                "-scheme", "RevAMPedMac", "-configuration", config, "-destination", "platform=macOS,arch=arm64",
                "-derivedDataPath", str(dest), "build"])
            app = self.app(dest, config)
            shell = ("/bin/bash", "--noprofile", "--norc", "-c", message + 'exec "$@"', "launch")
            argv, _ = self.invoke(RUN, *args, prefix=shell)
            self.assertEqual(argv, ["open", str(app)])

    def test_no_passthrough(self):
        self.env.update(REVAMPED_SIMULATOR_ID=DEVICE, REVAMPED_MAC_DERIVED_DATA=str(self.parent))
        self.app(self.parent)
        for bad in ("", "archive", "install", "deploy", "publish", "-exportArchive",
                    "-allowProvisioningUpdates", "CODE_SIGN_IDENTITY=other", "-destination", "-xcconfig"):
            for script, valid in [(IOS, "test"), (MAC, "Provisional27"), (RUN, "Provisional27")]:
                self.refuse(script, bad)
                self.refuse(script, valid, bad)
        for args in [("build", METHOD), ("test", METHOD, TARGET), ("test", METHOD + " install"),
                     ("test", TARGET + "/Other"), ("test", "-only-testing:other")]:
            self.refuse(IOS, *args)
        self.assertFalse(list(self.tmp.iterdir()))

    def test_external_directory(self):
        self.env["REVAMPED_SIMULATOR_ID"] = DEVICE
        alias = self.cwd / "alias"
        alias.symlink_to(self.repo, target_is_directory=True)
        for script in (MAC, IOS):
            for invalid in (self.repo, self.repo / "scripts", alias, alias / "scripts", self.cwd / "absent",
                            self.repo / "scripts" / script, "..", "/" + str(self.repo), "/" + str(self.repo / "scripts")):
                with self.subTest(script=script, invalid=invalid):
                    self.refuse(script, REVAMPED_DERIVED_DATA_ROOT=str(invalid))
            for fallback in (str(alias), "/" + str(self.repo / "scripts")):
                with self.subTest(script=script, fallback=fallback):
                    self.refuse(script, TMPDIR=fallback)
        self.assertEqual(list(self.repo.iterdir()), [self.repo / "scripts"])

    def test_mac_does_not_guess(self):
        old = self.repo / ".build/macos"
        old_app = self.app(old)
        self.assertIn("REVAMPED_MAC_DERIVED_DATA", self.refuse(RUN))
        self.refuse(RUN, REVAMPED_MAC_DERIVED_DATA=".")
        self.refuse(RUN, REVAMPED_MAC_DERIVED_DATA=str(self.parent), status=1)
        self.assertIn("Release27_2", self.refuse(RUN, "Release27_2", REVAMPED_MAC_DERIVED_DATA=str(old), status=1))
        self.assertEqual(self.invoke(RUN, REVAMPED_MAC_DERIVED_DATA=str(old))[0], ["open", str(old_app)])
        (self.parent / "Build").symlink_to(old / "Build", target_is_directory=True)
        self.refuse(RUN, REVAMPED_MAC_DERIVED_DATA=str(self.parent), status=1)
        (old_app / "Contents/MacOS/RevAMPed").chmod(0o600)
        self.refuse(RUN, REVAMPED_MAC_DERIVED_DATA=str(old), status=1)

    def test_unique_outputs_and_failure_status(self):
        self.env.update(REVAMPED_SIMULATOR_ID=DEVICE, SPY_EXIT="65")
        outputs = [self.derived(self.invoke(script, status=65)[0], self.tmp)
                   for script in (IOS, IOS, MAC, MAC)]
        self.assertEqual(len(set(outputs)), len(outputs))
        app = self.app(outputs[-1])
        self.assertEqual(self.invoke(RUN, REVAMPED_MAC_DERIVED_DATA=str(outputs[-1]), status=65)[0],
                         ["open", str(app)])


if __name__ == "__main__":
    log = io.StringIO()
    run = unittest.TextTestRunner(stream=log).run(unittest.defaultTestLoader.loadTestsFromTestCase(Launchers))
    if not run.wasSuccessful() or run.skipped or run.testsRun != 8:
        raise SystemExit(log.getvalue())
    print("PASS native launchers 8 checks")
