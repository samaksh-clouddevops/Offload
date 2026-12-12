# Offload UI 2.0 — native macOS delivery plan

**Status: in progress, not released.** Guided planning baseline: `fcd7522`, macOS 15 minimum, Swift 6. Use the [combined roadmap](MASTER_ROADMAP.md) for delivery order and [tracker](IMPLEMENTATION_TRACKER.md) for evidence. UI-1 through UI-13 complement the [product roadmap](ROADMAP.md) and [Drive roadmap](../GoogleDriveSync.md).

Read this first for scope and sequence. Use [screen specifications](UI_SCREENS.md) for interaction decisions and [UI acceptance checks](UI_ACCEPTANCE.md) for evidence required before marking work complete.

## What users should be able to do

1. **Understand space.** From a selected disk or folder, identify what occupies space, what the scan missed and what is worth reviewing. Trace every number to its source.
2. **Inspect before acting.** Find a large item, preview it, see its project context and check whether an Offload backup exists without losing the search or selection.
3. **Back up with confidence.** Review the exact selection and account, confirm the upload, continue browsing and see when verification finishes.
4. **Recover without surprises.** Pick a version, see the exact destination and conflicts, then save or adopt a verified copy without replacing local work.

**Non-goals:** no deletion, cleanup controls, two-way mirroring, implicit enrollment, automatic restore, new cloud providers or permission expansion. No new persistence schema, transfer engine or third-party UI dependency is required for the first milestone. A verified copy is not permission to remove a file.

## Baseline and prerequisites

| Area | What exists at the baseline | What the redesign changes |
| --- | --- | --- |
| Window | [App.swift](../Sources/Offload/App.swift) owns the split view, navigation, search, sorting, selection, scanning and several screens. | Extract the shell first; give each window independent navigation and an optional inspector. |
| Files | Multiline rows, contextual actions, multi-selection, Finder reveal and Quick Look. | Move comparison into a sortable table and explanation into selection details. Preserve contextual actions. |
| Storage | Overview chart and category buttons, [Smart Storage](../Sources/Offload/StorageDashboard.swift) rankings, app survey and review estimates. | Separate physical disk capacity, indexed contents, verification evidence and estimated allocation. |
| Drive | [CloudLibrary](../Sources/Offload/CloudLibrary.swift) shares the queue, catalog, schedules, checks and pins across windows. | Present one account-aware browser and transfer center; do not create another queue. |
| Review | [BackupReview](../Sources/Offload/BackupReview.swift) and [RestoreReview](../Sources/Offload/RestoreReview.swift) coordinate confirmation. | Improve hierarchy, sizing and error recovery without bypassing either review. |

The [baseline macOS build](https://github.com/samaksh-clouddevops/Offload/actions/runs/48989389008) passed. That does **not** verify the packaged GUI's account continuity. The [existing handoff](README.md) records a Keychain read failure after a live round trip and an inconclusive full-tree comparison. Preserve those as separate issues.

- [ ] Before refactoring, reproduce a clean macOS build, record current interactions on synthetic data and capture baseline performance. See [baseline checks](UI_ACCEPTANCE.md#baseline-and-fixtures).
- [ ] Resolve or track the packaged-app account issue under product Phase 0. Local-only prototyping can proceed independently; do not sign off connected workflows until relaunch and packaged-update checks pass.
- [ ] Use the [architecture](ARCHITECTURE.md) and [verification plan](TEST_PLAN.md) as safety requirements. Stop and document missing core evidence instead of inventing UI state.

## Delivery order

Each row is a separately reviewable change. **M** means a focused screen or interaction; **L** spans multiple views or needs data, performance or integration work. These are relative sizes, not calendar promises. Dependencies are minimums; UI-13 checks apply from the first change.

| ID | Scope and priority | Requires | Deliverable and exit condition |
| --- | --- | --- | --- |
| UI-1 | Workspace · critical · M | Baseline | Group the sidebar, move page actions into a contextual toolbar, add status and inspector regions. All existing destinations remain reachable in two independent windows. |
| UI-2 | Explorer · critical · L | UI-1 | Native table, search, filters, selection, breadcrumbs and inspector. Keyboard, context menu and toolbar operate on the same visible selection. |
| UI-3 | Guided Overview · critical · L | UI-1, UI-2, Guided A | Show the highest-priority review, Recommendations inbox, capacity and indexed categories. Every drill-down reconciles to the snapshot. |
| UI-4 | Smart Storage · high · L | UI-2, UI-3 | Connect ranking and table to one breakdown; add treemap only after totals and accessible alternatives agree. |
| UI-5 | Backups · high · L | UI-2, account gate | Group versions by stable identity, expose account state, adapt backup and destination reviews. Complete a conflict-safe round trip. |
| UI-6 | Transfers · high · M | UI-1, UI-5 | One live activity indicator, queue, schedules, estimates and recovery actions. Relaunch and failed history writes cannot create duplicate work. |
| UI-7 | Music Projects · high · L | UI-2, UI-5 | Project summaries, member inspection and project review. Verified bytes and unknown external dependencies remain distinct. |
| UI-8 | Media Library · medium · L | UI-2 | Grid, list, lazy thumbnails and previews. Selection survives mode changes; unavailable media is not hydrated. |
| UI-9 | Duplicates and Installers · medium · M | UI-2 | Side-by-side comparison and evidence-based installer review. No destructive action or unsupported savings claim. |
| UI-10 | Commands and Settings · high · M | UI-1, UI-2 | Native menus, shortcut parity and working preferences. Basic commands ship with each earlier screen, not at the end. |
| UI-11 | Menu bar and notifications · optional · M | UI-6, UI-10 | Opt-in status companion and actionable, privacy-safe notifications; no additional background worker. |
| UI-12 | First run and identity · high · M | UI-1, UI-3, UI-10 | Skippable introduction, folder-first path, original icon and About window. Returning users retain preferences and grants. |
| UI-13 | Release review · critical · L | All included work | Repeat functional, accessibility, performance, account and packaging checks. Record blockers and deferred features explicitly. |

## First milestone: UI-1 to UI-3

Deliver a complete local journey before redesigning all pages: **Choose Folder → Overview → suggestion or category → Explorer → Quick Look → inspect → Back**. Start with read-only [recommendation groups](RECOMMENDATION_ENGINE.md) on the current Explorer. Review is not approval. Keep the existing confirmation sheet and a usable signed-out path. [Drive organization](DRIVE_ORGANIZATION.md) and Plan History are later features, not empty navigation destinations.

### Change 1 — Separate the shell without changing behavior

- [ ] Inventory `Workspace` state, command targets, sheet owners and scan cancellation. Capture how the current app restores a saved scope.
- [ ] Extract sidebar, toolbar and status views while keeping existing navigation tags and actions. Split the Overview and file browser out of the root view incrementally.
- [ ] Keep the currently selected scope, completed snapshot, search, filters, navigation history, selection, preview and inspector local to each window. Route menu actions to the focused window.
- [ ] Store presentation preferences separately from bookmarks. Restore valid widths and sort choices; fall back to defaults on corrupt or missing preferences.
- [ ] Verify two windows, sidebar visibility, toolbar overflow, switching pages during a scan and cancellation. No database or journal migration.

### Change 2 — Make Explorer the primary working surface

- [ ] Define a repeatable query from snapshot revision, root, search text, file filters and sort keys. Use stable entry IDs and a deterministic tie-breaker, not row positions.
- [ ] Move costly filtering and sorting out of repeated view rendering. Cancel superseded work and discard late results after a scope or snapshot change. Apply only the newest result on the main actor.
- [ ] Replace the Explorer list first. Keep the existing project, media and duplicate rows until their respective milestones. Add visible filter removal, zero-result recovery and column preferences.
- [ ] Add single- and multiple-selection inspector states. Reuse existing file actions, review sheets and account checks. Keep an explicit folder backup separate from selected-file backup.
- [ ] Check keyboard navigation, multi-select, resizing, failed access, selection changes during preview and performance at 100,000 entries.

### Change 3 — Connect Overview to Explorer

- [ ] Derive summaries once per completed snapshot and scope. Update verification figures separately on account, evidence, expiry or pin changes. Do not rescan on navigation.
- [ ] Add separate volume and indexed-content presentations, scan scope, exclusions, freshness and a short action list. Explain unavailable figures.
- [ ] Route each category or insight to an explicit Explorer filter or Smart Storage view. Back restores the prior route, filter set, scroll anchor and valid selection.
- [ ] Walk the complete local journey with keyboard and VoiceOver. Compare totals to fixtures before approving the milestone.

## Implementation boundaries

| Owner | Responsibility | Must not do |
| --- | --- | --- |
| App scenes and window shell | Focus, commands, navigation, sheet presentation, saved UI preferences | Initiate a second worker when opening another window or resetting layout |
| Feature views | Present immutable results, selection, reason text and locally scoped progress | Calculate backup validity from a filename, color, transfer percentage or timestamp alone |
| Shared `CloudLibrary` | Drive actions, current account presentation, recovery warnings, cross-window transfer state | Let stale account selections or pending sheets carry into a new account |
| `OffloadCore` | Scanning, identity, verification, restore planning and transfer policy | Depend on SwiftUI or let presentation options weaken existing checks |

Organize new files by feature under `Sources/Offload/` as code is extracted: `Workspace`, `Explorer`, `Overview`, `Analysis`, `Projects`, `Media`, `Cloud`, `Transfers`, `Settings` and `Onboarding`. Keep shared presentation pieces in `DesignSystem` only when reused. These are proposed folders, not new package targets. Preserve [Launcher.swift](../Sources/Offload/Launcher.swift) and its test path.

## Decisions and deferrals

- Use **Google Drive → Backups** as the proposed replacement for **Cloud Archive**. Retain the existing route identity and document the label change in Help. Use **Save Locally**, **Save As…** and **Keep Both** consistently.
- Start with observed scan locations. A sidebar location is not a grant. Multiple remembered roots, live volume discovery and saved searches require separate persistence and access decisions.
- Keep the table usable without media metadata, thumbnail generation, treemap or throughput estimates. Deliver those enhancements independently; never display sample numbers in production.
- Defer bandwidth limits, login items, automatic file monitoring and proprietary DAW parsing until separately implemented and tested. Do not add decorative, nonfunctional settings.
- Each change must be reversible without rewriting snapshots, recovery manifests, bookmarks or transfer journals. If a new presentation fails, retain the last working route and the same underlying safety checks.

## Handoff

For each ID, provide the affected screens, implementation diff, matching [acceptance cases](UI_ACCEPTANCE.md), sanitized screenshots or recordings, commands and results, and remaining gaps. Mark proposed, implemented, verified on macOS and verified with live Drive separately. A merged interface change alone is not evidence of a verified backup.