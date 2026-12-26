# RevAMPed — handover/setup validation

Prepared **2026-09-30**. This records actual handover checks, not completion of the production feature contract.

| Check | Actual outcome and scope |
|---|---|
| Source preservation | Branch codex/ios-foundation has no commits; implementation is untracked. No product files, private credentials or user data were modified. Reuse this checkout until an intentional source checkpoint. |
| Skill integrity | `python3 scripts/bootstrap_skills.py --check`: PASS29 locked skill trees. No vendored edits or new installations. |
| Artwork refinement | `swift test --package-path packages/ArtworkKit`: PASS27 tests in two suites, including the interrupted gradient/tiny-speck fix. Log `artifacts/handover-artwork-tests.log`. |
| Fresh integrated builds | Current iOS and Mac Provisional27 builds PASS, exit 0, completed 2026-09-30 at 05:49:17 and 05:49:18 UTC. Isolated build products; iOS has two asset-catalog trait warnings, Mac no compiler warning/error. Logs and exact commands are in [the delegated startup](polish/ORCHESTRATOR_STARTUP_2026-09-30.md). No runtime/UI/audio/live Plex check or release 27.2 qualification is implied. |
| Current tool version | `codex --version`:0.148.0. `xcodebuild -version`:27.0 /27A5252f. This narrow query does not requalify SDK/runtime/signing/devices. |
| Project/role TOML | Parsed `.codex/config.toml` and the two underscore role files with Python tomllib; explicit gpt-6.1-sol, ultra and fast values and required role metadata PASS. Default subagent values match. No permission/global-settings change. |
| Enabled features | `codex features list` in the checkout: stable multi_agent=true and fast_mode=true. Fast is requested through service_tier=fast, documented as priority; account access/current GUI selection is not established by config parsing. |
| Documentation | `python3 scripts/validate_pack.py`: PASS: 27 required documents, 30 authored Markdown files, 29 locked skill trees, frontmatter and local links. Required current handover/startup/addendum documents are included. This is not app qualification. |
| Actual delegation | Root spawned polish_orchestrator with model gpt-6.1-sol / reasoningultra / fork none; it spawned polish_worker_pp00 with the same explicit settings. Available model metadata advertises priority service. Each has precise report/log ownership; no competing product writer or runtime driver. |
| User-owned sidebar chats | NOT CREATED: no callable create_thread/send_message/model-update tool in this session. Reusable roles/prompts and delegated agent threads are real; they do not create independent sidebar chats or change already-open composer selections. |

The root and two read-only audit agents reconciled current source rather than trusting the historical completion summaries. Findings and exact next checks are in [the source addendum](IOS_POLISH_HANDOVER_AUDIT_2026-09-30.md). The main cross-platform handover and [work queue](../POLISH_WORK_QUEUE.md) were consolidated with the simultaneously active Mac handover through the authorised file mailbox. A duplicate status file now redirects to that queue; duplicate role definitions were removed.

The delegated startup completed both bounded PP00 provisional builds with unique logs/reports. It did not enter profile credentials, launch UI/audio or mutate Plex. Read [the orchestrator report](polish/ORCHESTRATOR_STARTUP_2026-09-30.md) for exact outcomes and proposed next ownership leases, and [the worker baseline](polish/WORKER_BASELINE_2026-09-30.md) for unchanged selected source/build-input fingerprints and retained runnable products. This does not complete P00's runtime matrix or production polish.

Official documentation actually fetched/read for setup: [subagents](https://developers.openai.com/codex/multi-agent/), [configuration](https://developers.openai.com/codex/config-reference/), [models](https://developers.openai.com/codex/models/), [speed](https://developers.openai.com/codex/speed/). Current docs support GPT-6.1 Sol and model-supported Ultra reasoning, explicit Fast/priority selection and project-scoped custom role files. Local feature/TOML evidence is separate from model access and any unexposed chat-management capability.
