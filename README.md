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

## Smart Storage

- **Folders** ranks the immediate children of the selected folder using the last snapshot. Expand a bar and select **Open breakdown** to go deeper. **Files here** counts only files directly in that folder.
- **Apps & caches → Scan app storage** runs a separate, optional metadata scan outside the selected folder. It measures top-level app bundles in `/Applications` and `~/Applications`, user cache directories, Homebrew downloads, npm's content cache, Xcode Derived Data and VS Code/Cursor workspace storage. Results are per location, not a complete accounting of every app. Only totals and location labels/paths are kept in memory, not individual file records.
- **Review** estimates potential savings from pip, npm and Homebrew download caches using allocated sizes for files with a single link. Shared APFS blocks can reduce actual savings. Old `.tmp` and `.temp` files in the current breakdown are flagged after 30 days without modification, excluding detected music projects. Temporary files, editor state, other app caches and build products do not count toward savings.

The app storage scan is cancellable and does not change the indexed snapshot. Refresh it separately after changing app data. No review action deletes files.

## Scope and safety

The app reads originals and writes its own catalog and preferences. It has no file removal action. Category totals use logical bytes. Hard-linked paths can increase totals, and APFS clones can share disk extents. Matching digests identify identical content at comparison time. A match does not establish that either path is disposable. Project membership uses folder ancestry and cannot establish dependency completeness. Keep independent backups of irreplaceable recordings and personal media.

The current index loads a root snapshot in memory. Incremental indexing, full-fidelity macOS metadata preservation, automation, complete multi-folder onboarding and production-scale validation remain pending. The Cloud Archive section connects directly to Google Drive. See [Architecture.md](Architecture.md) for the Google Cloud setup, proposed verification states, schema and implementation sequence.

## Tests

Run `swift test` for temporary-folder coverage of recursive enumeration, project association, symbolic-link exclusion, SQLite snapshot recovery, exact duplicates and hard-link handling.

## Google Drive archive and restore

See the [Google Drive sync and Save Locally roadmap](GoogleDriveSync.md) for the proposed user flow, implementation phases and acceptance tests. The instructions below describe the current app.

Enable Google Drive API v3 in your Google Cloud project, configure the OAuth consent screen and add your account as a test user if the project is in testing. Create a Desktop app OAuth client and download its JSON. In Cloud Archive choose Sign in with Google. For an unconfigured build, enter the Desktop client ID and client secret once in the setup sheet. Continue to Google and approve access in your browser. To supply the desktop client at packaging time, set OFFLOAD_GOOGLE_CLIENT_JSON to its local JSON path when running Scripts/package.sh. Offload requests drive.file, uses PKCE and a loopback callback, and saves the offline grant and resumable session URLs in Keychain. Disconnect removes the local grant. To revoke Google's grant, use your Google account permissions.

Choose Archive File or Folder and select an ordinary local item. Folder backups include hidden regular files and empty directories. The app checks SHA-256 and remote size and re-reads the source inventory before publishing the manifest. Drive stores the data under an operation-specific folder and recovery manifests under Offload/_Recovery_Manifests_. Manifests contain original paths. Retry an interrupted backup by selecting the same source with the same account. Completed backups create independent versions. Local catalog records are JSON files under Application Support/Offload/Recovery.

Cloud Archive refreshes the catalog after sign-in and the first time you open it each launch with a saved login. Use **Refresh Catalog** to retry. Each entry shows the backup date, type, logical size and file count. The last complete refresh describes the catalog, not whether every file is still available. If refresh fails, cached records remain visible for the identified account. Disconnect hides them across windows.

Catalogs, pending jobs and upload retries are now separate per Google account. Older unassigned local records remain untouched. Sign in with the original Google account and OAuth app to re-import its backups from Drive. A backup that exists only in the old local catalog will not appear automatically. An interrupted pre-upgrade upload may need to restart.

Select **Save Locally…** to review the exact destination. Offload checks the last verified location for this account and backup version first, including any **Keep Both** suffix. Otherwise it suggests an explicitly remembered original folder or the account’s default folder. If a remembered location is unavailable, reconnect the drive or use **Choose Folder…**. Neither a path from Drive nor a read-only scan grant authorizes a restore.

**Set as Default Folder** and **Remember Original Folder** save folder preferences on this Mac. **Save As…** lets you choose an export folder and name without changing the backup’s remembered location or these preferences.

Offload compares file contents and the entire folder tree, including hidden files and empty directories. **Already on This Mac** skips the download. If an existing item differs or cannot be verified, **Keep Both** previews a separate name. The review estimates space for staging and temporary downloads, blocks known shortages and warns when free space is unknown. Space can change during a transfer. Choose **Check Again** after freeing space.

**Use This Copy** rechecks an identical local item without contacting Drive. For a download, follow **Downloading**, **Verifying** and **Saving**. Downloaded bytes and verified file counts are separate: the copy is ready only after Offload installs it without overwriting anything. After cancellation or a transfer error, **Review and Retry…** rechecks the destination and starts a fresh transfer if needed; it does not resume partial downloads.

After success, use **Open** or **Reveal in Finder**. If the local copy was saved but its location record failed, **Repair Location** verifies the copy again without downloading it. The record stays on this Mac; it is not a guarantee that a file will remain unchanged or available.

Offload checks file sizes and SHA-256 digests before an exclusive rename. This backup preserves regular-file contents, names, hierarchy and file modification times. It does not preserve links, resource forks, extended attributes, permissions, external samples or licenses. Retain originals and independent backups. Local cleanup remains disabled.

Integration tests use temporary originals, a simulated Drive service and a scripted HTTP transport. A live OAuth consent and Google-hosted transfer require your configured client and account.
