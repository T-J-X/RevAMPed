#!/usr/bin/env python3
"""Compare the private Drive snapshot and current source with the reviewed P04 tables.

The curated branch includes the file table, import manifest and queue body.
With --archive, separately verify all source and handoff bytes in the full
private recovery input. No network, checkout discovery or credentials are used.
"""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
HANDOFF = 'docs/polish/handoffs/P04-'
SOURCE = HANDOFF + 'INCOMING-NATIVE-DECODE-IMPLEMENTATION-2026-10-10.md'
READINESS = HANDOFF + 'CONTINUOUS-HOST-FIRST-SOURCE-READINESS-03-2026-10-10.md'
CORRECTION = HANDOFF + 'DECODER-TEST-COMPILER-CORRECTION04-INDEPENDENT-REVIEW-2026-10-10.md'
QUEUE = 'docs/POLISH_WORK_QUEUE.md'
TEST = 'packages/PlaybackKit/Tests/PlaybackKitTests/DecodedPCMSourceTests.swift'
ARCHIVE = '799d4d32b38cdb1ee16491aa5fe231d2fc289b8945fc8062dcd4466f745d0e1b'
DOCUMENTS = {
    SOURCE: (17714, '7bbf3f6b5bcf028c209fece46b415a0a5c20505796d3bbdca6cf7402d5146917'),
    QUEUE: (467931, '2d30518754f197cf494173b6c7acf69407347f05d12dc02644b8dc2fb3a9522c'),
    READINESS: (24455, '855b7a958686dd687e0c066cb146678c94355281579ab8c66c9c2d9414e52ac0'),
    CORRECTION: (2712, '69712508d2ade56922bcb916177d00a7bec2312a33f9f7814dd72a0c45782920')
}
# Existing cloud changes. These are reported separately and never counted
# as matches against the October source unless their bytes actually agree.
REVISED = {'PlaybackController.swift', 'PlaybackTransitionCoordinator.swift',
           'PreparedPCMWindow.swift', 'AudioDSP.h', 'AudioDSP.c'}


def verify(archive=None):
    def check(value, issue):
        if not value:
            raise ValueError(issue)

    evidence = {}
    table = (ROOT / 'contracts/decode-origin-v1.json').read_bytes()
    check(sha256(table).hexdigest() == '7fa053b839a49f958faa10e99e0333c4d9b02908e43b04ef8d3fbe0d5964ca7e',
          'decode table integrity')
    origin = json.loads(table)
    manifest = (ROOT / 'docs/import/source-manifest.json').read_bytes()
    check(sha256(manifest).hexdigest() == '828b5054dd6e1802bc6fb4af2e74efd4fc0ba5eb16efaac6c6c76b6bb25e36f2',
          'curated source manifest')
    originals = {item['target']: item for item in json.loads(manifest)['source_files']}
    for name, (size, digest) in DOCUMENTS.items():
        if name != QUEUE and not archive:
            continue  # The source import deliberately omitted the historical handoff directory.
        data = (ROOT / name).read_bytes() if name == QUEUE else archive.read(name)
        if name == QUEUE:
            # The cloud scope is inserted after the title and its lease history
            # follows the preserved October queue. Neither changes the old body.
            header = data.partition(b'\n\n')[0] + b'\n\n'
            start = data.index(b'Prepared 2026-09-30. This is the authoritative current assignment')
            data = header + data[start:start + size - len(header)]
        check(len(data) == size and sha256(data).hexdigest() == digest, 'handoff content')
        if archive:
            check(archive.read(name) == data, 'snapshot handoff')
        evidence[name] = data.decode('utf-8')
    freeze, ready, corrected = origin['freeze'], origin['ready'], origin['correction']
    if archive:
        # Check the receipt against the independent historic tables on the
        # full archive. Preserve the original and corrected test identities.
        check(freeze == [list(row) for row in re.findall(r'`(packages/PlaybackKit/[^`]+\.swift)` \| `([0-9a-f]{64})` \| (\d+)', evidence[SOURCE])], 'frozen table')
        check(ready == [list(row) for row in re.findall(r'`(Sources/[^`]+)` \| `([0-9a-f]{64})`', evidence[READINESS])], 'readiness table')
        check(corrected == [list(row) for row in re.findall(r'([0-9,]+) bytes, SHA-256 `([0-9a-f]{64})`', evidence[CORRECTION])], 'correction table')
    check(len(freeze) == 7 and len(ready) == 3, 'source table completeness')
    rows = {path: (digest, int(count), 'freeze03') for path, digest, count in freeze}
    check(len(rows) == 7, 'duplicate source path')
    check(len(corrected) == 2 and rows[TEST][:2] == (corrected[0][1], int(corrected[0][0].replace(',', ''))),
          'test correction predecessor')
    rows[TEST] = (corrected[1][1], int(corrected[1][0].replace(',', '')), 'correction04')
    for path, digest in ready:
        name = 'packages/PlaybackKit/' + path
        if name in rows:
            check(rows[name][0] == digest, 'conflicting readiness row')
        else:
            rows[name] = (digest, None, 'readiness03')
    check(len(rows) == 9, 'deduplicated source count')
    results = []
    deltas = []
    for name, (digest, size, origin) in sorted(rows.items()):
        check(originals[name]['sha256'] == digest and (not size or originals[name]['bytes'] == size),
              'curated source provenance')
        current = (ROOT / name).read_bytes()
        live = sha256(current).hexdigest()
        if archive:
            before = archive.read(name)
            check(sha256(before).hexdigest() == digest and (not size or len(before) == size), 'snapshot source')
        if Path(name).name == 'PreparedPlaybackAsset.swift' and live != digest:
            # The existing managed byte borrower now verifies a typed original
            # on its open descriptor. Admit only that exact argument addition.
            added = b'try await local.prepare(fileURL: url, expectedContent: claim.acquisition.expectedOriginal)'
            prior = b'try await local.prepare(fileURL: url)'
            check(current.count(added) == 1 and sha256(current.replace(added, prior)).hexdigest() == digest,
                  'unexpected change to prepared factory')
            deltas.append('managed-original-argument')
        elif name == TEST and live != digest:
            # Match the reviewed test in full, then reconstruct correction04.
            # Prefix matching alone also accepted inverted measurements.
            check(live == '7f4851ef518b97f098f62b7bd7c76baebfd46f6185cc0d82ce70fda8754d892d',
                  'unreviewed change to boundary measurement')
            lines = current.splitlines(keepends=True)
            del lines[49:51]
            del lines[25:28]
            check(sha256(b''.join(lines)).hexdigest() == digest,
                  'unexpected change to correction04')
            deltas.append('boundary-measurement-test')
        else:
            check(live == digest or Path(name).name in REVISED, 'unexpected edit to preserved source')
        results.append(dict(path=name, origin=origin, expectedSHA256=digest,
                            checkoutSHA256=live, identical=live == digest))
    return dict(schema=3, curatedSources=len(rows), checkedDeltas=sorted(deltas), snapshotVerified=bool(archive), archiveSHA256=ARCHIVE if archive else None,
                manifestFileAvailable=False, handoffs=len(evidence), freeze03Rows=len(freeze),
                reviewedTestReplacements=1, readinessRows=len(ready), files=results,
                nativeBuildVerified=False, routeActivated=False)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--archive', type=Path, help='Exact unedited private Drive-source.zip')
    args = parser.parse_args()
    if args.archive:
        with args.archive.open('rb') as handle:
            digest = sha256()
            for block in iter(lambda: handle.read(1024 * 1024), b''):
                digest.update(block)
            if digest.hexdigest() != ARCHIVE:
                raise SystemExit('Unrecognized archive')
            with ZipFile(handle) as snapshot:
                result = verify(snapshot)
    else:
        result = verify()
    print(json.dumps(result, indent=2, sort_keys=True))
