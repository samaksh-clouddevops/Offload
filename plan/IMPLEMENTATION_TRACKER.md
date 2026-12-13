# Guided UI implementation tracker

Track each slice separately from the [target design](UI_SCREENS.md). “Local” is not a packaged build, UI acceptance or live Drive result.

| Slice | Status | Next gate |
| --- | --- | --- |
| Combined delivery, recommendations and Drive safety | Documented | Keep [combined order](MASTER_ROADMAP.md) aligned with [acceptance](UI_ACCEPTANCE.md). |
| Product 0 | Local, verification open | Optional stable signing, signature check, Keychain status guidance and account retry. Reproduce packaged continuity across relaunch and update. |
| UI-1 / UI-2 | Local | Grouped sidebar, navigation history, sortable Explorer, filters, commands and inspector. Check focus, keyboard selection, independent windows and large indexes. |
| Guided A / UI-3 | Local | Overview, priority and confidence, large archives, exact group review, reminders, dismissal, exclusion, editable managed destinations and per-file approvals. Check stale evidence and destination reuse. |
| UI-4 | Local | Folder details and proportional tiles. Reconcile nested totals and test keyboard navigation. |
| UI-5 / UI-6 | Local | Version grouping, review sheets, transfer sections, rate estimates and guided approval history. Check older versions, interruptions, relaunch, repair and account changes. |
| Guided D (read only) / UI-7 | Local | Session chronology, whole-project evidence, completion markers, member filtering and separate whole-folder backup review. No inferred final version or automatic retention decision. |
| Guided B | Partial, read only | Picker result import, authorized links, editable proposals, protected backup records and conflict checks. The external Picker grant page is not supplied or configured. |
| Guided C | Implemented behind disabled gate | Account-specific plan history, conditional parent-change adapter, resume and undo. See [Drive gates](DRIVE_ORGANIZATION.md) before any live use. |
| UI-8 / UI-9 | Local | Thumbnail grid, installer warnings and duplicate comparison. Check local-only previews, cache behavior, hard links and accessibility. |
| UI-10 to UI-12 | Local | Commands, Settings, Help, opt-in menu bar and notifications, onboarding and icon generation. Verify permissions and packaged appearance. |
| UI-13 | Open | Run [packaged acceptance](UI_ACCEPTANCE.md) and [core tests](TEST_PLAN.md) on the same revision. |
| Revision families + project archive/cloud-only library | Local; removal gated | [Archive plan](INTELLIGENT_ARCHIVE_AND_CLOUD_ONLY.md), UI-14–UI-16. Review versions, compare contents and confirm a whole-folder backup. A separate Trash review and the macOS Trash adapter are excluded unless `OFFLOAD_LOCAL_CLEANUP` is defined. No normal build defines it. |
| Creator workflows, batch archive and direct recommendations | Planned | [New workflow plan](CREATOR_WORKFLOWS_AND_ACTIONS.md). Add measured transfer speed, queueable/multi-select projects, original-path restore, media backup, opt-in Music Project backup, installer Trash review and an action-specific CTA for every recommendation. Cleanup stays gated. |

No local cleanup, remote deletion, new OAuth scope or automatic approval is part of this rollout.

## Local validation and handoff

- Intelligent archive: Swift 6 parsed 77 source/test files in both default and `OFFLOAD_LOCAL_CLEANUP` configurations. On Windows, 14 isolated Swift Testing cases passed (revision grouping/cancellation, coverage and dependency evidence). A separate type-check of project review, receipts, backup checks and removal used stand-ins for platform services; it did not validate Apple APIs. The focused `swift test` invocation failed before discovery due to duplicate platform registration. The archive, simulated Trash and restore tests have not run. Do not count the earlier 75-test baseline as evidence for these edits.
- On macOS run `swift test --filter 'revision|projectArchive|archiveRemoval|cloudOnly|scanAndRecover|duplicateContent'`, then the full suite, release build, packaging and signature checks. Tests use a temporary simulated Trash destination and memory Drive. Exercise both compile configurations on a disposable fixture before considering any gate change. The normal app must not offer local removal. No packaged or live Drive result yet.

- Windows: Swift 6 parsed 55 source/test files and `Scripts/Icon.swift`. Shell syntax, embedded bundle ID and icon plist, local links and whitespace checks passed. A standalone Swift executable ran 17 isolated scenarios from `GuidedStorageTests` and `OrganizationTests`. A separate executable exercised the Drive preview adapter with in-memory responses in place of HTTP and account lookup. These checks did not run Swift Testing, build SwiftUI or access Google.
- An isolated transfer property-list round trip also passed with stand-in source grants and inputs. It checked guided, scheduled and manual locations, reuse by destination, and pre-destination records defaulting to the managed root. The real bookmark and on-disk transfer tests still require macOS.
- `swift test --filter 'organization|guided|explorer|keychain|scheduledBackup'` exited 1 on Windows with `Could not initialize build system` before tests ran. On macOS rerun the filter, including `guidedApprovalStaysWithItsSourceAfterJournalReload`, then run `swift test` and package the app. Verify signing continuity with the same signing identity on both builds. Check the [packaged acceptance list](UI_ACCEPTANCE.md) before release.
- Start with **Overview → See All → Review Files**. Check exact membership, no preselection, no upload on review or cancellation, **Show All Files**, scan cancellation and independent window selections. Verify VoiceOver and Keychain continuity separately. Live Drive testing of this revision is pending.
- Confirmation rechecks the group, file metadata and account context. The existing account-specific transfer journal stores one approval per selected file under a shared plan ID. At dispatch or retry, a changed pin set or changed, lost or expired covering check sends the affected job to fresh review. The archive workflow separately revalidates the account, grant and content fingerprint. A queued job does not follow later window selections.
- macOS, `57805f7` plus local build fixes: `swift test` passed all 75 tests; `swift build -c release` passed. These are local build/test results, not packaged UI acceptance or live Drive verification.
