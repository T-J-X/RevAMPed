# Private source review and signing

**Status · Development only.** The canonical branch is `T-J-X/RevAMPed:main`. The initial signed recovery commit was `a759ed2b3982769c7c564c2ddea07e8eef76a6b0` with tree `310673653a831870d1bc3a1471d1aed20ea21520`. The signed merge `4003ef1a0d1b1b49120448783671d6f490e343ae` contains the C69 tree `805915e0e15b5cb71603464f584be37a0757bfa5`. Treat the import record as provenance for the original material.

The signed integration checkpoint `e89904dc77a387e0ddd2ae2d2ac426b9249cb0bc` has tree `e48805c633a5fe7b970c3585782a7533a680f181`. PR #3 integrated the exact C81 tree `f5b5a7a118f78c463aa8311129a3ef8feccb1b13` on top of signed README refresh `3d6d4f3d91f3db9786038cc07c4367a4b5683d38`; only `README.md` differs from C81. The original signed C81 commit `3e7e668f295d2d94ad864aee6aad1eb6e054ab3f` is a separate historical record, not a parent of main. Verify that exact commit is retained by `archive/revamped-c81-partial-20261228` before retiring its review ref. Never replay an already-integrated cumulative patch. Use the [work queue](../POLISH_WORK_QUEUE.md) for next tasks, preserving any later unmerged work separately. A candidate is a local index tree until the owner signs it.

C81's existing synthetic evidence is **partial**: 1,119 portable Swift tests and 133 domain tests passed, together with the inert Apple adapter checks. Strict reference codecs still fail 15 direct-seek and three forward-only cases. The sample-from-origin alternative passed covered synthetic cases only with the same authorized seekable original; it does not qualify the failing pipe cases or native output. No release, actual library, device playback, native Apple build or distribution is qualified by this evidence.

## Check the source export

On a Linux cloud host, run from the Git root with the candidate staged in an isolated index or worktree. Keep the export in an empty, private directory outside the checkout. Run its own inspectors so the signed parent need not contain the candidate scripts. The inventory uses `os.fwalk`. When applying a review package, start with the isolated replay below.

```bash
set -euo pipefail
umask 077
git diff --cached --check
git write-tree
export_root="$(mktemp -d)"
git -c core.autocrlf=false checkout-index -a --prefix="$export_root/"
python3 -B "$export_root/scripts/verify-release-inputs.py" "$export_root"
python3 -B "$export_root/tests/verify-release-inputs.py"
```

The [inspector](../../scripts/verify-release-inputs.py) checks the original import manifest, preserved artwork, source inventory and banned inputs. Use `--verify-import` only on a fresh export of the initial signed commit. Check the current candidate independently against the private [Linux wave](README.md), [Windows](WINDOWS_REVIEW.md) and [Android](ANDROID_REVIEW.md) outputs. Set the four directory variables below to those separate runs. Use `inventory` for the prior passing `revamped.source-inputs.v2` receipt from that package. Omit only `--match` when creating the initial inventory.

```bash
python3 -B "$export_root/scripts/verify-release-inputs.py" "$export_root" \
  --match "$inventory" --cloud "$wave/receipt.json" --windows-inputs "$windows/sources.sha256" \
  --android-offline "$offline/receipt.json" --android-connected "$connected/receipt.json" \
  --require-current
```

A match establishes source identity. Inspect the actual test results, failed controls and missing prerequisites separately. Never include build products, private logs, media, credentials, machine settings or the recovery archive in a patch. Any executable input change needs affected checks rerun. Recheck the complete export for documentation changes too.

## Evidence and owner handoff

Record each case with UTC, wave ID, exact parent and candidate tree, command, exit status, input and result digests, target and runtime, synthetic fixture, expected and observed result, and open gate. Preserve failed waves. Use PASS, FAILED, BLOCKED or NOT RUN per observation. Use PARTIAL for an aggregate with open gates. For UI add entry point, device class, size, appearance, text scale, accessibility, motion and power settings. Use opaque case identifiers. Exclude personal listening data, identities, raw requests, paths, PINs, tokens and private captures.

1. Save outstanding tracked edits, reviewed new source paths and useful test receipts separately from generated output. Read the current verified GitHub head, branches and open reviews. Compare tree IDs before replaying a previous patch. If it is already integrated, generate only the remaining delta. Reconcile if the signed base changed. Review the exact staged paths and full diff including binary and mode changes.
2. Export the patch with `git diff --cached --binary --full-index --unified=1 --no-ext-diff --no-textconv --no-renames --no-color "$parent"`. Record SHA-256, parent, tree and target branch outside the patch. Include the passing inventory plus the four platform input records above. Bind the files with a package digest.
3. Send the private package to Dot for owner-local GPG signing. The owner checks the current parent and the signed commit's tree and signature. Continue independent work on clearly based checkpoints. This review authorizes no remote writes or distribution.

## Replay before signing

Use a separate clean checkout at the verified parent. Check the package digest against the sender's independent message. Review its source and set `parent`, `patch` (absolute path), `patch_sha256` and `candidate_tree` from the verified record. Run in a fresh shell. A mismatch stops the handoff.

```bash
set -euo pipefail
umask 077
review_dir="$(mktemp -d)"
export GIT_INDEX_FILE="$review_dir/index"
test "$(git rev-parse HEAD)" = "$parent"
test "$(sha256sum < "$patch" | cut -d' ' -f1)" = "$patch_sha256"
git read-tree "$parent"
git apply --cached --check --whitespace=error-all -- "$patch"
git apply --cached --whitespace=error-all -- "$patch"
git diff --cached --check "$parent"
test "$(git write-tree)" = "$candidate_tree"
```

The Git tree covers file modes. Keep the same temporary index for the export and input checks above. Confirm byte content and executable bits in that export. The `--require-current` flag checks Windows and both Android variants. The `--cloud` and `--match` options separately bind the Linux inputs and full file inventory. Close the temporary shell after review. No branch or working file changes are needed for replay.

## Release gates

Native Apple builds, Apple audio output, protected Home, entitlement-approved CarPlay, physical Android and Windows runtime tests, provider permissions and the [codec gaps](CODECS.md) remain open. Run [design checks](DESIGN_REVIEW.md) on the actual surfaces. An offline synthetic study does not establish an authorized provider download. Keep optional provider integrations unavailable until current official terms and playback rights support them.
