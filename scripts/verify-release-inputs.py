#!/usr/bin/env python3
"""Read-only RevAMPed source preflight. Produce one redacted JSON receipt.

Use a trusted copy on a frozen, private export without .git, build products,
credentials or generated evidence. The pinned import manifest must be present.
A plain source ZIP is also accepted without extraction. The verifier never
runs the input, contacts a service, writes files or prints input paths.
External receipts compare source identity only. Read test outcomes separately.
"""
from __future__ import annotations

import argparse
from collections import Counter
from datetime import datetime, timezone
from hashlib import sha256
import json
import os
from pathlib import Path, PurePosixPath
import posixpath
import re
import stat
import struct
from urllib.parse import unquote
import zipfile


# Canonical SHA-256 over sorted path/NUL/raw-SHA256 rows, independent of JSON
# formatting and ZIP order. Pins are for this private recovery, not user data.
IMPORT_PARENT = "a759ed2b3982769c7c564c2ddea07e8eef76a6b0"
IMPORT_MANIFEST = "docs/import/source-manifest.json"
MANIFEST_SHA = "828b5054dd6e1802bc6fb4af2e74efd4fc0ba5eb16efaac6c6c76b6bb25e36f2"
IMPORT_INVENTORY = "e716f4d1dfa458054031d253e8378ed41ebd4a80217c0a9459cdd6df93ea9803"
ART = "a0dfb99ee8cbdfcf643283c14cc52d09578a87a81249079d9d8f1782382034fd"
HISTORY = "43c562f6de57446e5d79c4ad98397ba6197fa9a2ae18d327423e64d66c9df409"
PRESERVE = (".agents/", "research/")
ART_SUFFIXES = {".png", ".icns", ".svg"}
TRANSPORT_PATCH = "tests/NativeCodecs/ffmpeg-7.1.6-transport.patch"
TRANSPORT_SHA256 = "aa5e06c7ca240306aef1e6ed24c7bbeb039a7f6f5e4f0c7b289ebb4805d45ce2"
MAX_ENTRIES, MAX_FILE, MAX_TOTAL = 8000, 16 << 20, 160 << 20
HEX = re.compile(r"[0-9a-f]{64}")
CODEC_SKILLS = {
    ".agents/skills/revamped-codec-qualification/SKILL.md",
    ".agents/skills/revamped-ffmpeg-transport/SKILL.md",
    ".agents/skills/revamped-spatial-audio/SKILL.md",
}
CODEC_GUIDES_SHA256 = "271a0227ff2aba605a645febe56d2a9d4647045997213c8c37d685010a3d93c4"
EXPERIENCE_SKILLS = {
    ".agents/skills/revamped-library-intelligence/SKILL.md",
    ".agents/skills/revamped-playback-motion/SKILL.md",
    ".agents/skills/revamped-prism-materials/SKILL.md",
}
EXPERIENCE_GUIDES_SHA256 = "21d7fbcfd7c65d7a2a3a5b1c3cf5bc3c22bbd3ef0a0e5534af82527b626385ed"
CURRENT_SKILLS = CODEC_SKILLS | EXPERIENCE_SKILLS
PROJECT_SKILLS = CURRENT_SKILLS | set("""
    .agents/skills.lock.json
    .agents/skills/revamped-audio-fidelity/SKILL.md
    .agents/skills/revamped-native-typography/SKILL.md
    .agents/skills/revamped-native-typography/references/native-recipes.md
    .agents/skills/revamped-native-typography/references/sources-and-font-options.md
    .agents/skills/revamped-player-experience/SKILL.md
    .agents/skills/revamped-playlist-sync/SKILL.md
    .agents/skills/revamped-plex-integration/SKILL.md
""".split())
ROOTS = set(".agents apps contracts docs packages prompts research scripts tests RevAMPed.xcodeproj".split())
TOP = set(".gitignore AGENTS.md TASKS.md Package.resolved Package.swift README.md README.recovered.md project.yml skills.md".split())
EXTENSIONS = set("""
    .c .cs .csproj .entitlements .fixture .h .icns .java .json .kts .lock
    .manifest .md .pbxproj .plist .png .props .ps1 .py .resolved .sh
    .strings .svg .swift .toml .txt .xaml .xcscheme .xcworkspacedata .xml .yaml .yml
""".split())
EXCLUDED = set("""
    __macosx __pycache__ bin obj build cache caches deriveddata dist logs node_modules
    out target xcuserdata tmp captures recordings media photos backups private secrets
    credentials keychains certificates profiles screenshots personal databases downloads-cache
""".split())
UNSAFE_NAME = re.compile(
    r"(?:con|prn|aux|nul|com[0-9]|lpt[0-9]|id_rsa|id_ed25519|secrets?|tokens?|"
    r"account|credentials?|api[-_]?key|private[-_]?key|passwords?|keychain|"
    r"listening[-_]?history|library-v[0-9]+|recently[-_]?played)(?:\..*)?", re.I)
CODE_FILENAMES = {"packages/PlexKit/Sources/PlexKit/Credentials.swift",
                  "apps/android/src/main/java/dev/revamped/ListeningHistory.java",
                  "apps/windows/Listening/ListeningHistory.cs"}
CODE = {".swift", ".c", ".h", ".java", ".cs", ".py", ".kts", ".xaml", ".sh", ".fixture", ".ps1"}


class Refusal(Exception):
    """Only fixed, non-sensitive reason codes may be passed to this type."""


def require(accepted, code):
    if not accepted:
        raise Refusal(code)


def inventory(index):
    digest = sha256()
    for path, value in sorted(index.items()):
        digest.update(path.encode() + b"\0" + bytes.fromhex(value))
    return digest.hexdigest()


def validate_codec_guides(index, original):
    additions = {p: d for p, d in index.items() if p in CODEC_SKILLS}
    require(not additions if original else inventory(additions) == CODEC_GUIDES_SHA256, "codecGuidance")


def validate_experience_guides(index, original):
    additions = {p: d for p, d in index.items() if p in EXPERIENCE_SKILLS}
    require(not additions if original else inventory(additions) == EXPERIENCE_GUIDES_SHA256, "experienceGuidance")


def category(path):
    suffix = PurePosixPath(path).suffix
    if suffix in ART_SUFFIXES:
        return "art"
    if suffix in CODE or path == TRANSPORT_PATCH:
        return "code"
    if suffix in {".md", ".txt"} and not path.endswith("CMakeLists.txt"):
        return "documents"
    return "configurationAndEvidence"


class Paths:
    def __init__(self):
        self.explicit = set()
        self.seen = {}
        self.total = 0

    def add(self, name, directory, size):
        require(0 < len(name) <= 240 and name.isascii(), "path")
        parts = name.split("/")
        require(len(parts) <= 24 and (parts[0] in ROOTS or (len(parts) == 1 and name in TOP)), "root")
        if len(parts) >= 2 and parts[0] == "apps":
            require(parts[1] in {"ios", "macos", "shared", "windows", "android"}, "root")
        if parts[0] == ".agents":
            require(any(p.startswith(name + "/") for p in PROJECT_SKILLS) if directory else name in PROJECT_SKILLS,
                    "unknownSkill")
        require(not (name.lower() + "/").startswith(("docs/polish/handoffs/", "apps/android/evidence/",
                                                     "apps/windows/evidence/", "apps/macos/tests/cloudevidence/")),
                "generatedEvidence")
        require(name not in self.explicit and len(self.explicit) < MAX_ENTRIES, "duplicateOrCount")
        self.explicit.add(name)
        for i, part in enumerate(parts):
            is_dir = i < len(parts) - 1 or directory
            path = "/".join(parts[:i + 1])
            require(re.fullmatch(r"[a-zA-Z0-9._@+-]+", part) and not part.endswith(".")
                    and (not part.startswith(".") or path in {".agents", ".gitignore",
                                                             "apps/android/.gitignore", "apps/windows/.gitignore"}), "path")
            require(part.lower() not in EXCLUDED and not part.lower().endswith((".xcarchive", ".xcresult"))
                    and (not UNSAFE_NAME.fullmatch(part) or path in CODE_FILENAMES),
                    "excludedName")
            require(self.seen.setdefault(path.lower(), (path, is_dir)) == (path, is_dir), "pathCollision")
        if directory:
            require(name not in TOP and size == 0, "directory")
            return
        require(len(parts) > 1 or name in TOP, "root")
        require(0 <= size <= MAX_FILE and self.total + size <= MAX_TOTAL, "size")
        self.total += size
        suffix = PurePosixPath(name).suffix
        special = parts[-1] == ".gitignore"
        require(special or suffix in EXTENSIONS or name == TRANSPORT_PATCH, "nonSourceType")
        if suffix == ".lock":
            require(name == "apps/android/tools/cloud.lock", "lockArtifact")
        if suffix == ".txt":
            require(name.startswith(("research/", ".agents/")) or parts[-1] == "CMakeLists.txt", "textArtifact")
        if suffix == ".fixture":
            require(name.endswith(".swift.fixture"), "fixture")
        if suffix == ".json":
            require(name == IMPORT_MANIFEST or name.startswith(PRESERVE) or re.fullmatch(
                r"contracts/[a-z-]+-v[0-9]+\.json|"
                r"packages/PlaybackKit/Research/(?:Transitions|Meter)/[A-Z_]+\.json|"
                r"apps/windows/\w+/packages\.lock\.json|.+\.xcassets/(?:[^/]+/)?Contents\.json",
                name), "jsonArtifact")


def safe_open(name, base=None, limit=MAX_FILE):
    before = os.stat(name, dir_fd=base, follow_symlinks=False)
    require(stat.S_ISREG(before.st_mode) and before.st_nlink == 1 and before.st_size <= limit
            and not before.st_mode & (stat.S_ISUID | stat.S_ISGID), "linkOrSpecialFile")
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
    with os.fdopen(os.open(name, flags, dir_fd=base), "rb") as src:
        current = os.fstat(src.fileno())
        require(os.path.samestat(current, before) and stat.S_ISREG(current.st_mode), "changedInput")
        data = src.read(limit + 1)
        final = os.fstat(src.fileno())
        require(len(data) == before.st_size == final.st_size and before.st_ctime_ns == final.st_ctime_ns,
                "changedInput")
        return data


def scan_tree(root):
    paths = Paths()
    def on_error(_):
        raise Refusal("unreadable")
    for folder, dirs, files, fd in os.fwalk(root, onerror=on_error, follow_symlinks=False):
        prefix = Path(folder).relative_to(root)
        for name in sorted(dirs):
            require(stat.S_ISDIR(os.stat(name, dir_fd=fd, follow_symlinks=False).st_mode), "linkOrSpecialFile")
            paths.add((prefix / name).as_posix(), True, 0)
        for name in sorted(files):
            rel = (prefix / name).as_posix()
            paths.add(rel, False, os.stat(name, dir_fd=fd, follow_symlinks=False).st_size)
            yield rel, safe_open(name, fd)


def scan_zip(data):
    # Require plain, contiguous ZIP records. There is no reason to ship extra
    # fields, comments, encrypted entries, sidecars or a self-extracting stub.
    from io import BytesIO
    require(len(data) >= 22, "zip")
    end, disk, start, here, count, size, offset, comment = struct.unpack("<4s4H2IH", data[-22:])
    require(end == b"PK\x05\x06" and disk == start == comment == 0 and here == count
            and 0 < count <= MAX_ENTRIES and offset + size == len(data) - 22, "zipEnvelope")
    paths = Paths()
    with zipfile.ZipFile(BytesIO(data)) as archive:
        entries = sorted(archive.infolist(), key=lambda x: x.header_offset)
        require(len(entries) == count, "zipCount")
        wrapper = "RevAMPed/" if all(i.filename.startswith("RevAMPed/") for i in entries) else ""
        cursor = 0
        for entry in entries:
            mode = entry.external_attr >> 16
            is_dir = entry.is_dir()
            require(stat.S_IFMT(mode) in {0, stat.S_IFDIR if is_dir else stat.S_IFREG}
                    and not mode & (stat.S_ISUID | stat.S_ISGID) and not entry.external_attr & 0x400, "linkOrSpecialFile")
            require(entry.filename == entry.orig_filename and entry.filename.isascii() and not entry.extra
                    and not entry.comment and entry.flag_bits in (0, 0x800)
                    and entry.compress_type in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED), "zipMetadata")
            require(entry.header_offset == cursor, "zipLayout")
            header = struct.unpack_from("<4s5H3I2H", data, cursor)
            require(header[0] == b"PK\x03\x04" and header[2:4] == (entry.flag_bits, entry.compress_type)
                    and header[6:] == (entry.CRC, entry.compress_size, entry.file_size, len(entry.filename), 0),
                    "zipHeader")
            cursor += 30 + len(entry.filename) + entry.compress_size
            require(cursor <= offset, "zipLayout")
            if wrapper and entry.filename == wrapper:
                require(entry is entries[0] and entry.file_size == 0 and not archive.read(entry), "zipRoot")
                continue
            rel = entry.filename[len(wrapper):].removesuffix("/")
            paths.add(rel, is_dir, entry.file_size)
            raw = archive.read(entry)
            require(len(raw) == entry.file_size, "zipSize")
            if not is_dir:
                yield rel, raw
        require(cursor == offset, "zipLayout")


# This corpus deliberately exercises invalid URLs, PINs and redaction with
# synthetic inputs. Pin exact occurrences in their files instead of ignoring
# whole test trees. Changes require classification outside this tool.
REVIEWED = {
    "urlUserInfo": (9, "fed68b6dbb9287e72c84fc045a0e9288a27e38db5f0e4bf1d72329d7dda4cdac"),
    "urlParameter": (20, "69fb8efa950ff48cfdb0809549116ec31caf3256dc9a782ecd05885060b36550"),
    "testLiteral": (65, "c58d2c8d195f6245dd6fe1a1bda7d4c9ded3827d4f1065bd638395c60b7b308a"),
    "machinePath": (81, "6c5af56a9139e5082a27e721c95e3a9be54de987fbe84bcd0b498bc60a820ecf"),
    "localAddress": (0, sha256(b"").hexdigest()),
}
REVIEW = {
    "urlUserInfo": re.compile(r"(?i)\b[a-z][a-z0-9+.-]{0,30}://[^\s/\\?#@<>{}\"']{1,256}@[^\s/\\?#@<>{}\"']{0,256}"),
    "urlParameter": re.compile(
        r"(?i)[?&#;](?:amp;)?(?:x-plex-token|(?:access|auth|id|refresh)[_-]?token|api[_-]?key|key|"
        r"token|devicejwt|auth|password|secret|pin|sig|signature|x-amz-(?:signature|credential)|"
        r"x-goog-signature|code|client_secret)\s*=\s*[^\s<>\\&\"'#)\]]{1,512}"),
    "testLiteral": re.compile(
        r"(?i)\b(?:aws_access_key_id|aws_secret_access_key|x[-_]plex[-_]token|(?:access|auth|id|refresh)[_-]?token|"
        r"api[_-]?key|devicejwt|token|password|secret|pin|private[_-]?key|client[_-]?secret)"
        r"\b['\"]?\s*[:=]\s*[\"'][a-z0-9!@._+~=/:-]{1,1024}[\"']"),
    "machinePath": re.compile(r"(?:/(?:Users|home(?!/users/))/|[Cc]:\\{1,2}Users\\{1,2})[^/\\\s\"']{1,256}[/\\]"),
    "localAddress": re.compile(r"(?i)https?://(?:(?:10\.|192\.168\.|172\.(?:1[6-9]|2[0-9]|3[0-1])\.)[0-9.]+|"
                               r"[a-z0-9.-]+\.plex\.direct)(?::\d+)?"),
}
# High-confidence markers are never permitted, even in synthetic test paths.
FORBIDDEN = re.compile(
    r"(?im:^[ \t]*(?:export[ \t]+)?(?:access_token|refresh_token|api_key|aws_secret_access_key|"
    r"client_secret|plex_token|x[-_]plex[-_]token|password)[ \t]*[:=][ \t]*[a-z0-9._+~/-]{5,})|"
    r"-----BEGIN (?:RSA |EC |OPENSSH |PGP |DSA |ENCRYPTED )?PRIVATE KEY|"
    r"\b(?:gh[pousr]_[A-Za-z0-9_]{25,}|github_pat_[A-Za-z0-9_]{20,}|(?:AKIA|ASIA)[0-9A-Z]{16}|"
    r"sk-(?:proj-)?[a-zA-Z0-9_-]{22,}|xox[abprs]-[a-zA-Z0-9_-]{16,}|AIza[0-9A-Za-z_-]{35})|"
    r"\beyJ[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{12,}|"
    r"(?i:\b(?:authorization|proxy-authorization)[\s\"']*[:=][\s\"']*(?:bearer|basic)\s+[a-z0-9._+~/-]{5,}|"
    r"\bbearer\s+[a-z0-9._+~/-]{14,}|data:(?:image|audio|application|video)/[a-z0-9.+-]+;base64,)")
BINARY = (b"PK\x03\x04", b"\x7fELF", b"SQLite format 3", b"RIFF", b"fLaC", b"OggS", b"ID3", b"MZ", b"%PDF")


def check_contents(path, raw, review):
    if path == TRANSPORT_PATCH:
        require(sha256(raw).hexdigest() == TRANSPORT_SHA256, "unreviewedTransportPatch")
    if path.endswith((".png", ".icns")):
        return  # Byte-for-byte art inventory pin is checked at the end.
    require(not raw.startswith(BINARY) and b"\0" not in raw, "binary")
    text = raw.decode("utf-8")
    if "%" in text:
        text = unquote(unquote(text))
    if r"\/" in text:
        text = text.replace(r"\/", "/")
    require(not FORBIDDEN.search(text), "sensitiveOrEmbeddedData")
    if any(len(line) >= 2048 for line in text.splitlines()):
        require(not re.search(r"(?<![A-Za-z0-9+/])[A-Za-z0-9+/]{2048}", text), "encodedPayload")
    for key, pattern in REVIEW.items():
        if key == "urlUserInfo" and "@" not in text:
            continue
        if key == "urlParameter" and "=" not in text:
            continue
        if key == "localAddress" and "://" not in text:
            continue
        if key == "machinePath" and not any(p in text for p in ("/Users/", "/home/", "Users\\")):
            continue
        for match in pattern.finditer(text):
            require(len(review[key]) < 4096, "unexpectedMatches")
            review[key].append(sha256((path + "\0" + match.group(0)).encode()).digest())


def reviewed_facts(review):
    return {key: (len(matches), sha256(b"".join(sorted(matches))).hexdigest())
            for key, matches in review.items()}


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, "duplicateField")
        result[key] = value
    return result


def read_receipt(path):
    require(path.suffix.lower() == ".json", "receiptFormat")
    data = json.loads(safe_open(path, limit=1 << 20), object_pairs_hook=unique_object)
    require(isinstance(data, dict), "receiptFormat")
    return data


def load_baseline(raw):
    # The owner's signed import maps README.md to README.recovered.md.
    # Never open a path read from a manifest or external receipt.
    require(raw is not None and sha256(raw).hexdigest() == MANIFEST_SHA, "importManifest")
    source = json.loads(raw, object_pairs_hook=unique_object)
    index = {row["target"]: row["sha256"] for row in source["source_files"]}
    require(source["source_count"] == len(source["source_files"]) == len(index) == 464
            and all(HEX.fullmatch(digest) for digest in index.values()), "importManifest")
    return index


def difference(index, baseline):
    def counts(paths):
        return {"total": len(paths), **dict(sorted(Counter(map(category, paths)).items()))}
    intersection = index.keys() & baseline.keys()
    changed = {path for path in intersection if index[path] != baseline[path]}
    return {"missing": counts(baseline.keys() - index.keys()), "added": counts(index.keys() - baseline.keys()),
            "changed": counts(changed), "unchanged": counts(intersection - changed)}


# These landmarks are a source-presence check. Compiler and project membership
# checks belong to the native build and the corresponding portable verifiers.
LANDMARKS = {
    "Apple": """RevAMPed.xcodeproj/project.pbxproj
        RevAMPed.xcodeproj/xcshareddata/xcschemes/RevAMPed-Release27_2.xcscheme
        apps/ios/Composition/RevAMPedApp.swift apps/ios/Composition/AppModel.swift
        apps/ios/Composition/MusicWindow.swift apps/shared/PersonalPlaylists.swift
        apps/ios/Composition/Tests/run-app-model-checks.sh apps/ios/Composition/Tests/model_driver.py
        apps/ios/Composition/Tests/AppModelChecks.swift.fixture apps/ios/Composition/Tests/HomeProfileLockChecks.swift.fixture
        apps/ios/Composition/Tests/DownloadedPlaylistModelChecks.swift.fixture
        apps/ios/Composition/Tests/DownloadedPlaylistArtworkHook.swift.fixture
        apps/ios/Features/DownloadedPlaylistViews.swift apps/ios/Features/PlaylistViews.swift
        apps/ios/Features/MusicComponents.swift
        apps/macos/Sources/Views/MacDownloadedPlaylistViews.swift apps/macos/Sources/Views/MacDevicePlaylistViews.swift
        apps/macos/Sources/App/MacDeviceCollectionModel.swift apps/macos/Sources/App/MacPlaybackPresentation.swift
        apps/macos/Tests/PersonalIntegration/HostScenarios.swift.fixture
        apps/macos/Tests/Portable/MacPrivateListeningTests.swift apps/macos/Tests/verify-cloud.py
        apps/ios/Features/ConnectionViews.swift apps/ios/Features/ListeningViews.swift apps/ios/Features/LibraryViews.swift
        apps/ios/Downloads/DownloadController.swift apps/ios/Tests/NavigationTests.swift
        apps/ios/Integrations/CarPlay/CarPlaySceneDelegate.swift apps/ios/Integrations/IntegrationBridge.swift
        apps/macos/RevAMPed.xcodeproj/project.pbxproj apps/macos/Sources/App/RevAMPedMacApp.swift
        apps/macos/Sources/App/MacAppModel.swift apps/macos/Tests/PersonalIntegration/replay_controls.py
        apps/macos/Tests/PersonalIntegration/OriginalOpen.swift.fixture
        apps/macos/Tests/PersonalIntegration/DeviceQueue.swift.fixture
        apps/macos/Tests/PersonalIntegration/DownloadedSongs.swift.fixture
        apps/macos/Tests/PersonalIntegration/SavedPlaylistChecks.swift.fixture
        apps/macos/RevAMPed.xcodeproj/xcshareddata/xcschemes/RevAMPedMac.xcscheme""",
    "shared": """Package.swift Package.resolved packages/RevAMPedDomain/Package.swift
        packages/LibraryStore/Package.swift packages/PlaybackKit/Package.swift
        packages/LibraryStore/Sources/LibraryStore/LibraryStore.swift packages/LibraryStore/Sources/LibraryStore/StorageModels.swift
        packages/LibraryStore/Sources/LibraryStore/DownloadsSnapshot.swift
        packages/LibraryStore/Sources/LibraryStore/ReceiverDeliveryLease.swift
        packages/LibraryStore/Tests/LibraryStoreTests/ReceiverDeliveryLeaseTests.swift
        packages/LibraryStore/Tests/LibraryStoreTests/OriginalVerificationCancellationTests.swift
        packages/LibraryStore/Tests/LibraryStoreTests/DownloadedCollectionOccurrenceTests.swift
        packages/LibraryStore/Tests/LibraryStoreTests/ProtectedOfflineEnrollmentTests.swift
        packages/PlaybackKit/Sources/PlaybackKit/QueuePolicy.swift packages/PlaybackKit/Sources/PlaybackKit/PlaybackController.swift
        packages/PlaybackKit/Sources/PlaybackKit/AuthorizedMediaLoader.swift
        packages/PlaybackKit/Tests/PlaybackKitTests/AuthorizedMediaLoaderTests.swift
        packages/PlexKit/Sources/PlexKit/PlexClient.swift packages/PlexKit/Sources/PlexKit/PlexServerGrants.swift
        packages/PlexKit/Tests/PlexKitTests/MediaRequestSectionAdmissionTests.swift
        packages/PlexKit/Sources/PlexKit/WireModels.swift
        packages/RevAMPedDomain/Sources/RevAMPedDomain/Models.swift
        tests/ServerAccessTests/PlaybackAccessTests.swift
        packages/PlaybackKit/Tests/PlaybackKitTests/QueuePolicyTests.swift
        packages/ArtworkKit/Sources/ArtworkKit/ArtworkPaletteExtractor.swift packages/ArtworkKit/Tests/ArtworkKitTests/ArtworkPalettePixelTests.swift
        packages/LibraryStore/Sources/LibraryStore/LocalMusicImport.swift
        packages/PlaybackKit/Sources/PlaybackKit/PlaybackSourceAcquisition.swift
        packages/PlaybackKit/Sources/PlaybackKit/PCMFrameReader.swift
        packages/PlaybackKit/Sources/PlaybackKit/PreparedBoundaryMeasurement.swift
        packages/PlaybackKit/Sources/PlaybackKit/PreparedPCMWindow.swift
        packages/PlaybackKit/Sources/PlaybackKit/PCMPlaybackTransport.swift
        packages/PlaybackKit/Tests/PlaybackKitTests/PCMFrameReaderTests.swift
        packages/PlaybackKit/Tests/PlaybackKitTests/PCMNativePairTests.swift
        tests/LinuxAdapters/FiniteRenderJourney.swift
        packages/DesignSystem/Package.swift packages/ArtworkKit/Package.swift packages/PlexKit/Package.swift
        packages/RevAMPedDomain/Sources/PrismCore/PrismCore.c
        packages/RevAMPedDomain/Sources/PrismCore/include/PrismCore.h
        contracts/prism-v1.json contracts/playback-v1.json contracts/components-v1.json
        contracts/decode-origin-v1.json packages/LibraryStore/Sources/LibraryStore/ListeningSessions.swift
        contracts/discovery-vectors-v1.json contracts/study-v1.json contracts/search-v1.json""",
    "Android": """apps/android/build.gradle.kts apps/android/settings.gradle.kts
        apps/android/src/main/AndroidManifest.xml apps/android/src/connected/AndroidManifest.xml
        apps/android/src/main/java/dev/revamped/MainActivity.java
        apps/android/src/main/java/dev/revamped/PlaybackService.java apps/android/src/main/java/dev/revamped/Player.java
        apps/android/src/test/java/dev/revamped/ActivityEditionTest.java
        apps/android/src/connected/java/dev/revamped/ServiceFactory.java
        apps/android/src/offline/java/dev/revamped/ServiceFactory.java
        apps/android/src/main/cpp/prism_jni.c apps/android/src/main/cpp/CMakeLists.txt
        apps/android/src/connected/java/dev/revamped/PlexCatalog.java
        apps/android/src/testConnected/java/dev/revamped/PlexContinuityTest.java
        apps/android/tools/CloudTests.java apps/android/tools/cloud.lock apps/android/tools/verify.py
        apps/android/.gitignore apps/android/README.md""",
    "Windows": """apps/windows/Desktop/RevAMPed.Windows.csproj apps/windows/Desktop/App.xaml
        apps/windows/Desktop/App.xaml.cs apps/windows/Desktop/MainWindow.xaml
        apps/windows/Listening/RevAMPed.Listening.csproj apps/windows/Tests/RevAMPed.Tests.csproj
        apps/windows/Listening/PlexMedia.cs apps/windows/Tests/AdmissionChecks.cs
        apps/windows/Listening/PlaybackPosition.cs apps/windows/Tests/PlaybackPositionChecks.cs
        apps/windows/Desktop/MediaBackend.cs apps/windows/Desktop/Transport.cs
        apps/windows/Desktop/packages.lock.json apps/windows/Listening/packages.lock.json
        apps/windows/Tests/packages.lock.json apps/windows/Directory.Build.props
        apps/windows/verify.sh apps/windows/package_private.py apps/windows/.gitignore apps/windows/README.md""",
    "evidence": """AGENTS.md TASKS.md README.md docs/ACCEPTANCE.md docs/PRODUCTION_POLISH_HANDOVER.md
        docs/POLISH_WORK_QUEUE.md docs/FEATURES_AND_OPTIONS.md docs/SETTINGS_AND_PLAYBACK_SPEC.md
        docs/cloud/README.md docs/cloud/ANDROID_REVIEW.md docs/cloud/WINDOWS_REVIEW.md
        docs/cloud/CARPLAY.md docs/cloud/CODECS.md docs/cloud/CONNECTED_SERVICES.md
        docs/cloud/DESIGN_REVIEW.md docs/cloud/RELEASE_REVIEW.md docs/cloud/MACOS.md docs/cloud/LIBRARY.md
        docs/IMPORT_STATUS_2026-12-26.md docs/import/source-manifest.json
        scripts/verify-cloud.py scripts/verify-release-inputs.py scripts/verify-decode-lineage.py
        tests/LinuxAdapters/TransportOrdering/Scenarios.swift tests/LinuxAdapters/TransportOrdering/EndScenarios.swift
        tests/LinuxAdapters/TransportOrdering/Controller.swift.fixture tests/LinuxAdapters/TransportOrdering/Platform.swift.fixture
        tests/LinuxAdapters/TransportOrdering/assemble.py tests/LinuxAdapters/QueueLifetime/Scenarios.swift
        tests/LinuxAdapters/QueueLifetime/Host.swift tests/LinuxAdapters/QueueLifetime/assemble.py
        tests/LinuxAdapters/QueueLifetime/CarPlay.swift tests/LinuxAdapters/QueueLifetime/PlaylistDetail.swift
        tests/LinuxAdapters/QueueLifetime/PlaylistKeep.swift
        tests/LinuxAdapters/QueueLifetime/SavedValidation.swift
        tests/verify-codec-receipt.py tests/verify-finite-receipt.py tests/verify-release-inputs.py tests/verify-guidance.py
        tests/verify-ios-model-driver.py tests/verify-native-launchers.py
        scripts/build-ios.sh scripts/build_macos.sh scripts/run_macos.sh
        scripts/verify-apple-sources.py scripts/verify-apple-adapters.py scripts/verify-contracts.py
        scripts/verify-native-core.sh scripts/verify-codecs.py scripts/validate_pack.py
        tests/NativeCore/EqualizerHeadroom.c tests/NativeCore/EqualizerResponse.c
        tests/NativeCodecs/PCMWindowProbe.swift tests/NativeCodecs/seek_recovery.py
        tests/NativeCodecs/transport_parity.py tests/NativeCodecs/transport_controls.py
        tests/NativeCodecs/transport_routes.py tests/verify-codec-routes.py
        tests/verify-ffmpeg-study.py tests/NativeCodecs/ffmpeg_reference.py tests/NativeCodecs/ffmpeg-7.1.6-transport.patch
        tests/NativeCodecs/TransportPolicyProbe.c tests/NativeCodecs/library_transport.py tests/NativeCodecs/encoder_timing.py
        tests/ListeningBridgeTests/CarPlayLibraryTests.swift tests/NativeCodecs/BoundaryProbe.c""",
}


def cloud_digest(index):
    # Match verify-cloud.py source_digest without executing any packaged code.
    items = ("Package.swift", "Package.resolved", "project.yml", "RevAMPed.xcodeproj",
             "packages", "apps/ios", "apps/macos", "apps/shared", "apps/windows", "apps/android",
             "scripts", "tests", "contracts")
    digest, count = sha256(), 0
    for item in sorted(items):
        names = (n for n in index if (n == item or n.startswith(item + "/")) and not n.endswith(".md"))
        for name in sorted(names, key=PurePosixPath):
            digest.update(name.encode() + b"\0" + bytes.fromhex(index[name]))
            count += 1
    return {"files": count, "sha256": digest.hexdigest()}


# Independently enumerate the source sets used by apps/windows/verify.sh and
# apps/android/tools/verify.py. Matching every row in a stale list does not
# account for a newly added source file that was never listed.
SHARED_BUILD_INPUTS = {
    "packages/RevAMPedDomain/Sources/PrismCore/PrismCore.c",
    "packages/RevAMPedDomain/Sources/PrismCore/include/PrismCore.h",
    "apps/ios/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png",
    "contracts/study-v1.json", "contracts/prism-v1.json", "contracts/search-v1.json",
    "contracts/discovery-vectors-v1.json",
}


def expected_inputs(index, platform):
    files = set(SHARED_BUILD_INPUTS)
    if platform == "windows":
        files.update({"apps/windows/" + name for name in ("Directory.Build.props", "verify.sh", "package_private.py")})
        files.update(name for name in index if name.startswith("apps/windows/")
                     and name.endswith((".cs", ".csproj", ".xaml", ".manifest", "/packages.lock.json")))
    else:
        files.update({"apps/android/" + name for name in ("tools/cloud.lock", "tools/verify.py",
                                                        "build.gradle.kts", "settings.gradle.kts", "tools/CloudTests.java")})
        folders = tuple("apps/android/src/" + tag + "/" for tag in
                        ("main", platform, "test", "test" + platform.capitalize()))
        files.update(name for name in index if name.startswith(folders))
    return files


def input_counts(index, declared, platform):
    # Only look up strings in the scanned index. Never open a receipt's paths.
    require(isinstance(declared, dict) and 0 < len(declared) <= MAX_ENTRIES
            and all(isinstance(v, str) and HEX.fullmatch(v) for v in declared.values()), "evidenceFormat")
    matched = sum(index.get(k) == v for k, v in declared.items())
    expected = expected_inputs(index, platform)
    return {"expected": len(expected), "declared": len(declared), "matched": matched,
            "unlisted": len(expected - declared.keys()), "unexpected": len(declared.keys() - expected),
            "allDeclaredMatch": matched == len(declared),
            "current": matched == len(declared) and declared.keys() == expected}


def windows_inputs(raw):
    result = {}
    for row in raw.decode("ascii").splitlines():
        digest, separator, name = row.partition("  ")
        path = posixpath.normpath("apps/windows/" + name)
        require(separator and HEX.fullmatch(digest) and path not in result
                and not path.startswith(("/", "../"))
                and posixpath.relpath(path, "apps/windows") == name, "evidenceFormat")
        result[path] = digest
    return result


def inspect_evidence(args, index, report):
    # Generated outputs travel separately. If selected, compare every listed
    # input and independently account for source files omitted by stale logs.
    observations = {}
    if args.windows_inputs:
        require(args.windows_inputs.suffix == ".sha256", "evidenceFormat")
        windows = windows_inputs(safe_open(args.windows_inputs, limit=1 << 20))
        observations["windows"] = input_counts(index, windows, "windows")
    for flavor, path in [("offline", args.android_offline), ("connected", args.android_connected)]:
        if path:
            row = read_receipt(path)
            require(row.get("scope") == "synthetic" and row.get("flavor") == flavor, "evidenceScope")
            observations["android" + flavor.title()] = input_counts(index, row.get("inputs"), flavor)
    report["evidenceInputs"] = observations
    require(not args.require_current or len(observations) == 3, "missingEvidence")
    require(all(row["current"] for row in observations.values()), "olderEvidence")


def inspect_source(args, report):
    info = args.source.lstat()
    if stat.S_ISDIR(info.st_mode):
        report["input"] = "tree"
        files = scan_tree(args.source)
    else:
        report["input"] = "zip"
        require(args.source.suffix.lower() == ".zip", "zip")
        archive = safe_open(args.source, limit=MAX_TOTAL + (8 << 20))
        files = scan_zip(archive)
    index, review, size, manifest = {}, {key: [] for key in REVIEW}, 0, None
    for name, data in files:
        check_contents(name, data, review)
        index[name] = sha256(data).hexdigest()
        size += len(data)
        if name == IMPORT_MANIFEST:
            manifest = data
    baseline = load_baseline(manifest)
    report["import"] = difference(index, baseline)
    require(report["import"]["missing"]["total"] == 0, "missingOriginal")
    validate_codec_guides(index, args.verify_import)
    validate_experience_guides(index, args.verify_import)
    require(inventory({p: d for p, d in index.items() if p.startswith(PRESERVE) and p not in CURRENT_SKILLS}) == HISTORY
            and index["README.recovered.md"] == baseline["README.recovered.md"], "preservedFilesChanged")
    source = {"files": len(index), "bytes": size, "sha256": inventory(index)}
    if args.verify_import:
        require(source["files"] == 469 and source["sha256"] == IMPORT_INVENTORY
                and report["import"]["unchanged"]["total"] == 464, "differentImport")
    else:
        art = {p: d for p, d in index.items() if PurePosixPath(p).suffix in ART_SUFFIXES}
        require(inventory(art) == ART, "unapprovedArt")
        report["art"] = {"files": len(art), "sha256": ART}
        for key, actual in reviewed_facts(review).items():
            require(actual == REVIEWED[key], "review." + key)
        for group, paths in LANDMARKS.items():
            require(all(p in index for p in paths.split()), "missing." + group)
        report["landmarks"] = {k: len(v.split()) for k, v in LANDMARKS.items()}
        report["cloudSource"] = cloud_digest(index)
    report["reviewedOccurrences"] = {k: len(v) for k, v in review.items()}
    report["inventory"] = source
    inspect_evidence(args, index, report)
    if args.match:
        report["match"] = "FAILED"
        expected = read_receipt(args.match)
        require(expected.get("schema") == report["schema"] and expected.get("status") == "PASS"
                and expected.get("mode") == report["mode"]
                and expected.get("inventory") == source, "inventoryMismatch")
        report["match"] = "PASS"
    if args.cloud:
        report["cloudInputsMatch"] = "FAILED"
        wave = read_receipt(args.cloud)
        require(not args.verify_import and wave.get("schema") == "dev.revamped.cloud-wave/1"
                and wave.get("fixtures") == "synthetic" and wave.get("sourceUnchanged") is True
                and wave.get("source") == report["cloudSource"], "cloudInputsMismatch")
        report["cloudInputsMatch"] = "PASS"
    if report["input"] == "zip":
        report["zipSHA256"] = sha256(archive).hexdigest()
    report["status"] = "PASS"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Frozen source folder or ZIP")
    parser.add_argument("--verify-import", action="store_true",
                        help="Require the exact signed 469-file base instead of a continuation")
    parser.add_argument("--match", type=Path, help="Prior passing JSON receipt for byte-equivalent files")
    parser.add_argument("--cloud", type=Path, help="Match source identity only against a cloud receipt")
    parser.add_argument("--windows-inputs", type=Path, help="External Windows sources.sha256")
    parser.add_argument("--android-offline", type=Path, help="External offline Android receipt")
    parser.add_argument("--android-connected", type=Path, help="External connected Android receipt")
    parser.add_argument("--require-current", action="store_true",
                        help="Require a matching Windows input list and both Android receipts")
    args = parser.parse_args()
    report = {"schema": "revamped.source-inputs.v2", "status": "FAILED",
              "mode": "base" if args.verify_import else "continuation",
              "checkedUTC": datetime.now(timezone.utc).isoformat(timespec="seconds"),
              "baselineCommit": IMPORT_PARENT, "manifestSHA256": MANIFEST_SHA,
              "match": "NOT RUN", "cloudInputsMatch": "NOT RUN",
              "manualPrivacyReview": "REQUIRED",
              "nativeQualification": "NOT RUN"}
    try:
        inspect_source(args, report)
    except Refusal as issue:
        report["reason"] = str(issue)
    except Exception:
        # Malformed archives, host errors and parsers may include user paths,
        # embedded data or arbitrary strings in their diagnostic messages.
        report["reason"] = "unreadableOrMalformed"
    print(json.dumps(report, sort_keys=True, separators=(",", ":")))
    return 0 if report["status"] == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
