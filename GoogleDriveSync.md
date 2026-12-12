# Google Drive backup, Save Locally and sync

**Status: Phases 1–6 have local implementations; native macOS and live Drive validation pending.** Checkboxes track implementation, not shipped releases. Phase numbers here refer only to this roadmap. See [Architecture](Architecture.md) for the existing archive protocol and [README](README.md#google-drive-archive-and-restore) for today's controls.

## Product direction

Start with a common task: **I backed up a project on one Mac. How do I get the right version onto this Mac or an external SSD without losing newer work?**

Use one browser for local files and Offload-managed backups. Start with manual transfers and one connected Google account at a time. Add automatic **one-way backup** only after manual transfers are reliable. A backup is an independent version, not a mirror. Neither a missing local file nor a missing Drive item authorizes deletion of the other copy.

## What the actions mean

| Action | Result | What stays unchanged |
| --- | --- | --- |
| Save Locally | Install the selected version and remember its verified local location. | Drive copy, pin and automatic backup settings. |
| Save As… | Export a separate copy under a chosen name or location. | Original location association and future backup source. |
| Keep on This Mac | Request offline availability; offer Save Locally if missing. | No automatic upload or overwrite. Unpinning removes only the preference. |
| Save to Google Drive | Back up a selected file or folder as a verified version. | Local originals and earlier versions. |
| Automatically Back Up | Upload stable changes from an explicitly enrolled folder. | No remote-to-local changes or deletion propagation. |

## First release: Save Locally

1. Open **Google Drive** (currently **Cloud Archive**). Select a backup by name, date, size and file count, not by UUID. Show the connected account and when the catalog was last refreshed.
2. Choose **Save Locally**. Preview the exact destination and required space. Suggest the original parent only if it is already authorized on this Mac and writable. Otherwise offer the configured downloads folder or **Choose Folder…**. Never silently fall back to another disk.
3. Confirm the location. Check the destination before transferring. If it already exists, follow the table below. **Save As…** always opens a picker and never changes the original backup association.
4. Show **Downloading → Verifying → Saving** with Cancel. Keep incomplete data private. Verify every file's size and SHA-256, preserve hierarchy and supported file timestamps, then publish without overwriting.
5. Show **Saved to [path]** with **Open** and **Reveal in Finder**. On failure, explain what happened and offer a specific next action. Never report success for a partial download.

| Condition | Proposed behavior |
| --- | --- |
| Same name and verified identical content | Show **Already on This Mac** and offer Open. No download. For folders require the entire relative tree to match, including empty directories and no extra items. |
| Content differs, comparison is inconclusive, or item types differ | Default to **Keep Both**. Offer another location or Cancel. Never merge folders. Preserve file extensions and choose a unique name such as `Mix (Drive Copy 2).wav`. |
| Another app creates the target during transfer | Exclusive installation must fail safely. Return to conflict choices; never replace the new item. |
| Destination permission expired or disk disconnected | Ask to reauthorize or choose another folder. Do not infer permission from a manifest path. |
| Insufficient destination or temporary space | Explain which volume is short and by how much. Offer another destination when it helps. If capacity is unknown, show that explicitly. |
| Cancel, offline, missing remote file or checksum failure | Leave existing items intact, clean up only this operation's private staging data, and offer retry or catalog refresh as appropriate. |

## Phase 1 — Safe, account-aware Save Locally

**Deliverable:** save one complete archived file or folder version to an approved location. No change to the Drive layout or version-one manifest format.

### 1A. Identify the account and backup

- [x] Resolve a stable Drive account identifier and scope cached manifests, pending jobs and resumable transfers to that account. Verify the current account before cloud operations.
- [x] Leave legacy records unassigned. Re-import validated remote records for the current account. Hide the previous account's data on disconnect or switch.
- [x] Refresh recovery manifests after sign-in, retain manual refresh and isolate malformed entries. Label cached records after a failed refresh. Keep the existing `drive.file` scope.
- [x] Expose `BackupSummary` with version ID, display name, archive date, item type, checked byte total and regular-file count.
- [ ] Validate on macOS: run `swift test`, then check first sign-in, offline reopening, disconnect across two windows, a second account and recovery of a pre-upgrade backup on a dedicated test Drive.

### 1B. Plan before downloading

- [x] Add `RestorePlan` in `OffloadCore`. Check the manifest, destination, requested name, save mode and volume information. Show ready, identical, Keep Both, access errors or space warnings. Do not follow existing links or read placeholder contents.
- [x] Keep account-specific default and explicitly remembered original folders separate from read-only scan bookmarks. A manifest's original path is a hint only. Missing folders require the picker.
- [x] Compare content and entire folder trees on the workspace actor, with cancellation. Recheck the reviewed target and use an exclusive rename even after preflight.
- [x] Estimate staging plus the largest temporary file on a shared volume, or separate requirements for an external disk. Include estimated filesystem overhead. A transfer error stops publication.
- [ ] Verify on macOS: run the restore tests, check bookmark access after relaunch, disconnect an external disk, test a full disk, and cancel a large comparison.

### 1C. Install and report the result

- [x] Pulled forward for 1B: `ArchiveEngine.restore` and `CloudWorkspace.restore` accept a reviewed destination and return the installed URL. Preserve the existing restore entry point, private staging, checksum checks and exclusive rename.
- [x] Add **Save Locally…**, conflict choices, byte progress, verified file counts, cancellation, fresh review on retry, Open and Reveal in Finder. Record an account/version-specific bookmark and actual name only after verified installation or **Use This Copy**, never for Save As.
- [x] If recording the location fails after installation, report the saved path and offer **Repair Location**. Recheck local content without downloading again or removing the installed item.
- [ ] Validate on macOS: watch progress on a large file and a multi-file backup, cancel and retry, verify a Keep Both location after relaunch, confirm Save As leaves it unchanged, and check both Finder actions.

**Exit tests:** extend `ArchiveTests.swift` and `DriveTests.swift` using temporary folders and simulated Drive responses. Cover old manifests, two accounts, failed refresh, identical and divergent trees, name collisions during installation, expired permission, low space on either disk, interruption and corrupt bytes. Confirm originals are unchanged and incomplete files are never published.

## Phase 2 — Google Drive connection and manual backup

**Depends on:** Phase 1 account isolation. **Deliverable:** start a verified backup from Storage Explorer or Google Drive.

- [x] Show account, connection state, last successful refresh and available Google storage when reported. Keep custom OAuth setup for development and support a packaged desktop client.
- [x] Add **Save to Google Drive** in `App.swift` and `CloudView.swift`. Show selected items, total bytes, hidden-file inclusion, quota warnings and exclusions before confirmation. Collapse selections nested inside selected folders.
- [x] Reuse `CloudWorkspace.archive` and `ArchiveEngine.archive`. Check the inventory, remote manifest receipt and each file before reusing a version. Create an independent version for changed content or a missing remote member. Stop on inconclusive errors.
- [x] Show per-item outcomes, including failures and retries. Recheck the source before publishing a manifest. Never label a changed or partially uploaded source as backed up.

**Exit tests:** unchanged selection, overlapping roots, missing remote member, changed source, quota exhaustion, retry and mixed batch results. Restore both the previous and the new version and compare their bytes.

## Phase 3 — Unified file status, pinning and versions

**Depends on:** Phases 1–2. **Deliverable:** answer where a file exists and which version is available offline.

- [x] Keep local availability, remote verification time, transfer state and pin preference independent. Associate versions by account and stable IDs, not names alone. New manifests omit absolute local paths and grants.
- [x] Show status from scan and verification evidence in Storage Explorer and Cloud Archive. A denied folder or unmounted disk is unverified. Show transfer progress and pins separately.
- [x] Add version history and **Keep on This Mac**. Older versions follow Phase 1 conflict rules. Missing pinned copies show an in-app warning and a recovery action. Ungrouped legacy versions remain separate.
- [x] Keep the original Drive verification time during local pin checks. Show inspection progress and elapsed time. Continue past individual record failures, but stop on cancellation, network or account errors.

**Exit tests:** offline and stale records, renamed files, disconnected SSD, modified local copy, previous-version export, pin/unpin, restart and account switch. Unpinning must leave the local file intact.

## Phase 4 — Persistent transfer manager

**Depends on:** manual transfers and account-scoped state. **Deliverable:** transfers survive navigation and recover safely after interruption.

- [x] Move job ownership out of `CloudView` into a shared `CloudLibrary`. Use one active operation. Persist account, operation ID, version, direction, state and progress; keep credentials and upload session URLs in Keychain.
- [x] Add Transfers with bytes, progress, cancel, retry and upload pause. Interrupted downloads require fresh review, not byte resume.
- [x] Leave interrupted uploads paused on launch. On resume, verify receipts and continue supported uploads from the acknowledged offset. Recheck existing download destinations. Bound transient read and chunk retries; require user action for permission, quota or content conflicts.
- [x] Stop the queue on unsaved outcomes. Preserve unreadable journals before a confirmed reset. Allow Save Locally without a journal and retain pending location repairs through history compaction when history is writable.

**Exit tests:** navigate away, relaunch during transfer and after installation, expire a login, interrupt the network, cancel queued work and switch accounts. No duplicate installation, cross-account retry or false success.

## Phase 5 — Opt-in automatic backup

**Depends on:** Phase 4. **Deliverable:** selected folders back up changes without becoming two-way mirrors.

- [x] Let users opt in per folder, choose an interval and pause or stop automation. Offload must be running. Reject sources overlapping application data, staging and recorded outputs.
- [x] Poll due folders and require two stable inventories before queuing. Recheck before upload. Catch up overdue checks after launch. Queue only changed roots as complete versions, not file-level deltas. Never propagate deletion.
- [x] Release cancelled output reservations, reconcile interrupted saves and let users review exclusions. Only forget paths confirmed missing under an accessible parent.

**Exit tests:** repeated edits, open project saves, offline edits, missed events, renamed or removed sources, stale grants and disabled automation. No implicit enrollment or remote deletion.

## Phase 6 — Smart Storage and project review

**Depends on:** trustworthy version and availability data. **Deliverable:** review recommendations without modifying originals.

- [x] In `StorageDashboard.swift`, separate verified indexed logical bytes from estimated local allocation. Exclude pinned, changed, inaccessible and unverified items from potential savings. Explain hard links and shared APFS blocks.
- [x] Separate **file contents verified** from **project dependencies reviewed**. Flag external samples, plugins and licenses as unknown and exclude recognized projects from estimates. Offer Review or Back Up, not removal.
- [x] Prefer the latest inspection for overlapping files and folders. Suppress estimates when pin history cannot be read.

**Exit tests:** extend `StorageAnalysisTests.swift` for overlapping folders, hard links, pinned items, stale evidence and incomplete music projects. Recommendations must not mutate local or Drive data.

## Release checks and decisions

- [ ] On macOS with disposable fixtures, interrupt an upload and a save, relaunch, repair a location and confirm no duplicate download. Test history write failure, retry, and confirmed preservation of a damaged test journal.
- [ ] Check a mixed batch with an invalid version, cancel a large inspection and verify that local pin checks do not renew Drive verification. Test exclusion review with a disconnected volume and a confirmed missing output.

For each phase, run focused tests followed by `swift test` and the existing macOS packaging and signature checks. Use simulated Drive for CI. Before the first release, use a dedicated test account and disposable fixtures on a Mac to back up a nested folder, refresh the catalog, save to an external SSD, edit one file and repeat Save Locally. Confirm Keep Both preserves both versions, Finder opens the correct path and the Drive backup remains intact.

**Current defaults:**

1. Start with Offload-managed backups only and one connected account at a time? **Recommended: yes.**
2. Suggest the authorized original location first or always use a dedicated downloads folder? **Recommended: original first, show the exact path and confirm.**
3. Should users be able to overwrite an existing item? **Recommended: no; Keep Both, another location or Cancel.**

**Separate future proposals:** full Drive browsing, two-way sync, Finder placeholders, automatic version pruning and any local removal workflow. None is authorized by this roadmap. Keep existing backups readable and never reorganize a user's Drive automatically.
