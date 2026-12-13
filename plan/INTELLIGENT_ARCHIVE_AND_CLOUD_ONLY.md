# Intelligent project archive and cloud-only library

**Planning baseline:** `57805f7` plus the local scanner and SwiftUI build fixes. This is a feature plan and acceptance contract, not an implementation or live Drive result. It extends [Next Implementation](NEXT_IMPLEMENTATION.md), [UI acceptance](UI_ACCEPTANCE.md), [Music Projects](UI_SCREENS.md), and the existing archive/restore workflow. Keep remote deletion and automatic local cleanup out of scope.

## Local implementation status

Revision review and complete-folder archive confirmation use the existing account-specific transfer queue. A local project receipt binds the archive version to the reviewed tree and dependency warnings. The Drive recovery manifest remains portable. Virtual project records are separate from the scan index; signed-out views do not expose another account’s names or paths. Refresh Backups and use **Verify in Drive** when current evidence is unavailable.

The real Trash adapter and its two-step UI are excluded from normal builds. In a gated build a fresh folder selection, catalog refresh, live verification and unchanged local inventory are required. Unresolved required paths, hard links, active transfers, overlapping schedules, Keep on This Mac or any account pin block the operation. Uncertain moves require inspection, never automatic replay. A move invalidates prior scan totals; rescan to rebuild them. See the [tracker](IMPLEMENTATION_TRACKER.md) for tests and outstanding gates.

## User problems shown in the screenshots

1. Storage Explorer lists many similarly named FL Studio revisions one row at a time. A filename or nearby timestamp does not tell the user whether two files are byte-identical, which revisions belong together, what they should retain, or what can safely be archived.
2. Music Projects shows project groups and backup evidence, but gives no direct reviewed action to archive a project folder to Drive. After a verified archive, the user needs a separate local-space action and a persistent row that says the project is in Drive and is not on this Mac, with a way to restore it.
3. A previous duplicate-scan message can remain visible after changing pages. Status text must belong to the page or operation that produced it and expire or clear when that context ends.

## Product behavior

### 1 · Explain related versions and offer an action

- Add a **Review versions** group for likely revisions. Candidate grouping uses the same selected root, project/folder boundary, extension and a conservative normalized filename stem. Only parse separators and suffix forms covered by tests; do not use a fuzzy match across projects. Display the original names unchanged.
- Keep three evidence states distinct: **same name / likely revision** (metadata only), **content matches** (SHA-256 verified), and **different or not checked**. Equal size and nearby timestamps are never proof of equality.
- Order a family by modification date for chronology, label missing dates, and never call the newest item “final” or recommend an older item for deletion. Show member count, indexed bytes, project, scan time and backup/Drive verification for each member.
- Show an **Offload suggestion** with a plain reason and confidence such as “Review 14 project revisions · 1.4 GB indexed · none verified in Drive.” Confidence describes the evidence for review, not disposability or guaranteed space recovery.
- Provide **Review Archive…**, **Compare Contents**, and **Keep on This Mac** actions in the family and project inspector. The archive suggestion opens review; it does not upload or select files by itself. Exact duplicate detection remains a separate SHA-256 result and shows paths and hard links without collapsing project history.
- Clear or scope operation messages on page changes. Never leave a duplicate count such as “20,642 byte-identical groups” displayed as if it described Music Projects.

### 2 · Archive a whole project through review

- Add **Archive Project to Drive…** to each Music Projects card and its detail view. It starts the existing account-bound folder-backup review with the precise project folder as scope, then requires the existing explicit confirmation before enqueueing.
- Show the proposed root, exact included file and empty-directory list, skipped/unavailable entries, total logical bytes, destination and known dependency warnings. Do not infer the project’s dependency closure from file proximity or name similarity. Let the user choose a collected project folder if dependencies live elsewhere.
- Preserve relative paths and the existing recovery manifest. Use the existing resumable upload, content hash checks, remote verification, account-bound journal and restore path. Do not create a second upload queue or count uploaded bytes as verified bytes.
- When every included member has a complete manifest entry and verified remote digest, show **Archived · N/N files verified** with Drive location and date. Partial, interrupted, stale or account-mismatched work stays **Needs attention** and never qualifies for local removal.

### 3 · Offer local removal only after verified archive

- Present **Remove Local Copy…** as a separate, explicit action after archive verification. Do not attach it to Archive confirmation, run it in the background, or infer approval from a recommendation, pin, age, duplicate result or project completion marker.
- Before confirmation, re-scan and compare the selected project root identity, exact member paths, file identities, sizes, modification evidence and SHA-256 digests with the verified manifest. Any changed, added, missing, inaccessible, linked, unsupported or unverified member blocks removal and offers a fresh archive review.
- Show the exact local folder, included/omitted items, verified Drive destination, unresolved external samples/plugins, and that the action moves the local copy to macOS Trash. Require a second confirmation naming the project and number of files. Never permanently delete, empty Trash, remove a remote item or remove an item outside the reviewed scope.
- Recheck that the folder is still the same authorized root immediately before moving. Journal intent and observed outcome. Never retry an uncertain Trash move blindly. If the move or catalog update fails, keep a recoverable local state and show **Needs attention**; reconcile from disk and manifest on the next open.
- The action is enabled only for the exact unchanged scope whose full archive passed verification. A project with unresolved dependencies must show the warning in the confirmation and require an explicit “I understand this archive may not reopen without those items” acknowledgment, or keep the action disabled if any required local member is outside the verified archive. Never imply that plug-ins or licenses were backed up.

### 4 · Keep cloud-only projects visible and restorable

- Add an account-scoped **Cloud-only** project record to Music Projects after a successful local-to-Trash transition. Keep the display name, archived date, Drive version, verified file count/bytes, manifest identity, original relative paths and dependency warnings. Label it **In Google Drive · Not on this Mac**. Do not display it as a present local file or include it in local disk totals.
- Keep the record in Offload’s library when the local files are absent. It is a virtual library row, not a Finder placeholder and not a promise of File Provider hydration. Offer **Restore to This Mac…** and **Show in Drive** when available.
- Scope cloud-only records to the connected Google account. On sign-out, account change, offline state or unavailable catalog, retain the record as **Drive status unavailable**; do not silently show it as verified or allow removal based on cached status alone.
- Restore through the existing destination review and conflict rules. Restore into a new or explicitly selected empty folder by default; never overwrite or merge silently. Verify every downloaded member before publication, then reconcile the row to **Available locally · Drive backup verified**. A failed or partial restore leaves the cloud-only record and reports recovery state.
- If the user moves the trashed original back, detect matching file identities/content on rescan and reconcile to **Available locally** without creating a duplicate archive or claiming a new verification.

## Suggested implementation slices

| Slice | Deliverable | Exit condition |
| --- | --- | --- |
| A · revision families | Deterministic family model and exact-versus-likely labels | Similar-name FLP fixtures group only within their project; equal-size different files never become an exact duplicate; no member is labeled final or disposable. |
| B · review actions | Family summary, recommendation reasons, project-level Archive action | Every CTA opens a review with exact scope; cancel/back/page change queues no upload and leaves no stale status. |
| C · archive readiness | Bind full-folder manifest, account and source fingerprints to verification receipt | Only a complete, current, fully hash-verified remote archive can offer local removal. |
| D · guarded local removal | Separate confirmation, journaled move to macOS Trash, failure reconciliation | No permanent deletion; changed source, partial archive, wrong account, denied access, collision or journal uncertainty blocks or pauses the action. |
| E · cloud-only library and restore | Account-bound virtual project record and restore state reconciliation | Project remains visible as cloud-only after local removal; restore verifies the original tree and returns the project to local state without overwrite. |

Keep `OFFLOAD_LOCAL_CLEANUP`/the removal control unavailable in normal builds until slices C–E and the release gates below pass on the same revision. Do not enable Drive organization writes as a side effect. Do not request a broader OAuth scope for this feature; use the currently authorized backup workflow.

## Automated checks to add

- `RevisionFamilyTests`: timestamp and version suffix normalization; case and Unicode names; same folder versus sibling project; repeated session name; missing/invalid dates; same-size different bytes; exact duplicate hashes; hard links; changed file during comparison; deterministic order and cancellation.
- `ProjectArchiveReviewTests`: archive selection is the exact reviewed folder; skipped children and empty directories are explicit; dependency warnings survive the review; cancel, back, account switch and stale scan produce no transfer; no implicit member preselection.
- `ArchiveRemovalTests`: allow only complete verified manifest + unchanged source; reject partial upload, changed size/hash/identity, added/removed member, unresolved required member, wrong account, stale catalog, pin/evidence change, scope escape, active transfer, Trash denial and journal failure. Model crashes before/after move and reconcile without repeating it.
- `CloudOnlyLibraryTests`: account isolation; sign-out/offline/unavailable status; record persistence after restart; no local-byte contribution; local copy restored from Trash; duplicate archive prevention; restore success/failure/collision; publish only after all member hashes pass.
- Use a fake Trash adapter and in-memory Drive transport for automated tests. Tests must not delete real user files, empty Trash, contact a live Drive or alter OAuth scopes.

## Packaged and live acceptance

Use F6 plus a disposable Mac folder containing one FL Studio project, several timestamp-named `.flp` revisions, an exact duplicate, an equal-size different-content sample, an empty subfolder, a skipped/inaccessible item and an unresolved external sample. Keep the source inventory before and after each scenario.

1. Open Music Projects and Storage Explorer. Confirm revision-family group, exact content evidence, a clear archive reason and **Review Archive…**. Dates remain chronology only. Nothing uploads until confirmation.
2. Review the full project folder. Confirm exact members/paths and dependency warning. Cancel and verify no transfer exists. Repeat, confirm, interrupt/resume, then verify the remote manifest and each digest.
3. Confirm **Remove Local Copy…** appears only after complete verification. Change one source member and check that removal is blocked. Restore the original state, confirm the exact removal prompt, cancel once, then confirm on a disposable fixture. Verify files go to Trash, never permanent deletion.
4. Reopen Music Projects. The project must remain visible as **In Google Drive · Not on this Mac**, absent from local indexed totals, and recoverable from its account-specific manifest. Disconnect Drive and verify it becomes **Drive status unavailable**, not falsely verified.
5. Restore into a clean destination. Compare paths, empty directories, sizes and SHA-256 digests with the original. The project becomes locally available only after full restore verification. A collision or partial download must not remove the cloud-only record.
6. Verify local totals, search and navigation messages, VoiceOver, keyboard confirmation, Reduce Motion/Transparency, light/dark mode, two windows and stale scans. Confirm another project and every unrelated local file are unchanged.

## Release gates

- Unit and simulated service checks pass; `swift test`, release package and strict signature checks pass on macOS 15 and 26+ where available.
- Live round trip uses a disposable test folder and explicitly authorized test Drive. Record automated, packaged and live results separately. No personal project is a test fixture.
- Local removal stays disabled by default until archive verification, identity recheck, Trash behavior and crash recovery have passed. When enabled, it is per-project, user-confirmed and recoverable from Trash; there is no batch or automatic cleanup in this phase.
- Never expose an unreviewed delete/cleanup control, remote delete, “safe to delete” label, inferred final version, fake local placeholder, or unverified cloud-only status.
