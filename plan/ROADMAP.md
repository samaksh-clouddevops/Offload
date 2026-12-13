# Offload product and delivery roadmap

## Product outcome

Offload is a native macOS storage and creator-project manager. It helps users understand local storage, review reasoned recommendations and make recoverable Google Drive backups. The user approves archive and restore actions. Scanning and classification remain read-only.

Local cleanup is not part of this delivery and stays disabled. Archiving a verified cloud copy does not imply approval to remove the local original.

## Priority order

1. Repair packaged-app Keychain continuity and clear account status.
2. Make scanning, indexing, cancellation and progress reliable at whole-volume scale.
3. Guide users from discoveries to ready-to-review storage actions.
4. Make cloud operations and manifest recovery crash-safe and observable.
5. Add music-production dependency discovery and workflows.
6. Add user-controlled maintenance and automation.

The guided review, Drive reorganization and local version-retention experience is specified in [GUIDED_STORAGE_PLAN.md](GUIDED_STORAGE_PLAN.md). It requires explicit Drive scope decisions and separate approval for any local move to Trash.

The requested creator workflows, transfer feedback, batch project backup, media backup, installer review and action-specific recommendations are sequenced in [CREATOR_WORKFLOWS_AND_ACTIONS.md](CREATOR_WORKFLOWS_AND_ACTIONS.md). This is a plan only; it does not enable automatic local removal.

## Phase 0 — Reproducible development

Deliverables include a clean-checkout build/test path, reviewable commits, no credentials in source control and explicit live-test reporting.

Exit when the packaged app uses a stable bundle identifier and signing configuration and reports its account state accurately across relaunches.

## Phase 1 — Local discovery and explorer

Deliver a guided scan for a user-selected folder or the startup disk, with explicit scope and exclusions. Show cancellable progress, permission failures, resumable or repeatable indexing, category drill-down, search, sort, Finder reveal and Quick Look. Persist completed snapshots transactionally. Distinguish logical size from allocated bytes, and explain uncertainty from APFS sharing and cloud placeholders. Every recommendation must show its reason and confidence.

Exit when symlinks, packages, hidden items, inaccessible directories, cloud placeholders and mounted volumes follow documented policy. Cancellation or scan failure must preserve the last complete snapshot. Displayed metrics must come from a real scan. Treat access time as advisory file metadata, not proof of a human opening a file.

## Phase 2 — Drive sign-in, verified archive and restore

Deliver OAuth Desktop flow with PKCE and drive.file scope, secure Keychain lifecycle, persisted resumable upload, retry and cancellation, source and remote SHA-256 verification, versioned recovery manifests, fresh-catalog manifest import, staged restore, conflict handling and truthful transfer status. Document consent-screen setup and test users.

Exit when a simulated integration test archives a project, imports its cloud manifest into a fresh catalog, restores to a clean destination and compares every path, file size, directory and file digest. Inject source changes, partial transfer, expired credentials/session, quota failure, checksum mismatch, remote deletion and destination conflicts. All failures retain the local source. Verify account state in the packaged app after relaunch. Keep cleanup disabled.

## Phase 3 — Music-project workflows

Add FL Studio, Logic Pro, Ableton Live and generic project discovery; guided consolidation; explicit dependency records; project pinning and status; project-level archive and restore; and optional preview. Do not claim proprietary project parsing or dependency closure without tested parsers.

Exit when missing or uncertain dependencies are visible and block any future removal eligibility. The UI distinguishes a verified backup from verified project completeness.

## Phase 4 — Review and duplicate analysis

Add exact-duplicate groups using size prefilter and full hash confirmation, separate hard-link identification, conservative installer evidence and an explicit review catalog. Similarity never means byte identity. Never classify active project dependencies as disposable.

This phase does not add deletion. A future cleanup proposal requires a new product decision, UX and threat review, and separately gated implementation.

## Phase 5 — Incremental maintenance and accessibility

Add FSEvents with periodic reconciliation, optional menu bar status, notifications, user-defined schedules, transfer limits, network/battery handling, accessibility review and backup/restore documentation. Background behavior must be visible and limited to the app or an explicitly authorized login item. Automation can scan and recommend but cannot silently enable destructive behavior.

## Phase 6 — Creator workflows and direct actions

Deliver clear transfer rates and ETAs, persistent multi-project queueing, multi-select project backup, one-action restore to trusted original paths, and recommendations with a specific next action. Add batch media backup and opt-in automatic Music Project protection. Installer and media local removal remain separate, exact-item, Trash-only actions behind the shared safety gate.

Exit when the acceptance checklist in [CREATOR_WORKFLOWS_AND_ACTIONS.md](CREATOR_WORKFLOWS_AND_ACTIONS.md) passes on the same packaged revision. Automatic backup is opt-in, restore never overwrites a different item, and backup completion never silently removes local files.

## Handoff and review

For each phase, the implementer supplies the commit or PR, exact commands and results, and remaining gaps. The reviewer pulls the changes, inspects the diff, runs applicable checks in TEST_PLAN.md and reports tested behavior separately from assumptions.
