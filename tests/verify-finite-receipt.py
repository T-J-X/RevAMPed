#!/usr/bin/env python3
"""Replay one synthetic cloud receipt and test the finite-session evidence checks."""
import argparse
from copy import deepcopy
import json
from pathlib import Path
import runpy

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("receipt", type=Path, help="receipt.json from an Apple adapter run")
    report = json.loads(parser.parse_args().receipt.read_bytes())
    stage, = [s for s in report["stages"] if s["stage"] == "adapters"]
    if report["fixtures"] != "synthetic" or stage["status"] != "PASS":
        raise ValueError("A passing synthetic adapter stage is required")
    check = runpy.run_path(str(ROOT / "scripts/verify-apple-adapters.py"))["verify_finite_receipts"]
    events = stage["facts"]["manualPCM"]
    sessions = stage["facts"]["manualSessionChecks"]
    replaced = stage["facts"]["replacedIncoming"]
    check(events, sessions, replaced)
    check(events, list(reversed(sessions)), replaced)
    rejected = 0

    def reject(journeys, custody, incoming):
        nonlocal rejected
        try:
            check(journeys, custody, incoming)
        except ValueError:
            rejected += 1
            return
        raise ValueError("Accepted an inconsistent finite-session receipt")

    facts = (events, sessions, replaced)
    for group, rows in enumerate(facts):
        for i, row in enumerate(rows):
            for key, value in row.items():
                changed = deepcopy(facts)
                target = changed[group][i]
                # Python normally treats true and 1 as equal. Replacing a
                # count with a flag must not certify a real measurement.
                if type(value) is bool:
                    target[key] = int(value)
                elif type(value) is int:
                    target[key] = bool(value) if value in (0, 1) else value + 1
                elif isinstance(value, list):
                    target[key] = [0] if not value else list(reversed(value))
                else:
                    target[key] = "unrecognized"
                reject(*changed)
            changed = deepcopy(facts)
            del changed[group][i]
            reject(*changed)
    reject(events, sessions[:-1] + sessions[:1], replaced)
    reject(events, sessions + sessions[:1], replaced)
    reject([*reversed(events)], sessions, replaced)
    reject(events, sessions, replaced + replaced)
    reject(events, sessions, [dict(replaced[0], split=4093)])
    print(f"PASS finite receipt, {rejected} inconsistent results rejected")


if __name__ == "__main__":
    main()
