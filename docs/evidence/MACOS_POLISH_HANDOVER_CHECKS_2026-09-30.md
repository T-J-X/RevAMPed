# Mac production-polish handover verification

Prepared **2026-09-30**. Scope: documentation, project guidance and model/agent setup. No product source, credential, media or global permission/settings changes from this Mac handover.

| Check | Actual result and limit |
| --- | --- |
| Skill integrity | `python3 scripts/bootstrap_skills.py --check`: PASS, all 29 locked trees unchanged. |
| Documentation | `python3 scripts/validate_pack.py`: PASS, required documents, authored local links and skill checks. Required-document uniqueness and mailbox/work-packet links also checked. |
| Configuration | Python `tomllib` parsed project and both role files; model `gpt-6.1-sol`, effort `ultra`, project/role tier `fast`, stable Fast/multi-agent flags and matching subagent defaults confirmed. `codex features list` exits 0 with Fast/multi-agent enabled. This checks configuration, not an existing chat's selected model. |
| Independent review | Read-only Sol 6.1 / Ultra agent found queue write conflicts, competing registries, missing model preference in prompts and unconditional P02 restart. All four corrected in guidance/queue/prompts. |
| Cross-chat reconciliation | iOS owns its config/roles update and source/startup evidence; Mac owns main handover/guidance/queue. Acknowledgment is in [the mailbox](../MACOS_COORDINATION.md). No competing app builds or UI driver from Mac. |
| Fresh iOS evidence consumed | Verified retained log ending in 27 ArtworkKit tests/two suites PASS. Algorithm fixture evidence only; [iOS addendum](IOS_POLISH_HANDOVER_AUDIT_2026-09-30.md) records exact scope. |
| Sidebar chats | BLOCKED: this session exposes no native chat-creation/messaging/model-update tools. Two launch prompts/reusable roles are ready; delegated agents do not create sidebar chats. Existing chats were not switched by this session. |
| App/live/physical checks | NOT RUN by this Mac handover: app builds, UI/audio, Plex unlock/playback/mutations, physical routes/Lock Screen/CarPlay or release qualification. iOS delegated PP00 baseline has its own logs/reports and must not be inferred from this record. |

No release-completion claim. Resume through [the handover](../PRODUCTION_POLISH_HANDOVER.md) and [sole active queue](../POLISH_WORK_QUEUE.md), preserving reconciled leases. Use GPT-6.1 Sol / Ultra / Fast for new project work; check actual chat selections separately.
