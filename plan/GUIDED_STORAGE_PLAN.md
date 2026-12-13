# Guided storage decisions

## Product goal

Offload should lead users through a short set of ready-to-review recommendations. It should identify likely actions, explain why each item fits, prepare a proposed plan and make the result clear after approval. Users should not need to invent a folder taxonomy or inspect every file manually.

Recommendations are advisory. The user chooses whether a plan is applied. An approval applies only to the reviewed plan and its listed items.

## Guided home screen

After a local scan and Drive catalog refresh, show three work areas with a prominent next action:

1. **Move to Drive** for likely archive candidates found on this Mac.
2. **Organize Drive** for a proposed folder structure and moves for Drive content Offload can inspect.
3. **Review local versions** for files to keep, archive first or consider moving to Trash.

Each area shows a count, total bytes where meaningful, confidence and a short explanation. Lead with the highest-value action, such as “Review 8 inactive projects · 24.6 GB”. Offer “Why these items?” and “Review plan”. Preselect only high-confidence recommendations. Low-confidence items require review.

Group files by project or media collection. Users can approve a clear group or expand it to inspect individual files. Surface exceptions before the approval control.

## 1. Move local content to Drive

Use local scan results, project associations, current archive records, verification receipts, user pins and explicit rules. Consider size, modification history, project status, local-only state, dependencies, verified cloud copies and storage pressure. Treat access time as a weak filesystem signal, not proof that a person opened a file.

For each candidate show its name and path, size, file count, last modification date, inferred project, dependency status, local/cloud state, confidence, proposed Drive destination and a specific reason. A recommendation should be actionable, for example “Completed FL Studio project, unchanged for 142 days, 6.2 GB. Its Drive copy was verified on [date]. Keep this local copy or review it separately for Trash.”

Preserve project folder structure and filenames. Use the Offload structure for music projects, media, documents, downloads and archives. Let users change a destination before transfer. Uploading and verifying a Drive copy never removes the local source. When dependencies are uncertain, recommend backup-only and keep the project local.

## 2. Analyze and organize Google Drive

### Access and scope

The current OAuth flow requests `drive.file`. Google limits this scope to files created by the app or explicitly opened/shared with it. It cannot inventory arbitrary existing Drive content. Disclose this limit and mark the current catalog as partial.

For whole-Drive metadata inventory, evaluate `drive.metadata.readonly`. For reading all Drive content, evaluate `drive.readonly`. For modifying arbitrary existing Drive items, evaluate `drive`. These scopes are restricted by Google. Do not add them silently to the existing consent request. Provide a separate, user-initiated authorization path only after its features, scope justification and Google review are ready.

Until broader access is granted, analyze only Offload-managed files and items explicitly shared through an approved Drive Picker flow. Never imply that a partial catalog covers all of Drive.

### Proposed structure

Inventory names, MIME types, parents, modification dates, sizes, existing Offload manifest associations and version evidence. Suggest a configurable structure such as:

- Music Production / Artists / Projects / Released Projects / Unreleased Projects
- Personal Media / Photos / Videos / Screen Recordings / Audio
- Documents
- Downloads
- Other Archives
- _Recovery_Manifests_

Use reliable capture dates for personal media. Otherwise use creation or modification dates and label the fallback. Preserve filenames and the internal hierarchy of DAW project folders. Do not rearrange project files internally based on guesses about relative references.

### Preview and apply

Show a tree comparison before changes. For each proposed move show current parent, proposed parent, reason, capability and any conflict. The user can accept the high-confidence plan, deselect groups or change destinations. Name conflicts, shared-drive restrictions, shortcuts and ambiguous ownership need review.

After approval, recheck each item's current parent, permissions and identity. Move selected items using Drive metadata operations that preserve file IDs and content. Journal original parents and operation results. A multi-file plan is a sequence of API operations, so show partial completion and offer resume or reversal of completed moves where permissions allow. Provide undo by restoring each recorded parent when safe.

The approval summary states the number of items and destinations. State that file contents remain unchanged. No plan includes remote deletion or trashing.

## 3. Keep, archive or review local project versions

Provide a project-centric **Keep Local / Archive First / Review for Trash / Needs Review** list. For FL Studio, group FLP sessions and nearby backups by folder. Show names, dates, sizes, cloud verification and visible asset associations. Explain the evidence for calling an item an older version.

Suggested decisions:

- **Keep Local** for pinned or recently changed projects, active sessions, unresolved dependencies, missing/unverified cloud content, and the best-known current editable session.
- **Archive First** for inactive or completed projects without a verified cloud copy. Back up the complete reviewed folder, verify all files and the manifest, then return to the local review.
- **Review for Trash** for likely redundant older FLP revisions or duplicate backups only when a newer version is identified, the project is inactive, dependencies are understood and a recoverable copy is verified.
- **Needs Review** for conflicting dates, unclear “final” labels, alternate takes, missing samples, unsupported project parsing or low confidence.

Age or a filename containing “backup” is never enough by itself to recommend removal. Keep at least one editable project version and user-pinned versions. Do not infer that renders, stems, takes, presets, samples or plugin assets are replaceable from their names.

Before local removal, show each path, project, proposed retained version, verified backup, estimated space and reason. The user may accept a batch or deselect items. Revalidate identity, hash, open/protected status and project links immediately before action. Move eligible files to macOS Trash only. Never permanently delete or empty Trash. If evidence changed, skip the item and explain why. Treat a project as a unit if member-level removal could break it.

This is a proposed future feature. Local cleanup remains disabled until implementation and destructive-operation tests meet the safety gate in [ARCHITECTURE.md](ARCHITECTURE.md).

## Plan states and controls

Recommendation states are `proposed`, `reviewed`, `approved`, `applying` and `completed`, with `needs_review`, `partial`, `failed` and `undone` outcomes. Persist the exact inventory snapshot, selected identities, destinations, evidence and approval time. If inventory or permissions change after review, mark affected rows stale and ask the user to refresh that part.

Each plan offers **Review**, **Apply selected** and **Cancel**. After a Drive organization plan applies, offer **Undo** where the recorded parents can still be restored. Use the existing transfer queue for archive progress. Local Trash needs a separate confirmation from Drive organization. Report partial completion accurately.

## Action-first recommendations and creator operations

For the requested direct actions, batch selection, Music Project automation, Media Library backup, installer review, and transfer rates, use [CREATOR_WORKFLOWS_AND_ACTIONS.md](CREATOR_WORKFLOWS_AND_ACTIONS.md). A recommendation must name its proposed operation and show the matching button; reserve generic **Review** for cases where evidence, destination or a destructive decision truly needs review. Restore to a trusted recorded original path when it is available, with a conflict check before writing.

## Implementation phases and acceptance criteria

### A. Recommendation inbox

Connect scan/index results, project groups and cloud verification to the three areas. Generate deterministic explanations and confidence. Make the next action clear and leave low-confidence items unselected.

Acceptance tests cover active, inactive, pinned, unverified, incomplete and completed projects. Identical input snapshots produce identical recommendations.

### B. Drive inventory and preview

Disclose partial inventory under `drive.file`, support approved Picker grants, and design a separate broader-scope path for whole-Drive inventory. Generate an editable target tree and detect collisions, shared items and unsupported entries.

Acceptance tests prove that files outside the authorized scope are not presented as inspected, the UI labels catalog completeness accurately, and preview generation makes no Drive writes.

### C. Reversible Drive organization

Add an operation journal, per-file revalidation, ordered moves, resume, partial-failure reporting and undo using recorded previous parents.

Mock tests cover permission loss, concurrent user moves, duplicate names, partial application, resume and undo. Drive IDs and file contents remain unchanged. No remote delete operation exists.

### D. Local version review and safe Trash

Add grouped version evidence, batch review, archive-first flow and native Trash for individually eligible candidates.

Age-only or name-only evidence never enables Trash. Active, pinned, dependency-incomplete, unverified or changed files are blocked. Tests cover approval, revalidation, Trash recovery and interruption. Empty Trash is not implemented.

## Google scope references

Google documents `drive.file` as applying to files used with the app, while broad Drive and metadata scopes are restricted. Whole-Drive analysis therefore requires a deliberate OAuth and verification decision. [Drive API scopes](https://developers.google.com/workspace/drive/api/guides/api-specific-auth) · [OAuth scope classifications](https://developers.google.com/identity/protocols/oauth2/scopes) · [Google restricted-scope requirements](https://support.google.com/cloud/answer/13464321?hl=en)
