#!/usr/bin/env python3
"""Validate the checked-in Xcode entry points without building, signing or running an app."""
from __future__ import annotations

import collections
import json
from pathlib import Path
import plistlib
import subprocess
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT / "apps/ios"
MAC = ROOT / "apps/macos"


def require(valid, reason):
    if not valid:
        raise ValueError(reason)


def source_path(path):
    require(path.resolve().is_relative_to(ROOT), "External project reference")
    if not path.exists():
        raise ValueError("Missing project input " + str(path.relative_to(ROOT)))
    return path.resolve()


def project(folder: Path, targets: dict[str, set[Path]]) -> dict:
    bundle = folder / "RevAMPed.xcodeproj"
    project_path = bundle / "project.pbxproj"
    data = json.loads(subprocess.check_output(
        ["plutil", "-convert", "json", "-o", "-", "--", project_path], timeout=30))
    objects = data["objects"]
    main = objects[data["rootObject"]]
    paths = {}

    def walk(key, relative, ancestry):
        require(key not in ancestry, "Circular project group")
        entry = objects[key]
        base = entry.get("sourceTree", "<group>")
        if base == "BUILT_PRODUCTS_DIR":
            return
        require(base in {"<group>", "SOURCE_ROOT"}, "Unsupported project path")
        path = (folder if base == "SOURCE_ROOT" else relative) / entry.get("path", "")
        # Navigator-only groups need not be directories. Check every actual input.
        if entry["isa"] in {"PBXFileReference", "PBXFileSystemSynchronizedRootGroup"}:
            paths[key] = source_path(path)
        for child in entry.get("children", []):
            walk(child, path, ancestry | {key})

    walk(main["mainGroup"], folder, set())
    packages = [source_path(folder / row["relativePath"] / "Package.swift")
                for row in objects.values() if row["isa"] == "XCLocalSwiftPackageReference"]
    require(len(packages) == len(set(packages)) == 6, "Unexpected local package graph")
    counts, configs = {}, set()
    for key in main["targets"]:
        row = objects[key]
        name = row["name"]
        require(name in targets and name not in counts, "Unexpected Xcode target")
        sources = []
        for phase_key in row["buildPhases"]:
            phase = objects[phase_key]
            if phase["isa"] == "PBXSourcesBuildPhase":
                for build in phase["files"]:
                    sources.append(paths[objects[build]["fileRef"]])
        for group in row.get("fileSystemSynchronizedGroups", []):
            require(not objects[group].get("exceptions"), "Review synchronized group exceptions")
            sources.extend(paths[group].rglob("*.swift"))
        require(collections.Counter(sources) == collections.Counter(targets[name]),
                "Unexpected source membership for " + name)
        counts[name] = len(sources)
        target_configs = set()
        for config_key in objects[row["buildConfigurationList"]]["buildConfigurations"]:
            config = objects[config_key]
            target_configs.add(config["name"])
            for setting, value in config["buildSettings"].items():
                if setting == "INFOPLIST_FILE" or setting.startswith("CODE_SIGN_ENTITLEMENTS"):
                    if value:
                        file = source_path(folder / value)
                        require(isinstance(plistlib.loads(file.read_bytes()), dict), "Malformed property list")
        require(target_configs == {"Provisional27", "Release27_2"}, "Build settings missing")
        configs |= target_configs
    require(counts.keys() == targets.keys(), "Missing Xcode targets")

    schemes = sorted((bundle / "xcshareddata/xcschemes").glob("*.xcscheme"))
    require(len(schemes) == (1 if folder == MAC else 3), "Shared schemes missing")
    for file in schemes:
        scheme = ET.parse(file)
        references = scheme.findall(".//BuildableReference")
        require(references, "No buildable in scheme")
        for ref in references:
            target = ref.attrib["BlueprintIdentifier"]
            require(target in main["targets"] and objects[target]["name"] == ref.attrib["BlueprintName"],
                    "Scheme changed its target")
        for action in scheme.findall(".//*[@buildConfiguration]"):
            require(action.attrib["buildConfiguration"] in configs, "Missing build configuration")
    return {"targetMembership": counts, "schemes": len(schemes), "localPackages": len(packages)}


def parse(paths: set[Path], platform: str) -> int:
    require(paths, "No sources to parse")
    for config, sdk in [(["-D", "DEBUG", "-D", "PROVISIONAL_27"], "27.0"), ([], "27.2")]:
        target = "arm64-apple-" + platform + sdk + ("-simulator" if platform == "ios" else "")
        subprocess.run(["swiftc", "-frontend", "-parse", "-target", target, "-swift-version", "6",
                        *config, *sorted(paths)], cwd=ROOT, check=True, timeout=120)
    return len(paths)


def validate():
    shared = set((ROOT / "apps/shared").rglob("*.swift"))
    require(shared, "Missing personal playlist presentation model")
    ios = set(IOS.rglob("*.swift")) | shared
    widgets = set((IOS / "Extensions/Widgets").rglob("*.swift"))
    ui_tests = set((IOS / "Tests").rglob("*.swift"))
    mac_app = set((MAC / "Sources").rglob("*.swift")) | shared
    mac = set(MAC.rglob("*.swift")) | shared
    results = {
        "ios": project(ROOT, {"RevAMPed": ios - widgets - ui_tests,
                              "RevAMPedWidgets": widgets, "RevAMPedUITests": ui_tests}),
        "macos": project(MAC, {"RevAMPedMac": mac_app}),
    }
    require(widgets and ui_tests and mac_app, "Expected native products")
    for platform, group, sources in [("ios", IOS, ios), ("macos", MAC, mac)]:
        fixtures = set(group.rglob("*.swift.fixture"))
        results[platform]["parsedSwift"] = parse(sources, platform)
        results[platform]["parsedFixtures"] = parse(fixtures, platform)
    shared = {}
    for package in sorted((ROOT / "packages").glob("*/Package.swift")):
        package_sources = {p for folder in ["Sources", "Tests"] for p in (package.parent / folder).rglob("*.swift")}
        for platform in ["ios", "macos"]:
            shared[package.parent.name] = parse(package_sources, platform)
    results["sharedSwift"] = shared
    results["modes"] = ["Provisional27", "Release27_2"]
    results["scope"] = "Project membership and Swift syntax only. Apple SDK type checking and execution remain open."
    return results


if __name__ == "__main__":
    print(json.dumps(validate(), sort_keys=True))
