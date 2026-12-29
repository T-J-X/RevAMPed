# RevAMPed work and acceptance

The [production polish queue](docs/POLISH_WORK_QUEUE.md) is the single task board. Its opening section names the current base, review branch, owners and next checks. Use [AGENTS.md](AGENTS.md) for file ownership and [skills.md](skills.md) for the original project guidance.

| If you are picking up | Start here | Record |
| --- | --- | --- |
| Interrupted work | [Source review](docs/cloud/RELEASE_REVIEW.md) | Preserve edited paths and test receipts first. Compare the signed GitHub tree with the last exported tree before applying a delta. |
| Playback and queues | [Boundary evidence](docs/cloud/BOUNDARY_REVIEW.md) and [saved positions](docs/cloud/LIBRARY.md#pausing-during-a-seek) | Check the current occurrence, requested time and first delivered frame after cancellation, retry or [output loss](docs/cloud/MACOS.md#changing-the-queue-without-an-output). |
| Codec seeking | [Codec evidence](docs/cloud/CODECS.md#reproduce) | Run the [two-part transport checks](docs/cloud/CODECS.md#exact-transport-comparison). Run the [explicit routes](docs/cloud/CODECS.md#reference-routes-for-exact-seeking-and-delivery) separately. Preserve the raw verdicts. Compare native output with a sequential capture before qualifying a path. |
| Library and providers | [Connected Services](docs/cloud/CONNECTED_SERVICES.md) and [discovery](docs/cloud/DISCOVERY_REVIEW.md) | Use synthetic metadata. Confirm library scope, version, allowed action and offline eligibility separately. |
| Apple launchers | [Native acceptance](docs/TOOLCHAIN_BASELINE.md#native-acceptance-on-a-suitable-authorized-cloud-host) | Check launcher arguments on Linux. On an authorized Apple host record the exact scheme, simulator or Mac, executed tests and outstanding hardware checks. |
| Test and handoff | [Cloud commands](docs/cloud/README.md), [toolchain](docs/TOOLCHAIN_BASELINE.md) and [acceptance](docs/ACCEPTANCE.md) | Keep portable results and native evidence separate. Include failures, exact hashes and the owner signing target. |
