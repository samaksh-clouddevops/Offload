# Offload — next implementation plan

**Planning baseline:** `57805f7`. The latest commit delivered the A1 scan coverage and B1 project dependency models/tests; their packaged and live acceptance remains open. This plan extends the [product roadmap](ROADMAP.md); it does not replace the [UI delivery order](MASTER_ROADMAP.md) or mark any [release checks](UI_ACCEPTANCE.md) complete.

## New request · creator workflows and concrete actions

The seven requested improvements are specified in [Creator workflows, batch backup and direct actions](CREATOR_WORKFLOWS_AND_ACTIONS.md). Delivery order: transfer speed/profiling; durable project queue and multi-select; original-path restore; action-specific recommendations; media batch backup; opt-in automatic Music Project protection; then installer and other Trash actions after safety gates. Keep automatic backup opt-in and local removal separate from upload.

## New request · intelligent revisions and cloud-only projects

The implementation contract for the latest user request is [Intelligent archive and cloud-only library](INTELLIGENT_ARCHIVE_AND_CLOUD_ONLY.md). It addresses the revision-heavy FL Studio list and missing project archive action shown in the screenshots. Implement its slices A–E in order: explain version families; open an exact folder archive review; bind removal to a fully verified archive and unchanged source; maintain an account-scoped cloud-only library row; then add the separately confirmed, Trash-only local removal and restore state.

**Do not offer local removal from the current build.** A backup suggestion, matching name, timestamp, duplicate hash or upload reaching 100% is insufficient. Keep cleanup gated until C–E and the release checks in that plan pass.

## Local handoff — A1 and B1

- [ScanCoverage](../Sources/OffloadCore/ScanCoverage.swift) and [tests](../Tests/OffloadCoreTests/ScanCoverageTests.swift): record one outcome per observed item and finish the attempt once. Report a denied root as a failed attempt, not as a skipped child. A completed scan within policy is not proof that every location was inspected. Legacy totals have unknown coverage.
- [ProjectDependencyReview](../Sources/OffloadCore/ProjectDependency.swift) and [tests](../Tests/OffloadCoreTests/ProjectDependencyTests.swift): supply entries, declarations and exact path checks from the same selected project and generation. A missing reference requires a confirmed absence and coverage within policy. A metadata change is a review signal, not a content hash. Plugin availability remains unverified.
- These are isolated core models. Enumeration, persistence, project UI and backup approvals are unchanged. Before A2/B2 integration run `swift test --filter 'scanCoverage|projectDependency'` on the repaired macOS revision, followed by the full suite.
- Windows validation: Swift 6 parsed 59 source/test files. The focused SwiftPM command exited 1 at `Could not initialize build system` before tests ran. A separate executable compiled the two models and their test files with the existing `Entry` and `Snapshot` definitions in one module. Swift Testing passed all 12 tests (5 scan, 7 project; exit 0). This did not build the macOS package.

## Next implementation order

| Order | Work | Exit condition |
| --- | --- | --- |
| 1 | A2 · publish scan coverage and root identity | Restart, replacement volume, skipped paths, cancellation and concurrent windows retain correct scope and coverage. |
| 2 | New A/B · version families and intelligent archive review | Similar revisions are explained without calling them exact duplicates or selecting a final copy; review cancellation creates no upload. |
| 3 | B2 · dependency-aware whole-project review | Exact project scope and unresolved dependencies remain visible through backup approval. |
| 4 | New C · manifest-bound archive readiness | Only a complete, digest-verified, current archive can expose the separately labeled local-removal review. |
| 5 | New D/E · cloud-only record, Trash transition and restore | Account-scoped row survives restart/offline state; removal is explicit and recoverable; restore is complete and verified. |
| 6 | C/D · duplicate review history and index freshness | Revalidate persistent duplicate decisions and reconcile incremental scans against a full scan. |
| 7 | Product release | Run [UI acceptance](UI_ACCEPTANCE.md) and [core tests](TEST_PLAN.md) on the same packaged revision. |

## A — trustworthy scans (product phase 1)

Today [Scanner and Index](../Sources/OffloadCore/Index.swift) group files in memory and store one JSON snapshot per root path in SQLite. A single skipped count cannot explain coverage. [App.swift](../Sources/Offload/App.swift) loads the saved snapshot and starts scans per window.

### A1 · first reviewable change

1. Add a small, UI-independent coverage model in a new `Sources/OffloadCore/ScanCoverage.swift` and tests in `Tests/OffloadCoreTests/ScanCoverageTests.swift`. Do not change the database, enumeration or existing snapshot format in this change.
2. Feed the model synthetic outcomes: indexed file, policy exclusion, link, provider placeholder, denied access and unreadable metadata. Count each reported outcome once. Count a skipped directory as one location, **not** an estimate of its descendants. Never invent counts for entries the enumerator hides.
3. Separate completion from coverage: finished within policy, finished with access gaps, or unknown (legacy). Cancelled and failed attempts are not new snapshots. Expose only aggregate counts and safe reasons in diagnostics.
4. Test an empty readable root, excluded-only tree, denied child, unreadable root, cancellation and legacy data. For four indexed files totaling 1,000 bytes plus one denied child, expect 1,000 **indexed** bytes and a coverage warning, not a whole-disk percentage. Run `swift test --filter ScanCoverage` on macOS.

### A2 · connect the scanner and saved results

- Record outcomes at enumeration boundaries without changing exclusions, following links or downloading placeholders. Distinguish a failed root from a readable but empty folder. Keep progress cancellable through grouping and before publication.
- Associate each run with root and volume identity, scan policy revision and a generation. A path alone cannot identify a remounted volume. Keep a single publisher per root across windows; reject late results from superseded runs.
- Preserve the current snapshot payload initially. Add versioned metadata transactionally; load old snapshots as historical with unknown coverage until an authorized rescan. Never infer old identity from a new disk at the same path. A failed migration must leave the old database readable.
- Commit snapshot and metadata together. On cancellation before commit, denied root or storage failure, retain the last published result. After commit, show the committed result. Label partial coverage, invalidate affected reviews and require fresh evidence before approval.
- Show scope, date, indexed count, skipped reasons and **Rescan** in the scan summary. Do not equate unindexed paths with missing files. Distinguish logical and allocated bytes; neither guarantees reclaimable space.

**Exit:** Exercise the same path on a replacement volume, two windows completing out of order, cancellation, a failed write, restart and a successful retry. Compare counts and grouping with a fresh scan. Use F2 and F5 from [UI acceptance](UI_ACCEPTANCE.md); measure real enumeration separately from the 100,000-entry in-memory fixture. Profile before replacing the snapshot storage model.

## B — music project readiness (product phase 3)

[ProjectReview](../Sources/OffloadCore/StorageDecisions.swift) already summarizes sessions and indexed assets. Being in the same folder is not proof that a session references a sample. A verified upload is not proof that a project can open on another Mac.

### B1 · evidence before automation

- Define a separate `ProjectDependency` model and `ProjectDependencyTests` using synthetic FL Studio, Ableton Live, Logic Pro and generic folder examples. Record project identity, evidence source, relative reference or user-supplied label, resolution and the scan generation checked.
- Separate **indexed nearby** from **declared by user**. For declared items distinguish present, missing in a fully checked location, inaccessible, outside scope and ambiguous. Never search another volume or read an external path without a separate user selection. A partial scan cannot establish absence.
- Test two samples with the same name, an external library, an unavailable plugin, a missing declared file, a changed sample and a project with no declarations. Never infer full dependency coverage, even when every declared file is present.

### B2 · review and consolidation

1. In Music Projects, show **Backup verification** and **Dependency review** separately. List unresolved items and explain how to collect assets using the user's music application. Do not rewrite session files or copy external assets automatically.
2. Let the user choose the collected folder, rescan it and compare against the checklist. Scope changes require new evidence. Preserve unresolved warnings and allow review of the folder as-is without calling it complete.
3. Hand the chosen folder to the existing backup review. Make the included boundary explicit; never append external items or reuse a prior approval. Keep project notes local and separate from recovery manifests.

**Exit:** With fixture F6, an exact audio duplicate does not resolve an ambiguous reference. Restore a simulated backup to a new folder and compare the included tree. A verified restore still shows unresolved external dependencies. No proprietary parser or guaranteed playback is claimed.

## C — duplicate review history (product phase 4)

Extend `DuplicateDetector.groups` rather than adding another hashing engine. It already uses a size prefilter, SHA-256 and distinct file identities.

- Show hard-linked paths separately from independent matching files. Show changed or unreadable candidates as unverified, not unique. Highlight pinned and project-related items.
- Save **Reviewed** or **Remind me later** locally against the root, digest and exact member identities. Revalidate before reusing a decision; a changed member, new copy or new dependency warning reopens the group. Never carry a decision to another disk by matching its path.
- Test equal-size different bytes, hard links, changes during hashing, cancellation, reopening after a rescan and an offline volume. No preferred copy, deletion control or guaranteed savings.

## D — keeping the index current (product phase 5)

1. Start with an optional macOS FSEvents watcher for an explicitly selected folder while Offload is open. Coalesce notifications into **Changes detected** and offer **Rescan**. Events are hints, not proof of file contents or permission to upload. Stop watching when disabled or access expires.
2. Add periodic full reconciliation for opted-in roots. Dropped events, an invalid checkpoint, root changes or uncertain scope require a full scan after validating access. Do not advance a checkpoint past changes not represented by the published snapshot.
3. Only then rescan affected subtrees. Recompute project ancestry and affected totals; publish one new generation. Invalidate stale selections, evidence and pending reviews. Fall back to a full scan whenever equivalence is uncertain.

**Exit:** Replay create, rename, move, external removal, nested session changes, sleep/wake, event loss and restart. Compare paths, identities, sizes, categories, project groups and coverage against a full scan of the same settled tree. An event alone never queues a transfer.

## E — scheduled transfer preferences (product phase 5)

- Keep current schedule intervals and queue ownership. Start with a pure decision table for optional **Wait on expensive networks** and **Wait on battery** settings. Defaults preserve current behavior. Explain an unavailable signal when a chosen restriction cannot be evaluated.
- Apply restrictions to new scheduled dispatches only. Show the waiting reason and next check. Do not override manual pause, cancellation, account checks, source grants or destination review. Manual actions remain explicit; do not create a second scheduler.
- Test simulated network and power changes, sleep/wake, missed intervals, pause, restart and account changes. At most one eligible job is queued on recovery. Defer in-flight throttling until resumable transfer behavior has been validated.

## Separate decisions and handoff

- **Google Picker:** An approved hosted selection page and its operator are still needed. Follow the [existing selection contract](DRIVE_ORGANIZATION.md). Keep current authorized links and result import usable without the page. Picker work does not authorize Drive moves or broader permissions.
- **Not included:** automatic cleanup, Trash, remote deletion, new background agents or enabling live organization writes. No new package or service is needed for A1 or B1.
- **For each change:** record the revision, fixture, exact test command and result, untested cases and follow-up owner. Use disposable trees and simulated services. Run focused tests, then `swift test` and the applicable [core](TEST_PLAN.md) and [packaged](UI_ACCEPTANCE.md) checks on macOS. Keep live results separate from simulations.
