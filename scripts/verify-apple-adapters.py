#!/usr/bin/env python3
"""Run original, UI-independent iOS fixture entry points on Swift's Linux build.

Use after 'swift test' on the root manifest. Native launchers stay separate.
Original fixture entry points run alongside two host-independent journeys.
The iOS command replay links selected production methods into a fixture host
to test suspension and persistence without making native SDK claims.
"""
from pathlib import Path
import argparse
import json
import os
import re
import sys
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT / "apps/ios"
FIXTURES = {
    "LocalCollectionChecks": ("Collection", ["LocalCollectionModel.swift"]),
    "DeviceCollectionChecks": ("Collection", ["DeviceCollectionModel.swift"]),
    "IntegrationBridgeChecks": ("Integrations", ["IntegrationBridge.swift", "AppIntents/MusicIntentCatalog.swift"]),
    "LongCatalogue": ("Integrations", ["IntegrationBridge.swift", "AppIntents/MusicIntentCatalog.swift"]),
    "LongSearch": ("", []),
    "PreparedBoundaryJourney": ("", []),
    "FiniteRenderJourney": ("", []),
    "LongDeviceDiscovery": ("", []),
    "PersonalPlaylistJourney": ("", []),
    "QueueLifetime": ("Integrations", ["IntegrationBridge.swift", "AppIntents/MusicIntentCatalog.swift"]),
    "TransportOrdering": ("Integrations", ["IntegrationBridge.swift", "AppIntents/MusicIntentCatalog.swift"]),
    "MacRouteOrdering": ("Integrations", ["IntegrationBridge.swift", "AppIntents/MusicIntentCatalog.swift"]),
    "MacPersonalJourney": ("", []),
    "MacHostControls": ("", []),
}


def bridge_assertions(report: dict) -> int:
    """Count actual independent names and require the CarPlay regressions."""
    cases = report.get("cases")
    expected = {
        "one Downloads slot keeps the playable song ahead of a disabled explanation",
        "an identical refresh and the selection's own admission remain valid",
        "same-key offline replacement cannot inherit an old selection",
        *(f"CarPlay {event} {phase} wins silently"
          for event in ("pause", "retirement") for phase in ("before the task", "during restore")),
    }
    if (report.get("status") != "PASS" or type(report.get("count")) is not int
            or not isinstance(cases, list) or not all(isinstance(v, str) and v.strip() for v in cases)
            or len(cases) != report["count"] or len(set(cases)) != len(cases)
            or len(cases) < 71 or not expected.issubset(cases)):
        raise ValueError("Incomplete integration bridge checks")
    return len(cases)


def verify_finite_receipts(journeys: list, custody: list, replaced: list) -> None:
    """Validate counts, exact split, disposition and source custody on every pull."""
    split = 4093

    def expected(frames, crossing, *, skipped=False, marked=False):
        crossed = frames >= split
        row = dict(crossed=crossing, frames=frames, samples=frames * 2,
                   skipped=skipped, preservedUserSelection=skipped,
                   releases=2, resolutions=2, naturalSelections=int(crossed),
                   signal="splitImpulses" if marked else "authoredSilence",
                   heldOutgoingRelease=marked, alteredOutputsRejected=5 if marked else 0,
                   positionBFrames=max(0, frames - split))
        if crossed:
            row["split"] = split
        return row

    # Comparing canonical JSON keeps Boolean fields distinct from 0 and 1.
    def same(left, right):
        return json.dumps(left, sort_keys=True) == json.dumps(right, sort_keys=True)

    if not same(journeys, [expected(8202, [1, 126]), expected(4092, [], skipped=True),
                           expected(8202, [1, 126], marked=True)]):
        raise ValueError("Incomplete synthetic finite-render checks")
    refused = dict(expected(0, []), signal="splitImpulses", preservedUserSelection=True)
    if not same(replaced, [refused]):
        raise ValueError("A changed original must be declined before promotion")
    cases = {
        "cancelBeforeStart": expected(0, []),
        "cancelAtSplit": expected(4093, [4093, 0]),
        "cancelOnB": expected(4219, [4093, 126]),
        "bothInOnePull": expected(8202, [4093, 4109]),
    }
    for name in ("cancelBeforeSplit", "reentrantStop", "reentrantPause",
                 "reentrantEpochChange", "reentrantRouteChange"):
        cases[name] = expected(4092, [])
    for name in ("lateDiscard", "newPreparation", "retireAgainAfterSplit", "retireAgainDuringAdoption"):
        cases[name] = expected(4219, [1, 126])
    if not isinstance(custody, list) or len(custody) != len(cases):
        raise ValueError("Incomplete manual custody checks")
    for row in custody:
        name = row.get("exercise") if isinstance(row, dict) else None
        if not isinstance(name, str) or name not in cases or not same(row, dict(cases.pop(name), exercise=name)):
            raise ValueError("Inconsistent or repeated manual custody check")


def queue_assertions(output: str) -> int:
    """Require the saved-original cases in addition to the import and queue controls."""
    counts = re.search(r"^RESULT passed=(\d+) failed=0 reader_checks=4 released=4 provider_requests=0$",
                       output, re.M)
    named = re.findall(r"^PASS ([a-z0-9.-]+)$", output, re.M)
    expected = {"restore.replaced.retired",
                *(f"restore.{case}.{stage}" for case in ("replaced", "overlap")
                  for stage in ("pending", "late", "complete", "quiet"))}
    for control in ("play", "occurrence", "next", "append"):
        for event in ("reread", "replaced", "gained", "removed", "removing", "unrelated",
                      "failed", "late", "cancelled", "newer", "person"):
            states = ["receipt", "balanced"]
            states += ["order", "choice"] if event in {"reread", "unrelated", "failed", "late"} else ["preserved"]
            if event == "late":
                states.append("open")
            if event in {"replaced", "gained"}:
                states.extend(["review", "retry"])
            if event == "removed":
                states.append("gone")
            expected.update(f"saved.{control}.{event}.{step}" for step in states)
    expected.update(f"saved.read.{state}.{step}" for state in ("confirmed", "error", "newer")
                    for step in ("settled", "current"))
    expected.add("saved.read.retry")
    expected.update(f"saved.read.{state}.{step}" for state in ("empty", "first")
                    for step in ("pending", "settled", "retryable", "restored", "read", "quiet"))
    expected.update(f"saved.read.lost-{route}.{step}" for route in ("playlists", "originals", "cold")
                    for step in ("reopen", "hidden", "refused", "blocked", "quiet", "unchanged", "withdrawal", "disk"))
    expected.update(f"saved.read.held-{route}.{step}"
                    for route in ("server", "library", "songs", "offline", "playlists")
                    for step in ("pending", "held", "unchanged", "blocked"))
    expected.update(("saved.read.held-locked.pending", "saved.read.held-locked.hidden"))
    expected.update(f"saved.read.button.{step}"
                    for step in ("cancelled", "restored", "superseded", "visitor", "quiet"))
    expected.update(f"mix.listing.{event}.{step}" for event in ("deferred", "reading", "activating", "unchanged")
                    for step in ("verified", "activation", "queue", "balanced"))
    expected.update(f"saved.song.{event}.{step}" for event in ("stored", "refreshed", "deferred", "policy", "mixed")
                    for step in ("refused", "preserved", "retry", "balanced"))
    expected.update(
        f"original.{source}.{policy}.{kind}.{step}"
        for source in ("device", "saved") for policy in ("offline", "automatic")
        for kind in ("intact", "replaced")
        for step in ("captured", "identity", "open", "delivery", "closed", "released", "balanced"))
    expected.update(
        f"catalogue.downloads.{stage}.{claim}"
        for stage in ("restored", "server", "choice", "pending", "cancelled", "retry", "ready")
        for claim in ("visible", "original", "lists"))
    expected.update(f"catalogue.downloads.{claim}" for claim in (
        "server-only", "no-default", "page-pending", "cancelled-page",
        "refreshed", "avoid-repeat", "changed-person"))
    expected.update(
        f"catalogue.lock.{state}.{claim}"
        for state in ("cancelled", "visit", "profile", "bootstrap", "device", "ordinary", "client-cancelled")
        for claim in ("saved", "selection", "continuation", "quiet"))
    expected.update(("catalogue.lock.cancelled.hidden", "catalogue.lock.visit.hidden"))
    expected.update(f"catalogue.page.{claim}" for claim in (
        "prefix", "kept", "isolated", "cursor", "request", "retry", "moved", "cleared",
        "order", "stored", "collection", "queue", "terminal", "playlist-failed",
        "playlist-kept", "playlist-pending", "playlist-recovered"))
    expected.update(
        f"catalogue.page.{change}.{claim}"
        for change in ("overlap", "total", "missing", "server", "gap", "storage")
        for claim in ("kept", "stored", "independent", "queue", "restart", "failed-refresh", "stale", "recovered"))
    for event, claims in (
        ("cancel", ("cancelled", "display", "activated", "notified", "saved")),
        ("before", ("old", "retry", "success")),
        ("after", ("ambiguous", "reopen", "unchanged", "withdrew", "blocked")),
    ):
        common = ("requests", "queue", "disk", *claims)
        expected.update(f"catalogue.page.next-{event}.{claim}" for claim in (*common, "retired"))
        if event != "before":
            expected.update(f"catalogue.page.first-{event}.{claim}" for claim in common)
    expected.add("catalogue.page.first-cancel.next")
    for event, claims in (("cancel", ("cancelled",)), ("before", ("retry", "recovered")),
                          ("after", ("reopen", "blocked", "selection"))):
        expected.update(f"catalogue.page.lists-{event}.{claim}"
                        for claim in ("songs", "confirmed", "notified", "withdrawal", "disk", *claims))
    expected.update(f"detail.read.{event}.{step}"
                    for event in ("full", "empty", "unknown", "omitted", "short", "extra", "duplicate", "server",
                                  "account", "removed", "renamed", "session", "failure", "retry")
                    for step in ("outcome", "rows", "ownership"))
    expected.add("detail.read.retry.retry")
    expected.update(f"detail.task.{step}"
                    for step in ("initial", "cancelled", "retried", "old", "pending", "latest", "context", "boundary"))
    expected.update(f"detail.reopen.{step}"
                    for step in ("visible", "library", "withdrawal", "voice", "car", "stale", "boundary"))
    expected.update(f"detail.{button}.{event}.{step}"
                    for button in ("play", "song")
                    for event in ("intact", "notes", "moved", "renamed", "smart", "count", "ambiguous", "removed",
                                  "session", "waiting", "activating", "pause", "audio")
                    for step in ("admission", "result", "order", "boundary"))
    keep = ("intact", "note", "empty", "unknown", "partial", "contradiction", "removed", "renamed",
            "ambiguous", "duplicate", "reordered", "shorter", "replaced", "edition", "spelling", "offline",
            "expired", "switched", "invalidated", "denied", "cancelled", "interrupted")
    retry = ("same", "reloaded", "renamed", "committed")
    expected.update(f"keep.{event}.{step}" for event in keep for step in ("capture", "phase", "outcomes", "boundary"))
    expected.update(f"keep.{event}.pending" for event in keep if event not in ("expired", "invalidated", "denied"))
    expected.update({"keep.cancelled.claimed", "keep.offline.notice", "keep.retry.committed.withdrawn",
                     "keep.retry.committed.inert"})
    expected.update(f"keep.{event}.{step}" for event in ("published", "cleanup")
                    for step in ("confirmed", "fresh", "read", "boundary"))
    expected.update(f"keep.retire.{event}.{step}" for event in ("membership", "artwork")
                    for step in ("busy", "drain", "retired", "old", "fresh", "boundary"))
    expected.update(f"keep.retry.{event}.{step}" for event in retry for step in ("first", "identity", "phase", "boundary"))
    expected.update(f"keep.retry.{event}.saved" for event in retry if event != "committed")
    # Require each command outcome. An extra successful check cannot replace
    # a missing cancellation, rejected tap or post-dispatch pause.
    for route in ("song", "playlist"):
        for event, extra in (("caller", ()), ("pause", ("paused",)), ("advance", ("advanced",)),
                             ("revision", ("changed",)), ("restore", ("restored",)), ("departure", ("retired",))):
            expected.update(f"validation.{route}.{event}.{step}" for step in ("cancelled", "preserved", "quiet", *extra))
        expected.update(f"validation.{route}.rejected.{step}" for step in ("denied", "verified", "dispatched", "quiet"))
        expected.update(f"validation.{route}.committed.{step}" for step in ("paused", "stored", "lease"))
        expected.update(f"validation.{route}.failed.{step}" for step in ("refresh", "cancelled", "quiet", "retry"))
    for button in ("song", "play", "occurrence", "next", "append"):
        for order, extra in (("late", ("newer",)), ("overlap", ("waiting", "append"))):
            expected.update(f"validation.{button}.{order}.{step}" for step in ("cancelled", "preserved", "stored", *extra))
    expected.update(f"car.track.{event}.{step}"
                    for event in ("intact", "moved", "genre", "removed", "title", "artist", "part", "saved",
                                  "before", "after", "audio")
                    for step in ("result", "order", "transport", "quiet"))
    expected.update(f"car.source.{event}.{step}"
                    for event in ("part", "edition", "path", "alternative", "activation")
                    for step in ("stale", "quiet", "stable", "handler", "refresh", "played", "bound", "isolated"))
    expected.update(f"car.list.{event}.{step}"
                    for event in ("intact", "unrelated", "description", "moved", "removed", "renamed", "emptied",
                                  "count", "shorter", "longer", "wrong-server", "duplicate", "pause", "paused-error",
                                  "cancelled", "before", "after", "changed", "notes", "failure", "audio")
                    for step in ("result", "order", "transport", "scope"))
    expected.update(f"car.{source}.{event}.{step}"
                    for source in ("song", "saved")
                    for event in ("normal", "replaced", "refreshed", "before", "after", "audio")
                    for step in ("result", "bound", "transport", "quiet"))
    for event in ("current", "cancelled", "source", "visit", "profile", "authorization", "person",
                  "device", "ordinary", "denied", "unsupported"):
        steps = ["saved", "started", "reply", "selection", "chooser", "quiet"]
        if event in ("current", "cancelled", "source", "visit"):
            steps.append("hidden")
        if event in ("ordinary", "denied", "unsupported"):
            steps.append("retained")
        expected.update(f"playback.lock.{event}.{step}" for step in steps)
    lines = output.splitlines()
    if (not counts or len(named) != int(counts[1]) or len(set(named)) != len(named)
            or len(lines) != len(named) + 1 or lines[-1] != counts[0]
            or len(named) < 1492 or not expected.issubset(named) or "FAIL " in output):
        raise ValueError("Incomplete iOS queue lifetime run")
    return len(named)


def transport_assertions(name: str, output: str) -> int:
    """Keep each position and occurrence decision visible in both host replays."""
    if name not in {"MacRouteOrdering", "TransportOrdering"}:
        raise ValueError("Unknown transport host")
    mac = name == "MacRouteOrdering"
    minimum = 742 if mac else 823
    events = ["terminal", "tracksleep", "explicitscrub", "ordinarystop"]
    if not mac:
        events.append("reset")
    attached = ["success", "sleep", "interrupted", "sleepfailure", "paused", "stopped",
                "replaced", "scrub", "scrubfailure", "newer"]
    failures = ["interrupted", "sleepfailure", "scrubfailure"]
    if mac:
        attached.append("route")
        failures.append("route")
    interrupted = ["playing", "paused", "pausedfailure", "pauseagain", "newer", "stop", "next"]
    if mac:
        interrupted.extend(["route", "playingroute"])
    required = {
        *(f"scrub.{moment}.{status}.{claim}" for moment in ("before", "during")
          for status in ("success", "failure")
          for claim in ("attached", "paused", "held", "position", "identity")),
        *(f"scrub.{moment}.{claim}" for moment in ("before", "during")
          for claim in ("success.started", "failure.silent", "failure.retry")),
        *(f"scrub.live.{request}.{status}.{claim}" for request in ("single", "latest")
          for status, outcome in (("success", ("playing",)), ("failure", ("silent", "retry")))
          for claim in ("held", "position", "identity", *outcome)),
        *(f"scrub.interrupt.{event}.{claim}" for event in interrupted for claim in ("quiet", "identity")),
        *(f"scrub.interrupt.{event}.{claim}" for event in ("paused", "pauseagain")
          for claim in ("paused", "later")),
        *(f"scrub.interrupt.{event}.retired" for event in ("stop", "next")),
        *(f"scrub.interrupt.{event}.playing" for event in ("playing", "newer")),
        "scrub.interrupt.pausedfailure.failed", "scrub.interrupt.pausedfailure.retry",
        "scrub.interrupt.newer.latest",
        *(f"end.resolving.{event}.{claim}" for event in ("terminal", "tracksleep", "explicitscrub")
          for claim in ("finished", "pending", "retained", "one-load", "selected")),
        *(f"end.attached.{event}.{claim}" for event in attached
          for claim in ("consumed", "held", "quiet", "saved", "once")),
        *(f"end.attached.{event}.{claim}" for event in failures
          for claim in ("position", "failure", "durable", "retry")),
        *(f"end.attached.{event}.play" for event in ("success", "sleep", "scrub", "newer")),
        "end.attached.paused.silent", "end.attached.stopped.silent",
        "end.attached.replaced.new-item", "end.attached.newer.superseded",
        *(f"end.{event}.{claim}" for event in events
          for claim in ("snapshot", "typed", "durable", "restored", "restored-paused",
                        "detached-position", "stale", "history", "resume", "identity", "one-resolution")),
        *(f"end.{event}.{claim}" for event in ("undo", "scrub-undo")
          for claim in ("second-copy", "position", "paused", "history", "durable", "resume")),
        *(f"end.proof.{case}.{claim}" for case in ("true.true.true", "true.true.false",
                                                   "true.false.true", "false.true.true")
          for claim in ("deferred", "proof", "identity", "audible-intent")),
        "end.library.restored", "end.library.durable", "end.library.paused", "end.library.distinct",
        "end.paused-advance", "end.paused-no-output", "end.once", "end.repeated", "end.scrub",
        "end.resume-staged", "transport.no-provider",
    }
    required.update(f"end.playfailure.{event}.{claim}"
                    for event in ("ready", "before", "between", "notified", "reported")
                    for claim in ("initial", "dispatch", "intent", "item", "position", "selection", "timer",
                                  "retry", "durable"))
    for status in ("ready", "reported", "pending"):
        claims = ("before", "accepted") if status == "ready" else (
            "before", "tick", "selection", "position", "history", "timer", "failed", "durable", "retry")
        required.update(f"end.status.{moment}.{status}.{mode}.{claim}"
                        for moment in ("direct", "deferred", "delayed")
                        for mode in ("advance", "sleep") for claim in claims)
    if mac:
        required.update(f"route.switch.{preference}.{event}.{claim}"
                        for preference in ("default", "pinned")
                        for event in ("steady", "accepted", "interrupted", "decoder")
                        for claim in ("before", "configured", "restore", "late", "position", "recovery"))
        required.update(f"route.scrub.{event}.{claim}"
                        for event in ("accepted", "rejected", "latest", "stale", "unchanged")
                        for claim in ("attached", "no-seek", "attachment", "position", "unavailable",
                                      "explicit", "output", "ready", "identity"))
        required.update(f"route.empty.{claim}" for claim in ("idle", "position", "source", "quiet"))
        required.update(f"route.edit.{edit}.{claim}"
                        for edit in ("next", "previous", "lastcopy", "restart", "undo", "undoseek", "scrub")
                        for claim in ("before", "selected", "model", "duration", "position", "detached",
                                      "source", "silent", "held", "resume", "identity"))
        required.update(f"scrub.interrupt.{event}.{claim}" for event in ("route", "playingroute")
                        for claim in ("unavailable", "failed", "retry"))
    else:
        required.update(f"pending-controls.{pair}.{order}"
                        for pair in ("play-pause", "pause-play", "next-stop") for order in ("forward", "reverse"))
        required.update(f"remote.{event}" for event in (
            "tick", "phone-seek", "pause", "unplug", "fresh", "resume", "newer", "claim", "registration",
            "replaced", "round-trip", "duplicate", "new-seek", "scrub-forward", "scrub-reverse", "scrub-pause"))
        required.update(f"endpoint.{event}" for event in (
            "live", "assigned", "cleared", "default", "unavailable", "reconnected", "callback", "stale", "current"))
        required.update(f"spatial.{route}.{mode}" for route in ("air", "car")
                        for mode in ("unknown", "stereo", "surround", "spatial", "dolby", "atmos"))
        required.update(f"spatial.{claim}" for claim in (
            "request", "declined", "buffering", "playing", "headphones", "ambiguous", "missing",
            "mute", "volume", "audible", "no-restart", "stopped", "renewed", "stale", "fresh",
            "paused", "retired", "quiet", "retry"))
        required.update(f"activation.retired.{event}.{claim}"
                        for event in ("interruption", "reset", "unplug", "pause", "reorder", "late-failure")
                        for claim in ("delivered", "preserved", "quiet", "no-warning", "session", "retry"))
        required.update(f"search.page.{claim}" for claim in (
            "has-matches", "dismissed", "empty", "edited", "filter", "loading",
            "cancelled", "retry", "no-duplicate", "recovered", "both", "quiet"))
    lines = output.splitlines()
    named = re.findall(r"^PASS ([a-z0-9.-]+)$", output, re.M)
    cases = set(named)
    if (len(lines) != len(named) + 1 or len(named) != len(cases) or len(cases) < minimum
            or lines[-1] != f"RESULT passed={len(cases)} failed=0 provider_requests=0" or not required <= cases):
        failed = re.findall(r"^FAIL ([a-z0-9.-]+)$", output, re.M)
        raise ValueError(f"Incomplete {name} run ({len(named)} passed, failed {failed}, missing {sorted(required - cases)})")
    return len(cases)


def device_playlist_cases(output: str) -> int:
    """Match the distinct window actions and edit states, even if a parameter is repeated."""
    expected = {
        "devicePlaylistRetainsTheDisplayedOrder(tap:change:)": {
            f"2 arguments tap → .{tap}, change → .{change}"
            for tap in ("play", "selection", "add")
            for change in ("none", "unrelated", "removal", "reordered", "deleted", "pending", "otherPending", "reopened")
        },
        "devicePlaylistRetiresBeforePlayerDispatch(tap:)": {
            f"1 argument tap → .{tap}" for tap in ("play", "selection")
        },
        "devicePlaylistRechecksSameSessionBeforeDispatch(tap:unrelated:)": {
            f"2 arguments tap → .{tap}, unrelated → {value}"
            for tap in ("play", "selection") for value in ("true", "false")
        },
    }
    for test, cases in expected.items():
        started = re.findall(r"Test case passing (.+?) to " + re.escape(test) + r" started\.", output)
        passed = f"Test {test} with {len(cases)} test cases passed after "
        if len(started) != len(cases) or set(started) != cases or output.count(passed) != 1:
            raise ValueError("Incomplete Mac device playlist replay")
    return sum(map(len, expected.values()))


def mac_playback_replies(output: str) -> int:
    expected = {"current", "cancelled", "source", "visit", "profile", "authorization", "person",
                "device", "ordinary", "denied", "unsupported", "unconfirmed", "switchedDuringConfirmation"}
    started = re.findall(r"Test case passing 1 argument reply → \.(\w+) to homeLockDuringPlayback\(reply:\) started\.", output)
    passed = f"Test homeLockDuringPlayback(reply:) with {len(expected)} test cases passed after "
    if len(started) != len(expected) or set(started) != expected or output.count(passed) != 1:
        raise ValueError("Incomplete Mac playback profile recovery replay")
    return len(started)


def mac_replacement_cases(output: str) -> int:
    """A passing test count cannot substitute for the actual admission orderings."""
    expected = {
        "proposedPlayKeepsCurrentPreparationUntilDispatch(action:)": {
            f"action → .{name}" for name in
            ("toggle", "pause", "twoThenPause", "withdrawn", "savedAlbum", "savedPlaylist", "replace")
        },
        "queueProposalKeepsPreparingOccurrence(action:)": {
            f"action → .{name}" for name in
            ("next", "previous", "selection", "undo", "orderOnlyUndo", "terminalAfterRepeatChange", "restartAfterProgress")
        },
        "nextCallerCanCancelOnlyBeforeDispatch(afterDispatch:)": {"afterDispatch → false", "afterDispatch → true"},
        "deviceCallerCanCancelOnlyBeforeDispatch(afterDispatch:)": {"afterDispatch → false", "afterDispatch → true"},
        "savedPlaylistCallerCanCancelOnlyBeforeDispatch(afterDispatch:)": {"afterDispatch → false", "afterDispatch → true"},
    }
    for name, cases in expected.items():
        observed = re.findall(r"Test case passing 1 argument (.+?) to " + re.escape(name) + r" started\.", output)
        passed = f"Test {name} with {len(cases)} test cases passed after "
        if len(observed) != len(cases) or set(observed) != cases or output.count(passed) != 1:
            raise ValueError("Incomplete Mac preparation and replacement replay")
    if output.count("Test deviceIntentPauseAfterReadKeepsOriginalPreparation() passed after ") != 1:
        raise ValueError("Missing Mac intent cancellation after read")
    return 1 + sum(map(len, expected.values()))


def verify(scratch: Path) -> None:
    scratch = scratch.resolve()
    products = scratch / "debug"
    # SwiftBuild 6.4 emits a relocatable object for each target. Never link
    # test runners or reconstruct an Apple-only module on this host.
    names = ["DailyListening", "AudioDSP", "PrismCore", "RevAMPedDomain", "PlexKit", "LibraryStore", "PlaybackKit",
             "Crypto", "CryptoBoringWrapper", "CCryptoBoringSSL", "CCryptoBoringSSLShims", "CXKCP", "CXKCPShims"]
    objects = [products / (name + ".o") for name in names]
    if not all(path.is_file() for path in objects):
        raise SystemExit("Missing SwiftBuild objects. Run the root portable package tests with Swift 6.4 first.")
    flags = ["-swift-version", "6", "-parse-as-library", "-strict-concurrency=complete", "-warnings-as-errors", "-I", str(products)]
    for name in ["PrismCore", "AudioDSP"]:
        maps = list(scratch.glob(f"out/Intermediates.noindex/GeneratedModuleMaps-linux-*/{name}.modulemap"))
        if len(maps) != 1:
            raise SystemExit("Expected one generated module map for " + name)
        flags.extend(["-Xcc", "-fmodule-map-file=" + str(maps[0])])
    for name, (folder, source_names) in FIXTURES.items():
        with tempfile.TemporaryDirectory(prefix="revamped-adapter-") as stage:
            if name == "MacHostControls":
                replay = ROOT / "apps/macos/Tests/PersonalIntegration/replay_controls.py"
                result = subprocess.run([sys.executable, "-B", replay, "--portable", scratch, "--scratch", stage],
                                        check=True, timeout=390, text=True,
                                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
                counts = re.search(r"Test run with (\d+) tests in 1 suite passed", result.stdout)
                original = "Test originalAtOpen(route:replaceAfterGrant:) with 12 test cases passed"
                device = ("deviceWriteFailureSurvivesDeparture", "latestDeviceSaveOwnsItsReply",
                          "devicePendingClearRetriesAfterSecondFailure", "devicePendingQueueIsSeparateFromProfileAndPlaceholder",
                          "deviceRetryCannotFollowAReopenedStore", "invalidDeviceRecordingCannotBecomeARetry")
                playlist_cases = device_playlist_cases(result.stdout)
                playback_replies = mac_playback_replies(result.stdout)
                replacements = mac_replacement_cases(result.stdout)
                saved = (
                    "Test savedPlaylistReplacementRequiresANewChoiceBeforeOpening() passed after ",
                    "Test downloadedSongChoiceStaysBoundUntilOpen(surface:control:) with 12 test cases passed after ",
                    "Test interruptedDownloadedPlayPreservesQueue(before:) with 10 test cases passed after ",
                    "Test downloadedCheckDoesNotReplaceNewerAutomaticPlay() passed after ",
                    "Test retiredDownloadsCannotReachQueue(after:) with 4 test cases passed after ",
                    "Test savedCheckKeepsTransportIndependent(empty:action:) with 8 test cases passed after ",
                    "Test naturalEndRetiresSavedPlayButPositionDoesNot() passed after ",
                    "Test savedPlaylistCheckOwnsCancellation(control:action:) with 24 test cases passed after ",
                    "Test savedPlaylistTapCannotRetireNewerChoice(control:replacement:) with 6 test cases passed after ",
                    "Test rejectedSavedPlaylistTapPreservesOwner(playlist:rejection:) with 10 test cases passed after ",
                )
                if (not counts or int(counts[1]) < 48 or result.stdout.count(original) != 1
                        or any(result.stdout.count(test) != 1 for test in saved)):
                    raise ValueError("Incomplete Mac host controls replay")
                for test in device:
                    passed = re.findall(r"Test " + test + r"\([^)]*\)(?: with (\d+) test cases)? passed after ", result.stdout)
                    if len(passed) != 1 or (test in (device[0], device[1], device[-1]) and int(passed[0] or 1) < 2):
                        raise ValueError("Incomplete Mac device queue replay")
                print(f"MacHostControls passed {counts[1]} tests including 12 original-open cases, "
                      f"{len(device)} device queue tests, {playlist_cases} device playlist cases, 27 saved song cases, 8 pending Play cases, "
                      f"40 saved playlist cases, {replacements} replacement cases and {playback_replies} simulated playback replies")
                continue
            base = IOS / folder
            sources = [base / source for source in source_names]
            if folder == "Collection":
                sources.append(ROOT / "tests/LinuxAdapters/LocalStrings.swift")
            if name in {"PersonalPlaylistJourney", "QueueLifetime", "TransportOrdering", "MacRouteOrdering", "MacPersonalJourney"}:
                sources.append(ROOT / "apps/shared/PersonalPlaylists.swift")
            if name in {"PreparedBoundaryJourney", "FiniteRenderJourney"}:
                # Supply internal module visibility to this unmodified coordinator.
                # The adapter substitutes only the AV asset and decoder.
                source = ROOT / "packages/PlaybackKit/Sources/PlaybackKit/PlaybackTransitionCoordinator.swift"
                coordinator = Path(stage) / source.name
                coordinator.write_bytes(b"@testable import PlaybackKit\n" + source.read_bytes())
                sources.append(coordinator)
            if name == "FiniteRenderJourney":
                source = ROOT / "packages/PlaybackKit/Sources/PlaybackKit/PCMManualSession.swift"
                session = Path(stage) / source.name
                session.write_bytes(b"@testable import PlaybackKit\n" + source.read_bytes())
                sources.extend([session, ROOT / "packages/PlaybackKit/Tests/PlaybackKitTests/PCMNativePairTests.swift"])
            entry = Path(stage) / f"{name}.swift"
            if name in {"QueueLifetime", "TransportOrdering", "MacRouteOrdering"}:
                harness = ROOT / "tests/LinuxAdapters" / ("TransportOrdering" if name == "MacRouteOrdering" else name)
                sources.append(harness / "Scenarios.swift")
                if name == "QueueLifetime":
                    sources.extend([harness / "CarPlay.swift", harness / "PlaylistDetail.swift",
                                    harness / "PlaylistKeep.swift", harness / "SavedValidation.swift"])
                if name in {"TransportOrdering", "MacRouteOrdering"}:
                    sources.append(harness / "EndScenarios.swift")
                subprocess.run([sys.executable, "-B", harness / "assemble.py", entry], check=True, timeout=15)
            elif name == "MacPersonalJourney":
                sources.append(ROOT / "apps/macos/Sources/App/MacPersonalListening.swift")
                shutil.copyfile(ROOT / "apps/macos/Tests/PersonalIntegration/MacPersonalJourney.swift", entry)
            else:
                native = {"LocalCollectionChecks", "DeviceCollectionChecks", "IntegrationBridgeChecks"}
                fixture = (base / "Tests" / f"{name}.swift.fixture" if name in native
                           else ROOT / f"tests/LinuxAdapters/{name}.swift")
                shutil.copyfile(fixture, entry)
            executable = Path(stage) / name
            defines = ["-D", "REPLAY_MAC_OUTPUT"] if name == "MacRouteOrdering" else []
            subprocess.run(["swiftc", *flags, *defines, *sources, entry, *objects, "-lstdc++", "-lm", "-o", executable],
                           check=True, timeout=180, cwd=stage)
            environment = {**os.environ, "REVAMPED_DEVICE_ADAPTER_FIXTURE_EXECUTION": "1"}
            arguments = [ROOT / "contracts/search-v1.json"] if name == "LongSearch" else []
            if name == "FiniteRenderJourney":
                decoder = shutil.which("ffmpeg")
                if not decoder:
                    raise SystemExit("The synthetic two-WAV adapter needs the system ffmpeg tool.")
                arguments = [Path(decoder).resolve()]
            result = subprocess.run([executable, *arguments], cwd=stage, env=environment, check=True,
                                    timeout=120 if name.startswith("Long") else 60,
                                    text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            if name == "DeviceCollectionChecks":
                lines = result.stdout.splitlines()
                if (len(lines) != 12 or len(set(lines)) != len(lines)
                        or any(not line.startswith("PASS ") for line in lines)
                        or lines[-1] != "PASS 11 device adapter fixtures with a fictional inspector and a temporary store"
                        or "PASS same-title credits and exact occurrence order after reopening" not in lines):
                    raise ValueError("Incomplete device playlist checks")
                print(f"DeviceCollectionChecks passed {len(lines) - 1} cases")
            elif name == "QueueLifetime":
                count = queue_assertions(result.stdout)
                print(f"QueueLifetime passed {count} assertions, 4 reads, 4 releases, 11 simulated playback replies, 0 provider calls")
            elif name in {"TransportOrdering", "MacRouteOrdering"}:
                count = transport_assertions(name, result.stdout)
                print(f"{name} passed {count} assertions, 0 provider calls")
            elif name == "MacPersonalJourney":
                counts = re.search(r"Test run with (\d+) tests in 1 suite passed", result.stdout)
                if not counts or int(counts[1]) < 18:
                    raise ValueError("Incomplete Mac personal playback journey")
                print(f"MacPersonalJourney passed {counts[1]} tests")
            elif name == "IntegrationBridgeChecks":
                count = bridge_assertions(json.loads(result.stdout.splitlines()[-1]))
                print(f"{name} passed {count} named assertions")
            elif name == "PreparedBoundaryJourney":
                if result.stdout.strip() != "PreparedBoundaryJourney passed 6 synthetic lifetimes":
                    raise ValueError("Incomplete boundary lifecycle run")
                print(result.stdout.strip())
            elif name == "FiniteRenderJourney":
                finite = json.loads(result.stdout)
                events = finite["journeys"]
                checks = finite["custody"]
                replaced = finite["replacedIncoming"]
                if set(finite) != {"journeys", "custody", "replacedIncoming"}:
                    raise ValueError("Unrecognized finite proof")
                verify_finite_receipts(events, checks, replaced)
                print("ReplacedIncoming passed " + json.dumps(replaced, sort_keys=True))
                print("FiniteRenderJourney passed " + json.dumps(events, sort_keys=True))
                print("FiniteSessionChecks passed " + json.dumps(checks, sort_keys=True))
            elif name == "PersonalPlaylistJourney":
                facts = json.loads(result.stdout)
                if facts != {"rows": 3, "distinctRecordings": 2, "releases": 3, "restore": True,
                             "staleRejected": True, "preservedQueue": True}:
                    raise ValueError("Incomplete private playlist journey")
                print("PersonalPlaylistJourney passed " + json.dumps(facts, sort_keys=True))
            elif name == "LongDeviceDiscovery":
                facts = json.loads(result.stdout)
                if (facts.get("songs") != 50000 or facts.get("queueEdits") != 3 or
                        facts.get("distinctPicks") != 48):
                    raise ValueError("Device discovery did not invalidate the queued results")
                print("LongDeviceDiscovery passed " + json.dumps(facts, sort_keys=True))
            elif name == "LongSearch":
                facts = json.loads(result.stdout.splitlines()[-1])
                expected = {"songs": 50_000, "vectors": 24, "coldMatches": 10_000, "warmMatches": 1,
                            "changed": 1, "locatorMatches": 0}
                if any(facts.get(key) != value for key, value in expected.items()):
                    raise ValueError("Unexpected indexed search result")
                print(f"{name} passed {facts['songs']} tracks and {facts['vectors']} search vectors")
            elif name == "LongCatalogue":
                facts = json.loads(result.stdout.splitlines()[-1])
                if facts != {"case": "bounded_selection", "result": "pass", "songs": 100_000,
                             "album_names": 10_000, "history_rows": 25_000, "max_browse": 100,
                             "played_callbacks": 1}:
                    raise ValueError("Unexpected large-library result")
                print(f"{name} passed {facts['songs']} tracks")
            else:
                print(f"{name} passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--scratch-path", type=Path, default=ROOT / ".build")
    verify(parser.parse_args().scratch_path)
