#!/usr/bin/env python3
"""Replay Mac host decisions on Linux, using an already built portable package.

The real decision bodies and typed queue remain in this executable. SwiftUI,
AppKit, audio output and all network services are deliberately absent. The
fixture supplies a controlled clock boundary and an in-memory catalogue.
"""
import argparse
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
MAC = HERE.parents[1]
APP = MAC / "Sources" / "App"
VIEWS = MAC / "Sources" / "Views"
ADAPTERS = (
    "MacDailyListening", "MacPrivateListening", "MacPlaybackPresentation",
    "MacMusicSearch", "MacServicePolicy", "MacDeviceCollectionModel", "MacMusicStorage",
)
OBJECTS = (
    "AudioDSP", "PrismCore", "RevAMPedDomain", "PlexKit", "LibraryStore", "PlaybackKit",
    "Crypto", "CryptoBoringWrapper", "CCryptoBoringSSL", "CCryptoBoringSSLShims", "CXKCP", "CXKCPShims",
)


def declaration(source, prefix):
    """Take a complete Swift declaration. Ambiguous or missing anchors fail the check."""
    anchor = re.compile(r"(?m)^ *" + re.escape(prefix))
    found, = anchor.finditer(source)
    start = found.start()
    opening = source.index("{", found.end())
    # A closing brace aligned with the declaration ends that declaration.
    # Nested closures and control statements have deeper indentation.
    indentation = source[start:found.end()].removesuffix(prefix)
    first_line = source[opening:source.index("\n", opening)]
    if first_line.rstrip().endswith("}") and first_line.count("{") == first_line.count("}"):
        return source[start:opening] + first_line
    closing = re.compile(r"(?m)^" + re.escape(indentation) + r"}[ \t]*$").search(source, opening)
    if not closing:
        raise ValueError(f"Missing closing brace for {prefix}")
    return source[start:closing.end()]


def assemble():
    host = (APP / "MacAppModel.swift").read_text()
    view = (VIEWS / "MacPersonalPlaylistsView.swift").read_text()
    library = (VIEWS / "MacLibraryView.swift").read_text()
    search = (VIEWS / "MacCommandSearchView.swift").read_text()
    saved_progress = declaration((VIEWS / "MacPlayerViews.swift").read_text(), "struct MacSavedPlayProgress:")
    saved_view = (VIEWS / "MacDownloadedPlaylistViews.swift").read_text()
    catalog = (MAC / "Sources/Integrations/MacMusicIntentCatalog.swift").read_text()
    base = (HERE / "MacPersonalJourney.swift").read_text()
    setup = base[:base.index("    @Test ")] + "}\n"
    scenarios = "\n".join((HERE / name).read_text() for name in
                          ("HostScenarios.swift.fixture", "OriginalOpen.swift.fixture", "DeviceQueue.swift.fixture",
                           "DownloadedSongs.swift.fixture", "SavedPlaylistChecks.swift.fixture"))
    factory = (MAC.parents[1] / "packages/PlaybackKit/Sources/PlaybackKit/PreparedPlaybackAsset.swift").read_text()
    if not factory.startswith("import AVFoundation\n"):
        raise ValueError("Missing native asset factory import")
    markers = set()

    def insert(match):
        mark = match[1]
        if mark in markers:
            raise ValueError(f"Repeated marker {mark}")
        markers.add(mark)
        if mark in ("func play(_ selection:", "func append(_ selection:"):
            # Keep each attribute with its declaration. The Swift parser also
            # checks the unexpanded fixtures, where only comments remain.
            return declaration(host, "@discardableResult\n    " + mark)
        if mark == "Back":
            button = declaration(library, 'Button("Back", systemImage: "chevron.left")')
            return button[button.index("{") + 1:button.rindex("}")]
        if mark == "SavedPlayMenuCancel":
            action = declaration((APP / "RevAMPedMacApp.swift").read_text(), 'Button("Cancel Saved Music Check")')
            return action[action.index("{") + 1:action.rindex("}")]
        if mark in ("SavedPlayCancel", "SavedPlayDelay"):
            prefix = 'Button("Cancel")' if mark == "SavedPlayCancel" else ".task(id: request)"
            action = declaration(saved_progress, prefix)
            return action[action.index("{") + 1:action.rindex("}")]
        if mark == "SavedPlaylistHeaderPlay":
            start = 'Button(selection == nil ? "Play Available" : "Play Selected", systemImage: "play.fill") {'
            _, play = saved_view.split(start)
            return play[:play.index("                }.buttonStyle(.glassProminent)")].rstrip()
        if mark.startswith("SavedPlaylist "):
            return declaration(saved_view, mark.removeprefix("SavedPlaylist "))
        if mark == "DeviceDeparture":
            # Capture the final device write, teardown and synchronous presentation
            # change together. Stop before initializing the incoming account.
            account = declaration(host, "private func restoreAccount(")
            start = account.index("        saveQueue()")
            return account[start:account.index("        resetOutputRoutingContext()", start)].rstrip()
        if mark == "PlaybackAcquisition":
            # Keep both lease overloads, the complete resolver and its release callback together.
            start = "    private struct PlaybackAcquisitionContext {"
            _, methods = host.split(start)
            methods, _ = methods.split("    private func releaseLease()")
            return start + methods
        if mark == "DeviceSearchAction":
            # The result has already passed the window's search and selection checks.
            # Preserve both the capture at the click and the deferred task body.
            perform = declaration(search, "private func perform(_ result:")
            start = perform.index("        let request = UUID(), expected = result.scope")
            return perform[start:perform.rindex("}")].rstrip()
        if mark.startswith("Device "):
            detail = (VIEWS / "MacDevicePlaylistViews.swift").read_text()
            return declaration(detail, mark.removeprefix("Device ")).replace("MacAppModel", "ReviewHost")
        if mark.startswith("Search "):
            return declaration(search, mark.removeprefix("Search "))
        if mark.startswith("Catalog "):
            return declaration(catalog, mark.removeprefix("Catalog "))
        if mark.startswith("View "):
            return declaration(view, mark.removeprefix("View "))
        if mark.startswith("Songs "):
            return declaration(host, mark.removeprefix("Songs "))
        return declaration(host, mark)

    replay = re.sub(r"(?m)^ *// INSERT (.+)$", insert, scenarios)
    if not markers or "// INSERT" in replay:
        raise ValueError("Unresolved or missing app declaration")
    return setup + "\nimport PlexKit\n" + replay + "\n" + factory.removeprefix("import AVFoundation\n") + "\n#endif\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--portable", type=Path, required=True, help="Built SwiftPM scratch directory with debug products")
    parser.add_argument("--scratch", type=Path, help="Parent for the temporary executable and isolated fixture files")
    args = parser.parse_args()
    if not sys.platform.startswith("linux"):
        parser.error("This adapter is only for the isolated Linux cloud build.")
    build = args.portable.resolve()
    debug = build / "debug"
    maps = build / "out" / "Intermediates.noindex"
    flags = ["-swift-version", "6", "-parse-as-library", "-strict-concurrency=complete", "-warnings-as-errors",
             "-I", str(debug)]
    for package in ("AudioDSP", "PrismCore"):
        module_map, = maps.glob(f"GeneratedModuleMaps-linux-*/{package}.modulemap")
        flags.extend(["-Xcc", f"-fmodule-map-file={module_map}"])
    objects = [debug / f"{name}.o" for name in OBJECTS]
    sources = [APP / f"{name}.swift" for name in ADAPTERS]
    sources.extend([APP / "MacPersonalListening.swift", MAC.parent / "shared" / "PersonalPlaylists.swift"])
    with tempfile.TemporaryDirectory(prefix="mac-host-replay-", dir=args.scratch) as directory:
        root = Path(directory).resolve()
        source = root / "MacHostReplay.swift"
        source.write_text(assemble())
        exe = root / "MacHostReplay"
        environment = dict(os.environ, HOME=str(root), TMPDIR=str(root), XDG_CACHE_HOME=str(root / "cache"),
                           CLANG_MODULE_CACHE_PATH=str(root / "clang"))
        subprocess.run(["swiftc", *flags, *sources, source, *objects, "-lstdc++", "-lm", "-o", exe],
                       env=environment, check=True, timeout=300)
        subprocess.run([exe], env=environment, check=True, timeout=60)


if __name__ == "__main__":
    main()
