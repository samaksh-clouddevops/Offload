# Creator workflows, batch backup and direct actions

**Status: local implementation in progress; not shipped.** See the [implementation tracker](IMPLEMENTATION_TRACKER.md) for validation and remaining work. Automatic protection covers explicitly enrolled projects, not newly discovered sibling folders. Installer and local-copy reviews are read-only. A verified Drive backup does not by itself authorize local removal.

## Product outcome

Offload should identify a useful next action and let the user start it directly. Backups should handle multiple projects or media items as persistent queued work. A restored item should return to its recorded original local path when that path is available. Users can optionally move a verified local copy to macOS Trash as a separate, explicit action.

## Work packages

### A · Transfer speed and progress

- Show current transfer rate in MiB/s, acknowledged bytes, total bytes, phase, and a useful ETA when the rate and remaining size are reliable. Distinguish queued, uploading/downloading, verifying and installing; byte transfer reaching 100% is not completion.
- Use acknowledged network bytes for the rate, with a rolling sample and reset after pause, retry, resume-offset change or stall. Do not display a fabricated zero or unstable ETA.
- Profile restore and archive with representative large media files and multi-file projects. Find avoidable waits in request scheduling, chunking, disk staging, checksum reads and serial UI work. Keep bounded concurrency and full checksum verification; do not trade integrity for speed.
- Set performance targets only after capturing a reproducible baseline on the reference Mac. Report cold/warm runs, file count, bytes, network and storage, median and p95. Cancellation and the UI must remain responsive during large transfers.

#### Upload efficiency: local checks, not a live Drive benchmark

For a new one-chunk file in a just-created operation folder, the scripted Drive path needs two requests (create session, upload) instead of four. This excludes account, folder and manifest work. The folder shortcut lasts one invocation only. Existing folders and the shared manifest folder still check for completed files. Only a complete, non-trashed final upload response can supply size and SHA-256 directly. Reused files, completed probes and incomplete receipts require a fresh metadata read; missing server checksums still require download verification.

`UploadChunks` starts at 8 MiB and doubles after full acknowledgements under 0.8 s, capped at 32 MiB. Above 3 s, larger chunks shrink toward 8 MiB. Failed data requests can halve the limit down to 1 MiB; probe before replay. One data request at a time. Run `swift test --filter 'upload|resumesPersistedDriveSession'` on macOS.

Model: send 1 GiB, repeatedly taking the policy's next length and feeding back `0.080 s + chunk MiB / link MiB per second`. No disk time, throttling, retries, setup or verification. Fixed 8 MiB uses 128 PUTs. The policy produced 128 at 1 and 5 MiB/s, 65 at 12 MiB/s and 34 at 25, 50 and 100 MiB/s. This measures request count, not achieved throughput.

Reference Mac follow-up: compare release builds with and without the upload changes, keeping the power-monitor build fix in both. Use approved disposable Drive data: a 1 GiB clip, a project of 1000 small files, and separately queued media. Use new operations for fresh runs; separately interrupt, resume, and verify the restored tree. Record inspection, folder setup, byte transfer and final verification times separately, plus request counts, retries, peak memory and pause/cancel latency. Do not log session URLs, headers or user paths. Profile repeated inventory hashing and per-job folder lookups before changing source checks or increasing concurrency.

#### Incremental transfer for changed folders

Keep full, independent versions. For a newly created version folder only, use the previous same-account, same-grant, same-destination series as a hint. Match nonempty files by relative path, size and SHA-256, not inventory position or modification time. Check Drive ownership, old parent, original operation key, size, checksum and Trash status before requesting a server-side copy with the new operation key. Require an independent ID in the new folder and verify the result. Do not count copied bytes as upload throughput.

Missing or mismatched sources fall back to the reviewed local file. Ambiguous copy failures stop the attempt; a subsequent attempt in an existing folder uses normal key lookup and resumable uploads rather than repeating a copy. This optimizes bandwidth, not quota. It does not skip the final local inventory or change the manifest format.

On macOS run `swift test --filter 'folderCop|unchangedBackup|failedArchive|upload'`. For a live check, change one small file in a disposable folder with a large unchanged clip. Compare bytes sent with the first backup, check that the two Drive file IDs differ, then restore both versions to fresh folders and compare the expected contents. Repeat with a network interruption after requesting a copy. Never log account details or file IDs.

### B · Queue and batch Music Project backup

- Let users queue more than one project while another project is transferring. Persist each project's account, source grant, reviewed inventory, destination, manifest/version and queue state. A later job must not inherit another project's selection or approval.
- Add multi-selection to Music Projects, with select visible, select all eligible and clear selection controls. A batch review lists every project, file count, logical bytes, destination, unresolved dependencies and items that cannot be queued. Preserve per-project folder structure.
- Queue approved projects as separate durable jobs. Use bounded concurrency (start with one active archive until measurements support a higher limit), show progress per project and for the batch, and allow cancel/retry per job. A failure must not discard successful or still-queued projects.
- Revalidate each project's identity and content fingerprint immediately before transfer. A changed project returns to review; it never uses approval from a neighboring project.

### C · Installer Review and removal

- Add **Move to Trash…** for a selected installer and a reviewed batch action for explicitly selected installers. Show full path, size, publisher/signature evidence when available, install/replacement evidence and why Offload considers it removable or uncertain.
- Never claim an installer is redundant from age, filename or matching size alone. If installation or replacement evidence is uncertain, say so and let the user keep it.
- Before each move, recheck file identity and protection state. Require confirmation with the exact item count and estimated logical bytes. Move only to macOS Trash; never permanently delete or empty Trash. A failed or partial batch reports each result and never retries an uncertain move automatically.
- Keep the surface disabled until the shared local-removal gate and Trash recovery checks pass.

### D · Media Library backup and optional space recovery

- Add **Back Up Selected** and **Back Up All Eligible Media**. Preview file count, bytes, categories, destination, skipped/cloud-only items, quota uncertainty and expected transfer duration before queuing.
- Back up and verify each file before marking it protected. Preserve directory structure and record per-file receipts. Partial failures remain visible and retryable; do not count unverified files as backed up.
- After verification, offer a separate **Review Local Copies…** action. The review names each local path, verified Drive version and potential space estimate. The user may keep items or move selected copies to Trash. Never automatically clear local media as a side effect of backup.
- Exclude provider placeholders and inaccessible items from upload and savings estimates. Explain that logical bytes are not guaranteed reclaimable space, especially on APFS.

### E · Opt-in automatic Music Project protection

- Offer **Automatically Back Up Music Projects…** only after the user selects scan roots, Drive account/destination, schedule or change-trigger behavior, network/power rules and whether Offload may run at login. Show exactly which discovered projects are in scope.
- Automatically back up new or changed eligible projects and verify each result. Missing access, unresolved dependencies, stale scans, account changes, low space or source changes pause the affected item and explain the next action. Automation never guesses that a project is complete.
- Keep local files by default. After a verified backup, show a per-project **Remove Local Copy…** option behind the separate Trash-only gate. Cloud-only records stay visible in Music Projects with backup status, original path, dependencies and **Restore to Original Location**.
- Persist the original local path and account/version association in local recovery metadata. On restore, download and verify to that exact path when the recorded parent is present and writable. If the original path is occupied by different contents, do not overwrite or silently rename; report the conflict and offer **Save to Another Folder…**. A Drive-provided path alone is never authority to write locally.

### F · Recommendations with a clear action

- Every recommendation states **what Offload found**, **why**, **what it proposes to do**, **what will change**, evidence freshness and confidence. Avoid a generic “Review” action when a concrete action is known.
- Pair each recommendation with its matching button, such as **Back Up Project**, **Back Up Media**, **Restore to Original Location**, **Compare Revisions**, **Keep Local**, or **Review Move to Trash**. The button opens only the review needed for that action; a harmless direct restore can start with one action when its destination and contents pass checks.
- Show the selected items, destination and result before uploads or Drive organization writes. Trash actions always require a separate exact-item confirmation. Never preselect low-confidence or destructive actions.
- If evidence is stale or incomplete, say what is missing and offer the appropriate action, such as **Refresh Drive**, **Rescan Folder** or **Inspect Dependencies**. Do not send every recommendation to the same generic review screen.

## Shared state and safety rules

- Use one durable transfer queue for manual, batch and automatic work. On restart, reconcile remote receipts and filesystem outcomes; do not blindly replay an uncertain upload or Trash move.
- Keep item-level identity, checksum, account, destination, original path and user approval associated with the exact version. Account changes clear actionable selections and prevent cross-account restore.
- Restores verify every file before install and never replace or merge a different existing item. Original-path restore may proceed directly only when the local origin record is trusted, the folder is writable and the target is empty or byte-identical.
- Backup verification, local availability, project dependency completeness, reclaimable space and removal eligibility are separate states. One does not prove another.
- Do not enable local cleanup until native Trash behavior, crash recovery, changed-source races, partial batches, account changes and exact-path restore pass the release checks in [TEST_PLAN.md](TEST_PLAN.md) and [ARCHITECTURE.md](ARCHITECTURE.md).

## Acceptance checklist

1. A large restore shows a measured rate and stable ETA, remains responsive, and reports verification separately from download completion.
2. Queue three projects while the first is active; restart Offload; verify order, per-project progress, retry isolation and final manifests.
3. Select multiple projects, inspect each one's members and warnings, approve the batch and verify each resulting Drive copy independently.
4. Installer review shows evidence and path. A selected removal moves only the confirmed installer to Trash; cancel, changed identity, failure and partial batch preserve all unapproved files.
5. Back up selected media and all eligible media; inject a failed file; verify it is not marked protected and only successfully verified files can enter the separate local-removal review.
6. Opt in to automatic Music Project backup; create and change projects; verify queueing, pause conditions, restart recovery and visible cloud-only records. Local removal stays off unless separately approved.
7. Restore a removed project to its exact original path and compare all paths, sizes and hashes. Test a missing/unwritable parent, an identical local copy and a conflicting modified copy. Never overwrite the conflict.
8. For each recommendation fixture, verify the displayed evidence, proposed action, action button and resulting outcome agree. Stale evidence cannot dispatch work.

## Delivery order

1. Transfer throughput visibility and profiling baseline.
2. Persistent queueing and multi-select project backup.
3. Direct original-path restore for trusted local origin records, with conflict handling.
4. Specific recommendation actions and buttons.
5. Media batch backup and review of verified local copies.
6. Opt-in automatic Music Project protection and cloud-only records.
7. Installer Trash review and any other local-removal surface after the shared safety gate.
