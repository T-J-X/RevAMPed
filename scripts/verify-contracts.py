#!/usr/bin/env python3
"""Run public synthetic RevAMPed contract vectors. No library or service access."""
from __future__ import annotations

import ctypes
import json
import math
from pathlib import Path
import re
import os
import subprocess
import tempfile
import xml.etree.ElementTree as XML

ROOT = Path(__file__).resolve().parents[1]
CONTRACTS = ROOT / "contracts"
CORE = ROOT / "packages/RevAMPedDomain/Sources/PrismCore"


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def read(name):
    return json.loads((CONTRACTS / f"{name}-v1.json").read_text(encoding="utf-8"))


def luma(value: str) -> float:
    require(re.fullmatch(r"#[0-9A-F]{6}", value) is not None, "Invalid opaque RGB token")
    components = [int(value[i:i+2], 16) / 255 for i in (1, 3, 5)]
    linear = [x / 12.92 if x <= 0.04045 else ((x + 0.055) / 1.055) ** 2.4 for x in components]
    return sum(k * v for k, v in zip((0.2126, 0.7152, 0.0722), linear))


def apple_action_ratios(tokens, roles, *, player=False):
    # Numeric bounds on opaque artwork fields only. Native text on system
    # materials requires rendered light, dark and accessibility checks.
    folder = ROOT / "packages/DesignSystem/Sources/DesignSystem"
    name = "PlayerActionTint" if player else "ActionTint"
    colors = json.loads((folder / f"Resources/Prism.xcassets/{name}.colorset/Contents.json").read_text())
    expected = roles["applePlayerActionTints" if player else "appleActionTints"]
    swift = (folder / "Prism.swift").read_text()
    require(f'Color("{name}", bundle: .module)' in swift, "Native tint resource")
    keys = {(): "light", (("luminosity", "dark"),): "dark",
            (("contrast", "high"),): "highContrastLight",
            (("contrast", "high"), ("luminosity", "dark")): "highContrastDark"}
    require(len(colors["colors"]) == 4 and set(expected) == set(keys.values()), "Action tint variants")
    palette = (folder / "PrismPalette.swift").read_text()
    require(all(text in palette for text in (
        "dark ? [0.08, 0.20, 0.08] : [0.045, 0.08, 0.045]",
        "ArtworkColor(red: 16 / 255, green: 20 / 255, blue: 38 / 255)",
        "ArtworkColor(red: 244 / 255, green: 247 / 255, blue: 1)",
        "ArtworkColor(red: 0.065, green: 0.075, blue: 0.105)",
        "backgroundSwatches(palette, dark: dark).map(color)"
    )), "Artwork tint envelope changed")
    ratios = {}
    for row in colors["colors"]:
        key = tuple(sorted((part["appearance"], part["value"]) for part in row.get("appearances", [])))
        require(key in keys and keys[key] not in ratios, "Action tint appearance")
        role = keys[key]
        values = row["color"]["components"]
        rgb = [float(values[channel]) for channel in ("red", "green", "blue")]
        require(row["idiom"] == "universal" and row["color"]["color-space"] == "srgb" and float(values["alpha"]) == 1
                and all(0 <= c <= 1 for c in rgb), "Opaque action tint")
        require("#" + "".join(f"{round(c*255):02X}" for c in rgb) == expected[role], "Action tint drift")
        if player:
            # The varying foreground/mesh pairs are sampled in Swift against
            # PlayerAtmosphereStyle, outside this Library-only calculation.
            ratios[role] = None
            continue
        dark = "dark" in role.lower()
        high = "highContrast" in role
        base = tokens["ink" if dark else "porcelain"]
        amount = 0 if high else (0.20 if dark else 0.08)
        # White album art against Ink and black art against Porcelain
        # bound all other RGB combinations under the shared mixing rule.
        channels = [(1-amount)*int(base[i:i+2], 16) + amount*(255 if dark else 0) for i in (1, 3, 5)]
        if dark and high:
            # Increased contrast turns off artwork. The middle stop of the
            # fallback gradient is a little brighter than Ink in red.
            channels = [max(c, 255 * m) for c, m in zip(channels, (0.065, 0.075, 0.105))]
        bound = math.ceil if dark else math.floor
        field = "#" + "".join(f"{bound(c):02X}" for c in channels)
        low, top = sorted([luma(field), luma(expected[role])])
        ratio = (top + 0.05) / (low + 0.05)
        require(ratio >= (7.0 if high else tokens["contrast"]["bodyMinimum"]), "Action contrast")
        ratios[role] = round(ratio, 2)
    return ratios


def appearance():
    tokens, roles, study = read("prism"), read("components"), read("study")
    require(roles["accountRoute"] == ["Settings", "Connected Services"], "Provider route")
    require(roles["touch"] == {"iOSPoints": 44, "iPadOSPoints": 44, "androidDp": 48}, "Hit areas")
    require(not roles["roles"]["sleeve"]["allowsBlur"], "Keep cover art legible")
    swift = (ROOT / "packages/DesignSystem/Sources/DesignSystem/Prism.swift").read_text()
    for key in ("ink", "porcelain", "azure", "orchid", "amber", "glacier"):
        rgb = [int(tokens[key][i:i+2], 16) for i in (1, 3, 5)]
        components = ["1" if x == 255 else f"{x} / 255" for x in rgb]
        expected = f"let {key} = Color(red: {components[0]}, green: {components[1]}, blue: {components[2]})"
        require(expected in swift, f"Apple colour drift for {key}")
    motion = tokens["motion"]
    require(f'cycleDuration = {motion["driftSeconds"]}.0' in swift, "Apple ribbon cycle")
    require(f'refreshInterval = 1.0 / {motion["maxDecorativeFPS"]}' in swift, "Apple ribbon rate")
    require(not motion["reducedMotionDrift"], "Reduced motion")
    ratios = {}
    for platform, pair in roles["primaryPairs"].items():
        dark, light = sorted(map(luma, pair))
        ratio = (light + 0.05) / (dark + 0.05)
        require(ratio >= tokens["contrast"]["bodyMinimum"], "Primary control contrast")
        ratios[platform] = round(ratio, 2)
    tracks = study["tracks"]
    require(study["scope"] == "study-v1" and len(tracks) == len({r["id"] for r in tracks}) == 18, "Study identities")
    albums = {r["albumID"] for r in tracks}
    require(albums == {f"a{i:02d}" for i in range(1, 7)}, "Sleeve identities")
    for row in tracks:
        require(0 < row["durationMs"] <= 15_000 and 100 <= row["toneHz"] <= 1_000, "Study tone bounds")
        require(all(re.fullmatch(r"#[0-9A-F]{6}", rgb) for rgb in row["art"]), "Study RGB")
        require(all("://" not in str(value) for value in row.values()), "External reference in study")
    for album in albums:
        tree = XML.parse(CONTRACTS / "sleeves" / f"{album}.svg")
        for element in tree.iter():
            require(element.tag.rsplit("}", 1)[-1] in {"svg", "defs", "linearGradient", "stop", "path"}, "Unexpected sleeve element")
            for attr, value in element.attrib.items():
                require(not attr.lower().startswith("on") and "href" not in attr.lower() and "://" not in value,
                        "Interactive or external reference in sleeve")
                if "url(" in value:
                    require(re.fullmatch(r"url\(#[a-zA-Z0-9_-]+\)", value) is not None, "Non-local gradient")
    action_ratios = apple_action_ratios(tokens, roles)
    player_variants = apple_action_ratios(tokens, roles, player=True)
    return {"primaryRatios": ratios, "studyTracks": len(tracks), "sleeves": len(albums),
            "appleActionRatios": action_ratios, "appleActionVariants": len(action_ratios),
            "playerActionVariants": len(player_variants)}


def ranking():
    contract = read("playback")
    require(contract["queue"]["key"] == "occurrenceID", "Queue identity")
    require(contract["queue"]["restore"] == "paused", "Restoration")
    require(not contract["queue"]["networkAllowedForDownloadedOnly"], "Offline fallback")
    require(contract["history"]["default"] == "off" and not contract["history"]["upload"], "Private history")
    fields = contract["recommendation"]
    vectors = read("discovery-vectors")["cases"]
    width, output = len(fields["row"]), len(fields["result"])
    require(width == 8 and output == 4, "Unexpected ranking dimensions")
    require(fields["function"] == "prism_recommend_v1" and fields["maximumPicks"] == 50, "Unexpected ABI")
    with tempfile.TemporaryDirectory(prefix="revamped-contract-") as folder:
        lib = Path(folder) / "prism.so"
        subprocess.run([os.environ.get("CC", "cc"), "-std=c99", "-Wall", "-Wextra", "-Werror", "-O2",
                        "-shared", "-fPIC", "-I", str(CORE / "include"), str(CORE / "PrismCore.c"), "-o", str(lib)],
                       check=True, timeout=90)
        rank = ctypes.CDLL(str(lib)).prism_recommend_v1
        number = ctypes.c_int32
        ptr = ctypes.POINTER(number)
        rank.argtypes = (ptr, number, number, ptr, number)
        rank.restype = number
        for vector in vectors:
            rows = vector["rows"]
            require(0 < len(rows) <= 250_000 and all(len(row) == width for row in rows), "Unsafe input length")
            flat = [element for row in rows for element in row]
            require(all(type(x) is int and -(1 << 31) <= x < 1 << 31 for x in flat), "Unsafe input number")
            source = (number * len(flat))(*flat)
            canary = -0x1BADB002
            result = (number * (50 * output + 1))(*([canary] * (50 * output + 1)))
            count = rank(source, len(rows), vector["options"], result, vector["limit"])
            require(list(source) == flat and result[-1] == canary, "Unexpected memory mutation")
            if vector.get("invalid"):
                require(count == -1 and all(x == canary for x in result), vector["name"])
            else:
                require(0 <= count <= vector["limit"] <= 50, vector["name"])
                tuples = [result[i * output:(i + 1) * output] for i in range(count)]
                require(tuples == vector["expected"], vector["name"])
                require(all(x == canary for x in result[count*output:]), "Trailing output mutation")
    return {"vectors": len(vectors), "library": fields["function"]}


if __name__ == "__main__":
    print(json.dumps({"appearance": appearance(), "ranking": ranking(), "status": "passed"}, sort_keys=True))
