# Offload implementation plans

These documents are the implementation handoff for the Offload repository. They distinguish current behavior from target design, set phase completion gates and define how a separate implementation agent can deliver changes for review.

## Documents

- [Product roadmap](ROADMAP.md) defines scope, priority, delivery phases and exit criteria.
- [Next implementation plan](NEXT_IMPLEMENTATION.md) separates parallel scan and project work from build fixes, then sequences duplicate review, index updates and scheduled transfer preferences.
- [Intelligent archive and cloud-only library](INTELLIGENT_ARCHIVE_AND_CLOUD_ONLY.md) specifies revision-family suggestions, whole-project Drive backup, separately reviewed local removal and a persistent cloud-only restore state.
- [Creator workflows and direct actions](CREATOR_WORKFLOWS_AND_ACTIONS.md) specifies transfer speed, queued and multi-select project backups, installer review, media backup, opt-in Music Project protection, original-path restore and recommendation buttons.
- [Architecture and data model](ARCHITECTURE.md) defines module boundaries, persistence, state transitions, credential handling and safety requirements.
- [Verification plan](TEST_PLAN.md) defines automated tests, live Drive checks and release gates.
- [Guided storage decisions](GUIDED_STORAGE_PLAN.md) defines the user journey for Drive archive candidates, Drive organization previews and local project-version review.

## UI 2.0 — native macOS redesign

Start with the [combined roadmap](MASTER_ROADMAP.md) and [implementation tracker](IMPLEMENTATION_TRACKER.md). The [recommendation rules](RECOMMENDATION_ENGINE.md) and [Drive organization boundaries](DRIVE_ORGANIZATION.md) connect guided decisions to the screens below. Local implementations are not shipped features; existing safety and release gates still apply.

1. [Delivery plan](UIUX.md) — UI-1 through UI-13, dependencies, implementation boundaries and the first three reviewable changes.
2. [Screen and interaction specifications](UI_SCREENS.md) — navigation, inspector, storage figures, backup decisions, recovery states and native Mac commands.
3. [Acceptance and release checks](UI_ACCEPTANCE.md) — reproducible fixtures, checks for each work package, accessibility, performance and packaged-app verification.

Start with the local journey: choose a folder, review a suggestion or category, inspect its files and return without losing context. Account-dependent work still requires the packaged-app continuity checks below.

## Repository baseline

The repository now also contains account-scoped Drive recovery, a recovery catalog, transfer queue and history, backup review, scheduled automatic backup, restore destination review, storage analysis and verified Save Locally workflows. These provide additional user-visible backup and restore management beyond the original Phase 2 implementation. Local removal is disabled in the current build; the proposed explicit Trash-only flow is gated by the new archive plan.

The current catalog uses JSON recovery manifests, local catalog records and transfer metadata alongside SQLite scan snapshots. The relational schema in the architecture document is a target design, not a claim about current implementation. A live temporary-project archive and restore succeeded and the restored file hashes matched. At `57805f7` plus local UI/scanner build fixes, the macOS release build and all 75 Swift Testing cases pass. This does not establish packaged UI acceptance or live Drive validation of that revision. Restore bookmark comparison checks equivalent /var and /private/var paths together with the saved folder's device and inode identity.

After the live test, Cloud Archive showed “Could not read the Offload Keychain item” and an unconnected sign-in view. Resolve Keychain access and connected-state continuity in the packaged app. Test from the app UI across relaunches and after packaging updates. The moved temporary test folder gained a Finder .DS_Store file, which was absent from the restored copy. Recheck the fixture with that generated metadata excluded or create a fresh temporary fixture before claiming a complete tree comparison.

## Coordination

The implementation agent owns application changes, relevant tests, build and code commits or pull requests. Keep OAuth secrets, account tokens, user file names and file contents out of Git and logs. Report exact test commands and distinguish simulated coverage from live account verification.

The review agent pulls the implementation branch, checks the diff, runs the applicable plan checks and reports what was verified. The current build has no local cleanup action. Future local removal must follow the verified-archive, separate-confirmation, macOS Trash and recovery gates in [the intelligent archive plan](INTELLIGENT_ARCHIVE_AND_CLOUD_ONLY.md); remote deletion remains out of scope.
