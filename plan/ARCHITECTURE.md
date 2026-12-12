# Offload architecture and data model

## Module boundaries

- SwiftUI owns navigation, onboarding, progress, review and accessible controls.
- OffloadCore owns scanning, classification, project discovery, archive and restore rules.
- Persistence actor owns SQLite migrations and transactions. Views do not issue SQL.
- Scanner accepts explicit security-scoped roots, exclusions and cancellation.
- ArchiveService isolates Drive HTTP behavior for deterministic tests.
- OAuth manager opens the system browser, validates the loopback callback and PKCE state, refreshes credentials and uses Keychain.
- Transfer queue actor owns concurrency, resumable offsets, retry and cancellation.
- Manifest manager validates and reconciles local and cloud recovery records.

Dependencies point toward protocols. Keep paths out of structured logs where possible. Never log OAuth codes, bearer or refresh tokens, session URLs or file contents.

## Target persistence model

This schema is a proposed durable target. Existing code presently has SQLite root snapshots plus JSON manifests and a pending plist.

### scan_roots

id, bookmark reference, display path, stable volume identity, scan scope, last complete scan, state and timestamps. Treat bookmark data as access-sensitive. A new volume identity must not silently merge into an old root.

### scan_runs

id, root ID, state, start and end timestamps, visited/indexed/skipped counts and safe error summary. States are queued, scanning, cancelled, failed and complete. Replace active snapshot rows only after a successful transaction.

### file_entries

Stable ID, root ID, filesystem resource ID, parent ID, path, name, extension, UTI, logical and allocated size, creation/modification/access metadata, device/inode where available, project ID, classification, confidence, explanation, protection flags and snapshot ID. Access time is advisory and must not be described as a verified last-opened time. APFS clone/hard-link space estimates are uncertain.

### projects and project_members

Project ID, root, path, name, DAW, lifecycle status, pin state, modification signal, dependency confidence, tags and timestamps. Membership records relative paths and roles. Directory ancestry alone does not establish DAW dependency completeness.

### archive_operations

Operation ID, version, source identity, source path, Drive root and folder IDs, state, source fingerprint, cloud manifest ID, timestamps and safe error code.

### archive_members

Operation ID, relative path, member kind, size, modification time, SHA-256, Drive file ID, transfer/verification state, verification method and timestamp. Primary key is operation ID plus relative path. Directory records preserve empty directories.

### transfer_sessions

Operation/member IDs, direction, opaque Keychain reference, acknowledged bytes, total bytes, state and updated time. Store resumable session URLs in Keychain, never ordinary tables.

### recovery_manifests and activity_events

Manifest ID, operation/version, format version, local and cloud locations, digest, created/verified times and validation state. Events record operation, kind, result, timestamp and a privacy-safe summary.

Use foreign keys and transactional updates. Migrate the current version-one JSON manifest safely. Imported paths must be relative, unique, normalized and reject traversal, absolute paths and unsupported versions.

## Archive state machine

discovered → classified → approved → uploading → uploaded → verifying → verified → archived

Before transfer, capture file identity, size, modification time and streaming SHA-256. Use a versioned idempotency key. After upload, query Drive by file ID and compare size and supported digest. When a suitable SHA-256 is unavailable, download the object and compare the bytes. Recheck source identity and digest before writing the verified manifest. Changed source creates conflict or a new version. Never overwrite an unrelated cloud file.

## Restore state machine

restore_requested → validating → staging → downloading → verifying → ready_to_install → installed

Validate the manifest before writes. Create a private staging directory inside the selected destination. Download each file without following links, verify size and digest, rebuild empty directories, then install with exclusive atomic rename. Existing destinations are conflicts. Failure or cancellation removes only staging created by that restore.

## OAuth and Keychain

Use Google Desktop OAuth, PKCE S256, cryptographic verifier/state, system browser, exact loopback IP callback validation and drive.file. Desktop client configuration is public-client configuration and does not replace server-side secrets. Keep one stable bundle ID and signing identity across packaging updates.

Test credential add/update/read/refresh/revoke in the packaged GUI, after relaunch and in the command-line/test path. Report distinct Keychain statuses such as missing item, interaction required, entitlement/access failure and decoding failure. Do not map all failures to one generic message. The live test exposed a packaged-app Keychain error after a successful transfer and restore. Fix this before sign-in is considered complete.

External Testing audiences require persisted test users. Document tester restrictions and Google verification requirements. Request only drive.file.

## Filesystem and media limits

Never follow symbolic links. Do not hydrate cloud placeholders or access provider internals silently. Exclude protected system, application, Keychain and active database locations by default. Permission denials must be visible. APFS clones/hard links make logical and reclaimable storage differ. Access time can change due to OS activity.

Current backup covers ordinary file bytes, hierarchy and selected timestamps. Resource forks, extended attributes, permissions, symlinks, plugins, licenses and external sound libraries need separate support. Keep originals after backup.

## Removal safety gate

This plan does not authorize cleanup. A later proposal must require explicit approval, confirm the remote object by Drive ID, verify uploaded bytes and manifest, recheck source identity/digest immediately before action, validate dependency completeness, reject open/protected/provider-managed paths, move to native Trash, never empty Trash, and support crash-safe recovery. Every condition must be independently tested before any eligibility state is exposed.

## Guided recommendation and Drive organization plan

See [GUIDED_STORAGE_PLAN.md](GUIDED_STORAGE_PLAN.md) for the user journey, Google scope gate, confidence rules and phased acceptance criteria. Persist a reviewed plan against the exact inventory snapshot and item identities. For Drive moves, journal each file ID, previous parent IDs, desired parent ID, result, approval and undo status. A batch is a sequence of individual Drive operations, not an atomic API transaction. Revalidate permissions and current parents before each move. Never include remote deletion.

Local retention recommendations link project/version groups to dependency evidence and cloud verification receipts. A local Trash decision is separate from Drive approval and must meet the cleanup gate above. Age or a filename is insufficient evidence by itself.
