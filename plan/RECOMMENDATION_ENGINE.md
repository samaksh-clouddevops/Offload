# Guided A — recommendation rules

Recommendations explain a scan. They are not transfer requests, approvals or estimates of space freed. Keep local retention, backup evidence and review priority separate. A pinned project may still need a backup.

## Current review rules

- Use the completed snapshot, a supplied evaluation time, account-local checks and pins. No file reads, probing Drive or parsing display text. Use the scan date for age so reopening an old scan cannot turn recent files into older ones.
- Assign each indexed path once. A detected project takes precedence over file type. Group its indexed members together, including recent files. Group other Audio, Images and Video older than 90 days by immediate folder. Do not use access time. Exclude individually verified media from the backup review list.
- A known pin takes precedence over a backup suggestion. An unresolved pin or unreliable history prevents confident backup recommendations. A missing account or stale catalog never proves a file is local-only. Use the newest covering check, prefer uncertainty on a tie, require matching identity, size and modification date, and expire both local and remote evidence after 900 seconds.
- Group non-project documents and archives of at least 100 MiB unchanged for over 90 days separately from media. **Medium** means worth inspecting, not a confirmed missing backup. **Low** means partial evidence, ambiguous history or project association. **High** is reserved for keeping known pins local. No upload is preselected.
- Rank by action (review backup, archive first, needs review, keep local), then indexed logical bytes with stable path ties. Drill down to the exact indexed members, not an implicit recursive folder backup. Show scan time and skipped count. On scope or account change invalidate the view. No selection or approval is carried forward.
- Group related session names within a project by extension and normalized version suffix. Dates indicate chronology only. A completion marker belongs to the current evidence; it does not establish dependency closure or grant permission to remove anything.
- Every recommendation also names the proposed action and outcome, with a matching action button. Use **Back Up Project**, **Back Up Media**, **Restore to Original Location**, **Compare Revisions**, **Keep Local**, or **Review Move to Trash** as evidence allows. Do not show a generic **Review** as the only next step when the action is known. Trash actions remain separate, explicit and gated; backup recommendations never imply local removal.

## Approval and preferences

Bind each plan revision to the account, scope, inventory revision, policy version, evidence dates, exact identities, reviewed destinations and selected rows. Record approval time. Editing the proposal invalidates approval. Recheck changed permissions, identities, pins and expired evidence before execution; stale rows need fresh review. Only explicit confirmation can enter the existing transfer queue.

Introduce high confidence only for corroborated evidence and tested rules. Never preselect ambiguous rows. Dismiss, remind later and folder exclusion are separate user preferences scoped to identity and rule; they must not modify backup schedules, file grants or pins. Re-evaluate changed evidence and explain why a suggestion returned.
