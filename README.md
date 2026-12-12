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

## Scope and safety

The app reads originals and writes its own catalog and preferences. It has no file removal action. Category totals use logical bytes. Hard-linked paths can increase totals, and APFS clones can share disk extents. Matching digests identify identical content at comparison time. A match does not establish that either path is disposable. Project membership uses folder ancestry and cannot establish dependency completeness. Keep independent backups of irreplaceable recordings and personal media.

The current index loads a root snapshot in memory. Incremental indexing, full-fidelity macOS metadata preservation, automation, complete multi-folder onboarding and production-scale validation remain pending. The Cloud Archive section connects directly to Google Drive. See [Architecture.md](Architecture.md) for the Google Cloud setup, proposed verification states, schema and implementation sequence.

## Tests

Run `swift test` for temporary-folder coverage of recursive enumeration, project association, symbolic-link exclusion, SQLite snapshot recovery, exact duplicates and hard-link handling.

## Google Drive archive and restore

Enable Google Drive API v3 in your Google Cloud project, configure the OAuth consent screen and add your account as a test user if the project is in testing. Create a Desktop app OAuth client and download its JSON. In Cloud Archive choose Sign in with Google. For an unconfigured build, enter the Desktop client ID and client secret once in the setup sheet. Continue to Google and approve access in your browser. To supply the desktop client at packaging time, set OFFLOAD_GOOGLE_CLIENT_JSON to its local JSON path when running Scripts/package.sh. Offload requests drive.file, uses PKCE and a loopback callback, and saves the offline grant and resumable session URLs in Keychain. Disconnect removes the local grant. To revoke Google's grant, use your Google account permissions.

Choose Archive File or Folder and select an ordinary local item. Folder backups include hidden regular files and empty directories. The app checks SHA-256 and remote size and re-reads the source inventory before publishing the manifest. Drive stores the data under an operation-specific folder and recovery manifests under Offload/_Recovery_Manifests_. Manifests contain original paths. Retry an interrupted backup by selecting the same source with the same account. Completed backups create independent versions. Local catalog records are JSON files under Application Support/Offload/Recovery.

Use Recover Catalog with the original Google account and OAuth app to retrieve its manifests. Select Restore and choose a destination directory. Offload stages the download there, checks file digests and installs with an exclusive rename. Existing items cause a conflict. This backup preserves regular-file contents, names, hierarchy and file modification times. It does not preserve links, resource forks, extended attributes, permissions, external samples or licenses. Retain originals and independent backups. Local cleanup remains disabled.

Integration tests use temporary originals, a simulated Drive service and a scripted HTTP transport. A live OAuth consent and Google-hosted transfer require your configured client and account.
