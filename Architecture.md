# Offload architecture and implementation plan

The SwiftUI process owns user interaction and scoped folder grants. A cancellable worker enumerates filesystem metadata. The index stores each completed root snapshot in a SQLite transaction. Quick Look and Finder actions operate on user-selected items. Rules are deterministic and expose their reasons.

## Index schema

snapshots(root TEXT PRIMARY KEY, payload BLOB NOT NULL) stores version-one Codable metadata arrays. Folder bookmarks and preferences live in UserDefaults. A failed scan must leave the previous snapshot intact. Inaccessible descendants must be reported.

## Planned archive protocol

Persist operations, versions, files, transfer sessions, verification receipts and manifests in separate tables keyed by operation UUID and Drive file ID. Advance discovered → classified → approved → uploading → uploaded → verifying → verified → eligible → archived. Restart from the last durable transition. Keep local availability independent from transfer state. Pinning suppresses removal. Changed sources enter conflict. Restores move from pending to staging to verified to installed using exclusive destination creation.

A removal decision requires fresh remote evidence, matching local identity and content, verified recovery metadata, complete dependencies, a supported ordinary local location, closed files and explicit approval. Until these checks exist the program has no removal path. Archive and restore preserve original bytes.

## Google authentication design

Register a Desktop client in Google Cloud, enable Drive API v3 and configure the consent screen and test users. Request drive.file with PKCE S256, cryptographic state and an ephemeral loopback redirect. Use the system browser and store refresh credentials in Keychain. Use resumable uploads with persisted session locations protected as secrets. Verify remote SHA-256 or stream a fresh download before recording verification.

## Filesystem and DAW limitations

Allocated bytes are estimates because APFS can share extents. Directory membership provides evidence of association only. External samples, licensed plugins and proprietary DAW references require consolidation and review. Never traverse a symbolic link or hydrate a placeholder to classify it.

## Implementation sequence

1. Folder authorization, snapshot index, scanner, explorer and dashboard.
2. Credential lifecycle, resumable transfers, verification, manifest recovery and staged restore before enabling cleanup.
3. Project manifests, external dependencies and whole-project verification.
4. Exact duplicate analysis and recoverable installer catalog.
5. Incremental monitoring, scheduling, accessibility and failure-injection coverage.

## Implemented Phase 2 path

CloudWorkspace serializes cloud work within the process. ArchiveEngine depends on ArchiveService. Drive implements that protocol, while GoogleLogin handles the system browser, loopback callback and Keychain grant. A pending-operation plist associates the source path and Drive root with a version UUID. File upload identities incorporate the version, member index and digest. Keychain stores the corresponding resumable session location. An interrupted retry probes the server for its acknowledged offset.

Verified manifests are persisted as independent local JSON files after the cloud manifest upload passes verification. Restore validates member paths and stages downloads in a private directory under the approved destination. Publishing uses an exclusive rename. The proposed removal state machine remains unimplemented, and local cleanup is disabled.
