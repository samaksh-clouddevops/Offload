# Offload verification plan

## Baseline

Run from the repository root:

    swift test

At plan creation the command passed six Swift Testing tests on Apple Silicon. After fetching the implementation commits and fixing the bookmark alias handling and compile assertion, the release app target builds and all 33 Swift Testing cases pass. The output also prints an XCTest summary of zero cases because the current tests use Swift Testing.

## Test rules

- Use temporary directories only for automated filesystem tests.
- Use simulated cloud services for deterministic transfer and recovery tests.
- Inject transport, time, storage and authorization boundaries where useful.
- Clean fixtures even when tests fail. Test cancellation and retry.
- Keep personal file names, contents, client secrets, tokens and session URLs out of logs and source control.
- Live Drive checks use a disposable project and preserve the originals.

## Scanner and database

Cover nested and empty directories, regular files, hidden files, packages, symlinks and loops, placeholders, permission-denied roots/descendants, cancellation, progress, repeat scans, failed snapshot preservation, stable volume IDs, SQLite migrations/rollback, logical/allocated sizes, APFS uncertainty, classification explanations, DAW grouping, project dependencies, search, sorting and filtering.

## Guided recommendation and organization plans

Test recommendations for active/recent/pinned projects, inactive projects, unverified backups, missing dependencies, old FLP revisions, alternate takes, duplicate backups and ambiguous names. Verify explanations, confidence, preselection and low-confidence review behavior. Age or a backup-like filename alone must never produce a selected local Trash action.

Test Drive scope disclosure, partial-catalog state under `drive.file`, user-granted file selection, target-tree preview, parent conflicts and no writes before approval. Mock the move journal for permission loss, concurrent changes, partial application, resume and undo. Confirm that Drive IDs and content remain unchanged and no remote delete operation is used.

## OAuth and Keychain

Cover PKCE and state validation, callback host/path/port, denial/malformed response, token exchange and refresh, expiry, revocation, cancellation, scope minimization, Keychain add/update/read/missing item/relaunch/disconnect and precise OSStatus errors. Check credential continuity in the packaged GUI across relaunch and packaging updates. Never use real credentials as test fixtures.

## Drive upload, manifest and restore

Cover session initiation, byte ranges, resume probes, chunk edges, empty files, retry/backoff, HTTP 401 refresh, 429/5xx, cancellation, expired session, duplicate keys/names, cloud renames, quota/permission failures and no overwrite. Cover remote checksum and download-verification fallback. Validate manifests for traversal, absolute/duplicate paths, oversized content and unknown versions. Recover a catalog from cloud manifests alone. Test remote deletion and conflicts.

## Archive/restore integration

Use a disposable project containing nested files, notes and empty directories. Capture original relative paths, file sizes, modification timestamps and SHA-256. Archive through ArchiveEngine with a fake Drive. Import its manifest into a fresh local catalog, restore to a clean temporary destination, and compare every expected path, size, directory and hash. Include generated filesystem metadata such as .DS_Store in the fixture policy explicitly.

Inject partial upload, process interruption, token/session expiry, quota failure, source mutation, digest mismatch, corrupt manifest, missing remote object, restore cancellation and destination conflict. Confirm originals are unchanged for every failed operation.

Existing coverage includes successful simulated round trip, traversal rejection, source mutation, failed upload, checksum mismatch, restore conflict, resumable byte offset, token refresh, recovery catalog behavior, restore planning, storage analysis, and transfer queue behavior. Expand coverage as phases land.

## Creator workflows and recommendation actions

Use [CREATOR_WORKFLOWS_AND_ACTIONS.md](CREATOR_WORKFLOWS_AND_ACTIONS.md) as the acceptance source. Measure large-file speed and ETA against a recorded baseline; inject stalls, pauses, retries and offset changes to confirm samples reset. Queue multiple projects, restart during the first transfer and verify that each project's approval, account, progress and retry remain isolated. Select multiple projects and check exclusions, dependencies and partial failures.

Test original-path restore using local origin records, never a remote path alone. Cover exact target recreation, missing/unwritable parent, identical target, modified conflict, symlink parent and account switch. Existing differing contents must remain unchanged. For media batches, inject file-level failures and prove only verified items can be considered for local removal. For automatic project backup, test opt-in, changed sources, unavailable volumes, network/power pause, restart and cancellation. For installers, test confirmation cancellation, changed identity, partial batches and Trash recovery. Recommendation fixtures must verify that reason, evidence, action label, button and dispatched operation agree; stale evidence blocks dispatch.

## Background backups on a packaged Mac

- Start with fresh preferences. Verify all background options are off. Enrolling a folder must not register a login item. Enable Open Offload at login, check the approval state in System Settings, log in again and verify a single queue. Disable it and confirm removal from Login Items.
- Enable the menu bar and close every window. Pause and resume a test upload from the menu; verify progress and completion in Transfers. Quit during upload, relaunch and confirm a previously active job stays paused. No work should run after Quit.
- Start a large manual upload. Switch apps, minimize or hide Offload, then close its last window. Keep the lid open and let the display turn off. Check that bytes sent in Activity Monitor keep increasing during upload and App Nap stays off. Verify completion and repeat with a download. Check that Offload's idle system sleep assertion ends on pause, cancellation, failure, retry delay and completion; resume must reacquire it. Confirm a paused upload says **Paused**, not **Cancelled**.
- Repeat with a scheduled folder check and upload while the Mac is awake. Verify App Nap stays off during work without preventing idle system sleep. Check that power and network restrictions still stop scheduled work. Simulate a failed transfer history write on a disposable profile and verify the pause reason survives a successful final save.
- Watch two enrolled roots. Burst-edit nested files, change an unrelated sibling, then pause one schedule. After 30 quiet seconds and the next poll, only the changed, enabled root should advance. Check that unchanged inventory, unstable files, local output overlaps and missing project requirements do not queue uploads. Confirm timed fallback with an unavailable watch, and check again on wake.
- Switch accounts and disconnect. Old events must not schedule work. Check Scheduled Folders Now must respect pauses, outstanding failures, power/network requirements and history errors.
- Interrupt a disposable upload long enough to exhaust request-level retries. Check the three delayed queue retries, the server-confirmed offset, and the verified result. Disable retries while waiting and relaunch: the job stays paused. Repeat with a guided approval, download, replaced source and permission error; none should auto-retry. Verify a scheduled project can refresh a stale catalog after reconnection.

## Live Google Drive acceptance

Keep live tests separate from mocked tests. Use a disposable test project and configured test-user account. Record build and non-sensitive outcome only. Upload, verify remote metadata or downloaded bytes, import manifests into a fresh local catalog, restore into a fresh directory and compare source and restored path inventory, sizes and hashes. Confirm source remains intact. Do not include secrets or personal file contents in the PR. Check packaged GUI Keychain state after close and reopen.

The live temporary-project round trip has passed once. The moved fixture later acquired a .DS_Store file, absent from the restored copy, so repeat a clean fixture comparison or explicitly exclude that generated file before claiming exact tree equality.

## Release gate

No feature is complete based solely on a successful UI action. Attach deterministic test results and packaged-app verification to the implementation PR. Cleanup remains disabled. Any future cleanup proposal requires a separate product decision and tests for approval, immediate revalidation, native Trash behavior, recovery and failure handling.
