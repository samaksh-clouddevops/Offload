# Offload

Keep everything important. Free up everything unnecessary.

Offload currently delivers a local storage workspace with verified content backups for macOS 15 and later. Select a folder, inspect its category distribution, drill into files, review installers, explore directory-based DAW projects or compare same-sized files using streaming SHA-256. Right-click a file for Quick Look or Finder.

## Build and run

Install Xcode with a Swift 6 toolchain. Run these commands from the repository.

```sh
swift test
Scripts/package.sh
open dist/Offload.app
```

The packaging script produces an ad-hoc signed application for local development. Launching starts folder selection onboarding. Choose an ordinary local workspace. The app saves a read-only security-scoped bookmark and a SQLite snapshot in Application Support/Offload. Rescan manually to refresh metadata. Filesystem permissions and macOS privacy controls can limit results.

## Develop from Windows

Use Git and VS Code with the [Swift extension](https://marketplace.visualstudio.com/items?itemName=swiftlang.swift-vscode). Follow the [Swift for Windows instructions](https://www.swift.org/install/windows/) for the Visual Studio C++ tools, Windows SDK and Swift toolchain. In a new terminal, check `swift --version` and `swift package --version`. Windows can parse Swift files, but even the core tests require Apple frameworks. Use macOS for builds and tests.

With GitHub Actions enabled, pushes and pull requests run **macOS build and test** on macOS 15. The workflow runs `swift test`, packages a release build and checks its signature. You can also select **Actions → macOS build and test → Run workflow** once the workflow is on the default branch.

Successful pushes and manual runs provide `Offload-macOS.zip` under **Artifacts** for seven days. Extract it on an Apple silicon Mac running macOS 15 or later. This development build is ad-hoc signed, not notarized, and contains no bundled Google client configuration.

For local update testing, set `OFFLOAD_SIGNING_IDENTITY` to the public name of an installed macOS signing identity when running `Scripts/package.sh`. Use the same signing identity and bundle identifier for both builds. The script verifies the signature, but does not notarize. If Keychain access fails, open **Backups**, follow the error guidance and choose **Retry Account Access**. Do not delete the saved login to diagnose a locked keychain.

## Guided review

Choose a folder, then open **Overview → See All** or **Workspace → Recommendations**. Offload groups non-project media unchanged for over 90 days at scan time by folder and keeps indexed music project members together. It uses available backup checks and pins. Files with matching current verification are omitted from older media suggestions. Missing or stale information does not prove that no backup exists. Folder association does not prove which session is final or whether all dependencies are present.

**Review Files** opens the indexed group in Storage Explorer with nothing selected. Filter and select files before using **Save to Google Drive…**. **Show All Files** clears the group filter. Use **Review Preferences** to dismiss a suggestion until its evidence changes, set a seven-day reminder or exclude the folder. Include hidden suggestions in Recommendations to reset a preference.

Reviewing a suggestion never starts an upload, moves files or frees local space. Confirming a guided backup queues only the reviewed files. If pins or verification evidence change while a file waits, check **Transfers** and review the suggestion again. A whole-folder backup is a separate review and can include hidden files.

The inbox also groups documents and archives of at least 100 MiB unchanged for over 90 days. A later project session date does not prove that it replaces an earlier one. Marking a project complete records your assessment only for the current evidence.

Use **Set destination for all…** or the individual destination menus in backup review. These are managed folders under **Offload**, not arbitrary Drive locations. Changing a destination can require a new upload. Existing versions stay where they are. Scheduled backups remember the selected destination.

**Google Drive → Backups → Organization Preview…** separates protected backups, selected items and local plan history. Paste authorized Drive links, IDs or a Google Picker result. Include the current and destination folders and their parents below My Drive. Access is partial: a link cannot grant permission, and unseen conflicts can exist. Suggestions match file extensions to folder names. The default build cannot move Drive items. See [Drive organization boundaries](plan/DRIVE_ORGANIZATION.md) for Picker setup and release gates.

## Smart Storage

- **Folders** ranks the immediate children of the selected folder using the last snapshot. Expand a bar and select **Open breakdown** to go deeper. **Files here** counts only files directly in that folder.
- **Apps & caches → Scan app storage** runs a separate, optional metadata scan outside the selected folder. It measures top-level app bundles in `/Applications` and `~/Applications`, user cache directories, Homebrew downloads, npm's content cache, Xcode Derived Data and VS Code/Cursor workspace storage. Results are per location, not a complete accounting of every app. Only totals and location labels/paths are kept in memory, not individual file records.
- **Review** estimates potential savings from pip, npm and Homebrew download caches using allocated sizes for files with a single link. Shared APFS blocks can reduce actual savings. Old `.tmp` and `.temp` files in the current breakdown are flagged after 30 days without modification, excluding detected music projects. Temporary files, editor state, other app caches and build products do not count toward savings.
- **Review → Check Backup Contents** compares local inventories with Drive versions and their remote receipts. It reports verified indexed logical bytes separately from local allocation. Overlapping paths count once. Pinned content, projects, unverified items and multi-link files contribute no estimated savings. Unresolved pins can suppress the whole estimate. Checks expire after 15 minutes; rescan and recheck after edits. External samples, plugins and licenses remain unknown. Expand an indexed folder under **Folders** to review a backup.

The app storage scan is cancellable and does not change the indexed snapshot. Refresh it separately after changing app data. No review action deletes files.

## Scope and safety

The app reads originals and writes its own catalog and preferences. It has no file removal action. Category totals use logical bytes. Hard-linked paths can increase totals, and APFS clones can share disk extents. Matching digests identify identical content at comparison time. A match does not establish that either path is disposable. Project membership uses folder ancestry and cannot establish dependency completeness. Keep independent backups of irreplaceable recordings and personal media.

The current index loads a root snapshot in memory. Incremental indexing, full-fidelity macOS metadata preservation, complete multi-folder onboarding and production-scale validation remain pending. The Backups section connects directly to Google Drive. See [Architecture.md](Architecture.md) for the Google Cloud setup and design background.

## Tests

Run `swift test` for temporary-folder coverage of recursive enumeration, project association, symbolic-link exclusion, SQLite snapshot recovery, exact duplicates and hard-link handling.

## Google Drive archive and restore

See the [Google Drive sync and Save Locally roadmap](GoogleDriveSync.md) for the proposed user flow, implementation phases and acceptance tests. The instructions below describe the current app.

Enable Google Drive API v3 in your Google Cloud project, configure the OAuth consent screen and add your account as a test user if the project is in testing. Create a Desktop app OAuth client and download its JSON. In Backups choose Sign in with Google. For an unconfigured build, enter the Desktop client ID and client secret once in the setup sheet. Continue to Google and approve access in your browser. To supply the desktop client at packaging time, set OFFLOAD_GOOGLE_CLIENT_JSON to its local JSON path when running Scripts/package.sh. Offload requests drive.file, uses PKCE and a loopback callback, and saves the offline grant and resumable session URLs in Keychain. Disconnect removes the local grant. To revoke Google's grant, use your Google account permissions.

Choose **Save to Google Drive…** in Backups, or select files in Storage Explorer and use the toolbar or context menu. Review the signed-in account, item list, skipped sources, logical bytes and available Drive storage when reported. A selected folder covers its nested selections, hidden regular files and empty directories. Links and cloud-managed items block that entire source. The scanner’s usual exclusions do **not** filter an explicitly selected backup folder.

The app checks SHA-256 and remote size and re-reads the source inventory before publishing a manifest. A matching known version can skip a new upload only after verifying its Drive manifest and all members. A changed source requires a new review; a changed folder is backed up as a complete independent version, not a block-level delta. New manifests under `Offload/_Recovery_Manifests_` carry relative member names and a version group ID, not your absolute local path. Older manifests may contain original paths. Local catalog and transfer records live under Application Support/Offload/Recovery.

For a new folder version, Offload can ask Drive to copy unchanged files from the previous version instead of sending their bytes from your Mac again. It checks the relative path, size, checksum and Drive ownership, then verifies each new copy. Missing or changed originals fall back to local upload. **This saves upload bandwidth, not Drive space.** Each version still has its own files, and progress shows the full logical size, including files copied within Drive.

Offload refreshes the catalog after sign-in and at launch with a saved login. Use **Refresh Catalog** to retry. Each entry shows the backup date, type, logical size and file count. The last complete refresh describes the catalog, not whether every file is still available. If refresh fails, cached records remain visible for the identified account. Disconnect hides them across windows.

**Version → Check Contents** checks local availability and remote evidence. **Version History** filters by version group, not filename. Legacy versions without a group remain separate. **Keep on This Mac** pins a version and checks its known location periodically. Use **Save Locally** to recover a missing copy; unpinning only removes the preference. Pinning never authorizes a download or replacement. Status reflects the last check and scan, not a live filesystem watch.

**Transfers** shows per-item progress and results across windows. On relaunch, queued uploads can start, but interrupted uploads stay paused until you choose **Resume**. Uploads recheck the account, approved source and Drive receipts before continuing from the server’s acknowledged offset. Interrupted downloads wait for a new destination review. If a source moved, was replaced or changed, cancel the old job and review it again.

- If a history write fails, the queue stops. Check disk space and permissions, then choose **Retry Saving History** before quitting. A completed save is still on disk.
- If history is unreadable, **Save Locally** remains available without transfer tracking. Automatic work stops and Smart Storage hides backup estimates. Try **Retry Reading** first. **Recover History…** preserves the unreadable journal in the account’s Recovery folder before starting fresh. Old pins, schedules, transfer records and source associations are not imported into the new journal.
- **Compact History…** removes cancelled transfers, completed exports and redundant completed records. It keeps pending repairs and version associations. It does not remove local files or Drive backups.

### Background backups

**Backups → Automatically Back Up…** is off by default. Enroll a folder and choose 15 minutes, hourly or daily. Offload checks due folders at launch, on wake and while running. Closing all windows keeps backups running. **Quit** stops checks and transfers. This is one-way backup to Drive, not two-way sync.

Offload asks macOS not to put active transfers or scheduled folder checks into App Nap. Manual uploads and downloads also request that the Mac stay awake while transferring, but the display can turn off. Scheduled work allows idle sleep. Closing the lid or putting the Mac to sleep can still interrupt a transfer. If **Transfers** shows **Paused**, check the reason before resuming.

In **Settings → Background Backups**, opt in separately to:

- **Open Offload at login** — requires the packaged Mac app. macOS may ask for approval in Login Items.
- **Check scheduled folders when files change** — after 30 seconds without changes, the next poll requests the usual checks for that folder. Timed checks continue if monitoring is unavailable. See **Transfers** for each folder’s status.
- **Retry uploads after network interruptions** — after a temporary network error, eligible uploads can retry while online, with minimum waits of 30 seconds, 2 minutes and 10 minutes. Turning this off pauses pending retries. Manual pauses, interrupted active jobs, guided approvals and downloads still require review.

Enable **Settings → General → Show Offload in the menu bar** to see progress, pause or resume an upload, or choose **Check Scheduled Folders Now**.

Two inventories five seconds apart must agree before changed content queues. Unchanged scheduled folders are skipped locally, not reverified remotely; use **Check Contents** to audit Drive. Staging, app data and overlaps with locally recorded exports or restores block a run rather than silently omitting files. Keep output folders separate. Pause or stop in Transfers. A failed scheduled transfer requires retry or cancellation before the next scheduled upload. Missing sources do not remove historical versions.

In **Transfers → Review Exclusions…**, check which saved copies or exports overlap a scheduled folder. Exclusions apply across accounts on this Mac. Move the output outside the scheduled folder before using **Forget Missing Path**. Offload will not forget an existing file or a path it cannot check. Cancelled downloads release their temporary reservations.

Catalogs, pending jobs and upload retries are now separate per Google account. Older unassigned local records remain untouched. Sign in with the original Google account and OAuth app to re-import its backups from Drive. A backup that exists only in the old local catalog will not appear automatically. An interrupted pre-upgrade upload may need to restart.

Select **Save Locally…** to review the exact destination. Offload checks the last verified location for this account and backup version first, including any **Keep Both** suffix. Otherwise it suggests an explicitly remembered original folder or the account’s default folder. If a remembered location is unavailable, reconnect the drive or use **Choose Folder…**. Neither a path from Drive nor a read-only scan grant authorizes a restore.

**Set as Default Folder** and **Remember Original Folder** save folder preferences on this Mac. **Save As…** lets you choose an export folder and name without changing the backup’s remembered location or these preferences.

Offload compares file contents and the entire folder tree, including hidden files and empty directories. **Already on This Mac** skips the download. If an existing item differs or cannot be verified, **Keep Both** previews a separate name. The review estimates space for staging and temporary downloads, blocks known shortages and warns when free space is unknown. Space can change during a transfer. Choose **Check Again** after freeing space.

**Use This Copy** rechecks an identical local item without contacting Drive. For a download, follow **Downloading**, **Verifying** and **Saving**. Downloaded bytes and verified file counts are separate: the copy is ready only after Offload installs it without overwriting anything. After cancellation or a transfer error, **Review and Retry…** rechecks the destination and starts a fresh transfer if needed; it does not resume partial downloads.

After success, use **Open** or **Reveal in Finder**. If the local copy was saved but its location record failed, **Repair Location** verifies the copy again without downloading it. The record stays on this Mac; it is not a guarantee that a file will remain unchanged or available.

Offload checks file sizes and SHA-256 digests before an exclusive rename. This backup preserves regular-file contents, names, hierarchy and file modification times. It does not preserve links, resource forks, extended attributes, permissions, external samples or licenses. Retain originals and independent backups. Local cleanup remains disabled.

Integration tests use temporary originals, a simulated Drive service and a scripted HTTP transport. A live OAuth consent and Google-hosted transfer require your configured client and account.
