"""Assemble an isolated iOS model check from explicitly selected source snapshots."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

CHECKS = Path(__file__).resolve().parent
PACKAGES = ("RevAMPedDomain", "PlexKit", "PlaybackKit", "LibraryStore", "ArtworkKit", "DesignSystem")
HELPERS = (
    "Collection/LocalCollectionModel.swift", "Collection/DeviceCollectionModel.swift",
    "Audio/SystemPlaybackAdapter.swift", "Integrations/IntegrationBridge.swift",
    "Integrations/AppIntents/MusicIntentCatalog.swift", "DesignStudies/DesignStudy.swift",
    "Features/StudyArtwork.swift",
)
HOME = "HomeProfileLockChecks.swift.fixture"
MODEL = "AppModelChecks.swift.fixture"
PLAYLIST = "DownloadedPlaylistModelChecks.swift.fixture"
ARTWORK_HOOK = "DownloadedPlaylistArtworkHook.swift.fixture"
TRIPLE = "arm64-apple-ios27.0-simulator"
HOME_DONE = "PASS: selected actual Client/AppModel fixtures; no real credentials, network, media item or audio admission"
PLAYLIST_DONE = "PASS: selected downloaded-playlist fixture with synthetic originals and no audio admission"
MODEL_DONE = "Eleven actual model checks passed with mock credentials, denied transport, temporary originals and no audio admission"
PAUSE_DONE = "PASS: two explicit native silent-item Pause fixtures; same controller and temporary retained originals"
PAUSE_SKIPPED = "NOT RUN: native silent-item Pause bodies require separate explicit opt-in by the sole native driver"


RESUME_ROWS = [
    "PASS paused denied-session Resume retains queue and position",
    "PASS paused missing-original Resume rejected without new admission",
]
PAUSE_ROWS = [
    "PASS actual silent item Pause bypasses denied new-session preparation",
    "PASS actual leased silent item Pause after registry removal",
]


class Once(argparse.Action):
    """A second case or simulator must never silently replace the first."""

    def __call__(self, parser, namespace, values, option_string=None):
        if getattr(namespace, self.dest) is not None:
            parser.error(f"duplicate {option_string}")
        setattr(namespace, self.dest, values)


def fixture_cases(entry: str) -> list[str]:
    # Keep a single allowlist in each Swift entry point. A stale or unknown
    # selection must never silently run the default checks.
    source = CHECKS / entry
    if source.is_symlink() or not source.is_file():
        raise ValueError("Missing or linked fixture input " + source.name)
    groups = re.findall(r"^\s*(?:static )?let cases = (\[[^\n]+\])\s*$", source.read_text(), re.M)
    if len(groups) != 1:
        raise ValueError("Review the case declaration in " + entry)
    names = json.loads(groups[0])
    if (not isinstance(names, list) or not names
            or not all(isinstance(n, str) and re.fullmatch("[A-Za-z][A-Za-z0-9]*", n) for n in names)
            or len(names) != len(set(names))):
        raise ValueError("Invalid fixture cases in " + entry)
    return names


def home_cases() -> list[str]:
    return fixture_cases(HOME)


def playlist_cases() -> list[str]:
    return fixture_cases(PLAYLIST)


def arguments(argv):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--dependency-snapshot", action=Once, required=True, type=Path, help="Frozen packages/ directory.")
    parser.add_argument("--native-snapshot", action=Once, required=True, type=Path, help="Frozen apps/ios/ or flat helper directory.")
    parser.add_argument("--sdk", action=Once, type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--prepare-only", action="store_true", help="Write and pin the package without invoking an SDK.")
    mode.add_argument("--run", action="store_true", help="Only the assigned native runtime driver may request execution.")
    parser.add_argument("--simulator", action=Once, help="Exact simulator UUID. The driver never boots or selects a device.")
    case = parser.add_mutually_exclusive_group()
    case.add_argument("--home-case", action=Once, choices=home_cases(), help="Build the Home profile entry point for one case.")
    case.add_argument("--downloaded-playlist-case", action=Once, choices=playlist_cases(),
                      help="Build one synthetic downloaded-playlist case in an isolated model copy.")
    case.add_argument("--pause-media-fixture", action="store_true",
                      help="With --run only, authorize the original temporary silent-item Pause checks.")
    args = parser.parse_args(argv)
    if args.run:
        if not args.simulator or not re.fullmatch(r"[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}", args.simulator):
            parser.error("--run requires an exact --simulator UUID")
    elif args.simulator is not None or args.pause_media_fixture:
        parser.error("--simulator and --pause-media-fixture require explicit --run")
    if args.prepare_only and args.sdk is not None:
        parser.error("--sdk is unused with --prepare-only")
    return args


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def package_inputs(dependencies: Path) -> dict[str, str]:
    pins = {}
    for name in PACKAGES:
        folder = dependencies / name
        sources = folder / "Sources"
        if not sources.is_dir() or not (folder / "Package.swift").is_file():
            raise ValueError("Missing frozen package " + name)
        for item in [folder / "Package.swift", *sorted(sources.rglob("*"))]:
            if item.is_symlink() or not item.resolve().is_relative_to(dependencies):
                raise ValueError("External dependency source")
            if item.is_file() and item.suffix in {".swift", ".c", ".h", ".json", ".modulemap"}:
                pins[item.relative_to(dependencies).as_posix()] = digest(item)
    return pins


def prepare(args, work: Path) -> dict:
    dependencies = args.dependency_snapshot.resolve(strict=True)
    native = args.native_snapshot.resolve(strict=True)
    # Composition and shared session inputs travel with this copy of AppModel.
    # The original flat seven-helper snapshot remains a supported input.
    entry = PLAYLIST if args.downloaded_playlist_case else HOME if args.home_case else MODEL
    inputs = [CHECKS.parent / "AppModel.swift", CHECKS.parent / "MusicWindow.swift",
              CHECKS.parents[2] / "shared/PersonalPlaylists.swift"]
    flat = not (native / "Collection").is_dir()
    inputs.extend(native / (Path(name).name if flat else name) for name in HELPERS)
    sources = work / "Sources/AppModelChecks"
    sources.mkdir(parents=True)
    for item in inputs + [CHECKS / entry]:
        if item.is_symlink() or not item.is_file():
            raise ValueError("Missing or linked fixture input " + item.name)
        target = sources / item.name.removesuffix(".fixture")
        shutil.copyfile(item, target)
    artwork = None
    if args.downloaded_playlist_case:
        # Access to the private artwork loader is file-scoped in Swift.
        # Extend only this isolated model copy and pin both inputs as well
        # as the assembled file. Never change the original app source.
        hook = CHECKS / ARTWORK_HOOK
        if hook.is_symlink() or not hook.is_file():
            raise ValueError("Missing or linked playlist artwork hook")
        model = sources / "AppModel.swift"
        addition = hook.read_bytes()
        artwork = {"appModelSHA256": digest(model), "hookSHA256": hashlib.sha256(addition).hexdigest()}
        with model.open("ab") as f:
            f.write(addition)
    local = ", ".join(".package(path: " + json.dumps(str(dependencies / n), ensure_ascii=False) + ")" for n in PACKAGES)
    products = ", ".join(f'.product(name: "{n}", package: "{n}")' for n in PACKAGES)
    (work / "Package.swift").write_text(
        '// swift-tools-version: 6.2\nimport PackageDescription\n'
        'let package = Package(name: "AppModelChecks", platforms: [.iOS("27.0")],\n'
        '    products: [.executable(name: "AppModelChecks", targets: ["AppModelChecks"])],\n'
        f'    dependencies: [{local}],\n'
        f'    targets: [.executableTarget(name: "AppModelChecks", dependencies: [{products}])],\n'
        '    swiftLanguageModes: [.v6])\n')
    manifest = {
        "entry": entry, "homeCase": args.home_case, "pauseRequested": args.pause_media_fixture,
        "playlistCase": args.downloaded_playlist_case, "playlistArtwork": artwork,
        "triple": TRIPLE, "mode": "prepare" if args.prepare_only else "execute" if args.run else "compile",
        "nativeSources": {p.name: digest(p) for p in sorted(sources.glob("*.swift"))},
        "dependencySources": package_inputs(dependencies), "manifestSHA256": digest(work / "Package.swift"),
    }
    (work / "source-manifest.json").write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
    return manifest


def child_environment(args, work: Path | None = None):
    # A previous explicit selection must never opt a different run into media.
    env = {k: v for k, v in os.environ.items()
           if k != "SIMCTL_CHILD_TMPDIR" and not k.startswith(("SIMCTL_CHILD_REVAMPED_", "REVAMPED_"))}
    if args.run:
        env["SIMCTL_CHILD_REVAMPED_APP_MODEL_FIXTURE_EXECUTION"] = "1"
        if args.home_case:
            env["SIMCTL_CHILD_REVAMPED_HOME_LOCK_CASE"] = args.home_case
        if args.downloaded_playlist_case:
            if work is None:
                raise ValueError("Missing isolated playlist workspace")
            root = tempfile.mkdtemp(prefix="playlist-", dir=work.resolve(strict=True))
            env["SIMCTL_CHILD_TMPDIR"] = root
            env["SIMCTL_CHILD_REVAMPED_APP_MODEL_TMP_ROOT"] = root
            env["SIMCTL_CHILD_REVAMPED_DOWNLOADED_PLAYLIST_FIXTURE_EXECUTION"] = "1"
            env["SIMCTL_CHILD_REVAMPED_DOWNLOADED_PLAYLIST_CASE"] = args.downloaded_playlist_case
        if args.pause_media_fixture:
            env["SIMCTL_CHILD_REVAMPED_APP_MODEL_PAUSE_MEDIA_FIXTURE_EXECUTION"] = "1"
    return env


def completed(args, output: str) -> bool:
    if not args.run:
        return False
    rows = [s.strip() for s in output.splitlines() if s.strip()]
    if args.home_case:
        return rows == ["PASS: actual Home profile lock case " + args.home_case, HOME_DONE]
    if args.downloaded_playlist_case:
        return rows == ["PASS: actual downloaded-playlist model case " + args.downloaded_playlist_case, PLAYLIST_DONE]
    ending = [*PAUSE_ROWS, PAUSE_DONE] if args.pause_media_fixture else [PAUSE_SKIPPED]
    return rows == [*RESUME_ROWS, MODEL_DONE, *ending]


def main(argv=None) -> int:
    args = arguments(argv)
    if not args.prepare_only and sys.platform != "darwin":
        raise SystemExit("An Apple SDK host is required. Use --prepare-only for source checks.")
    # Compare the binary and workspace in the same canonical namespace even
    # when macOS supplies TMPDIR via /var instead of /private/var.
    work = Path(tempfile.mkdtemp(prefix="revamped-ios-model-checks-")).resolve(strict=True)
    manifest = prepare(args, work)
    print(f"Fixture inputs/logs retained: {work}", flush=True)
    if args.prepare_only:
        print("Prepared " + manifest["entry"] + ". Native compilation and execution NOT RUN.")
        return 0
    sdk = args.sdk or Path(subprocess.check_output(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"],
                                                   text=True).strip())
    command = ["swift", "build", "--package-path", str(work), "--sdk", str(sdk),
               "--triple", TRIPLE, "--configuration", "debug", "--disable-netrc"]
    with (work / "compile.log").open("w") as log:
        result = subprocess.run([*command, "--jobs", "4"], stdout=log, stderr=subprocess.STDOUT)
    if result.returncode:
        print("FAILED: isolated fixture compile. Inspect compile.log.")
        return result.returncode
    if not args.run:
        print("PASS: isolated fixture compiler. Native execution NOT RUN.")
        return 0
    binary = Path(subprocess.check_output([*command, "--show-bin-path"], text=True).strip()) / "AppModelChecks"
    if (not binary.is_file() or not binary.resolve().is_relative_to(work)
            or digest(work / "Package.swift") != manifest["manifestSHA256"]
            or {p.name: digest(p) for p in (work / "Sources/AppModelChecks").glob("*.swift")} != manifest["nativeSources"]
            or package_inputs(args.dependency_snapshot.resolve()) != manifest["dependencySources"]):
        raise SystemExit("Fixture binary or dependency snapshot changed")
    log_path = work / "execution.log"
    with log_path.open("w") as log:
        result = subprocess.run(["xcrun", "simctl", "spawn", args.simulator, str(binary)],
                                env=child_environment(args, work), stdout=log, stderr=subprocess.STDOUT)
    if result.returncode or not completed(args, log_path.read_text()):
        print("FAILED: the requested model checks did not complete. Inspect execution.log.")
        return result.returncode or 1
    print("PASS: native model checks completed for " + (args.home_case or args.downloaded_playlist_case or MODEL)
          + ". UI not exercised.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
