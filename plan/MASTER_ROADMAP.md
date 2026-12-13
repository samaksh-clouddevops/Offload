# Offload — combined implementation order

Use this as the sequence across [product phases](ROADMAP.md), [UI work packages](UIUX.md) and [guided storage A–D](GUIDED_STORAGE_PLAN.md). Numbers below indicate order, not completion. [Implementation status](IMPLEMENTATION_TRACKER.md) records evidence separately.

| Order | Work | Exit condition |
| --- | --- | --- |
| 0 | Product 0 · packaged account continuity, scan baseline | Confirm packaged relaunch and upgrade. This blocks connected sign-off, not local prototypes. |
| 1–2 | UI-1/2 · shell and Explorer | Independent windows, exact visible selection, accessible table, preview and inspector. |
| 3–4 | Guided A + UI-3 · [rules](RECOMMENDATION_ENGINE.md), Overview and inbox | Reproduce each suggestion from its snapshot. Reach the exact files without uploading. A read-only slice may use the existing Explorer before table work finishes. |
| 5 | UI-4 · Smart Storage | Drill-down reconciles logical bytes; no estimate implies immediate savings. |
| 6 | UI-5/6 · reviewed backup and transfer recovery | Existing account-bound review and queue handle all uploads. Test interruption and restore. |
| 7 | UI-7 + review-only D · music projects | Related sessions are visible without guessing revision lineage, dependency closure or disposability. |
| 8 | Guided B · [Drive preview](DRIVE_ORGANIZATION.md) | Show authorized scope and exceptions, no writes. |
| 9 | Guided C · reversible operations | Approvals, conflict detection, interruption, partial recovery and safe undo pass before enabling writes. |
| 10–11 | UI-8/9 and UI-10–12 | Media, comparisons, commands, Settings and onboarding. Basic commands and accessibility accompany every earlier change. |
| 12 | Product 6 · [creator workflows](CREATOR_WORKFLOWS_AND_ACTIONS.md) | Transfer speed is measured; projects can be queued and multi-selected; restore targets the trusted original path; media/project backup is visible and opt-in where automatic; every recommendation has a concrete action. |
| 13 | Product 6 · installer and local-space review | Move-to-Trash remains separate from backup, verifies each source, requires exact confirmation and passes recovery tests before the gate is enabled. |
| 14 | UI-13 · release | Apply [UI acceptance](UI_ACCEPTANCE.md) and [core gates](TEST_PLAN.md) with packaged evidence, including the completed Product 6 checks. |

**Not authorized by this sequence:** enabling local removal or remote deletion. Product 6 documents a future Trash-only proposal; it still needs a separate approval and must pass its safety gates. Changing a permission or enabling a cloud write is also a separate product decision.
