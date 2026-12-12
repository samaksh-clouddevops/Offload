# Offload UI 2.0 — acceptance and release checks

Use this alongside the [UI roadmap](UIUX.md), [screen specifications](UI_SCREENS.md) and [core verification plan](TEST_PLAN.md). This is a **proposed test plan**, not a record of passing tests. Apply relevant checks to each change and repeat the full included set for UI-13.

## Baseline and fixtures

1. Record the commit, macOS version, architecture, Xcode and Swift versions, display scaling, hardware class and build configuration. Use the same fixture and machine for before/after comparisons.
2. From a clean checkout on a Mac, run `swift test`, `bash Scripts/package.sh release` and `codesign --verify --strict --verbose dist/Offload.app`. Record exit codes and Swift Testing results separately from any empty XCTest summary. Inspect the packaged app, not only an IDE preview.
3. Capture the current Overview, Explorer, inspector equivalent, backup review, destination conflict and transfer recovery states with invented names and sanitized accounts. Do not attach personal file paths, credentials, account identifiers or live file contents.
4. Keep tests deterministic: inject time for expiry and throughput, stable IDs for selection and versions, fake capacity readings and simulated Drive outcomes. Record what was automated, what was exercised manually and what requires live access. A Windows parse is not a native build or GUI test.

| Fixture | Setup | Expected use |
| --- | --- | --- |
| F0 · empty | New settings in an isolated test profile, no authorized root, no account; repeat with an empty accessible folder. | Differentiate no scope, empty scope and signed out. No automatic scan, sign-in or upload just from navigating. |
| F1 · totals | Synthetic indexed entries: two Audio files of 100 and 300 bytes, one Video file of 600 bytes, one zero-byte document. Give the audio files the same name under different parents. Include one skipped location. | Four indexed files, 1,000 logical bytes, Audio 400 bytes. Fresh evidence for the 300-byte file only yields 30% verified indexed bytes. A pin excludes that file from estimated savings, not from verification. |
| F2 · exceptions | Disposable nested tree with empty directories, long and Unicode names, an inaccessible child, link, hard-link pair, changed item and simulated provider placeholder. | Check scope, skipped counts, identity, unavailable previews and conservative estimates. Do not follow links or fetch placeholders for a preview. |
| F3 · versions | Two synthetic accounts with identically named backups, two versions of one series, an unrelated legacy item and conflicting targets. Fake missing Drive member, unknown quota and an offline response. | Group by account and stable ID. Confirm no cross-account carryover and no accidental restore of the newest version. |
| F4 · interrupted work | Isolated journals for running upload, queued upload, partial download, completed save needing location repair, damaged journal and failed write. | Exercise restart, pause, retry, recovery confirmation and protection of committed outcomes. Never damage a real journal. |
| F5 · scale | Deterministically generate 100,000 metadata entries across mixed types, subfolders and repeated names. Use a smaller disposable local media set for real thumbnails. | Measure search, sorting, scrolling, focus and cancellation independently of disk enumeration or live network variance. |
| F6 · creative | Synthetic project folder with recognized project file, local samples, same-sized different content, exact duplicate audio and an installer. No external dependency manifest. | Keep project completeness unknown, distinguish equality from size and avoid unsupported installer advice. |

For physical test trees, verify the source inventory before and after an operation. Avoid Finder-generated metadata in the fixture or record generated entries separately before judging a difference. A test exclusion must not weaken production manifest checks.

## Acceptance matrix

The middle column describes proposed deterministic coverage. Add tests for extracted logic in the appropriate test target. Use manual packaged-app checks until a supported UI automation target exists. Do not claim the current package runs GUI tests.

| ID | Automated or model checks | Packaged Mac scenario and pass condition |
| --- | --- | --- |
| UI-1 | Navigation history, invalid saved layout fallback, focused action targeting and stale result rejection. | Open two windows on different scopes. Toggle sidebar and inspector, resize and switch screens mid-scan. The other window's selection stays intact and only one shared transfer is created. |
| UI-2 | F1/F2: sort numeric values, break ties deterministically, combine filters, discard obsolete searches, intersect selection with visible IDs. | Select both Audio rows, filter to one, then open backup review. Only that file is proposed. Cancel; Space previews the selected file, not a hidden one. Right-click outside the selection retargets correctly. |
| UI-3 | F1: totals, skipped count, missing volume readings, zero denominator, pins, duplicate coverage and 900-second expiry boundary. | Click Audio: Explorer shows two entries totaling 400 bytes. Back restores Overview. Cancel a rescan; the previous completed snapshot remains correctly labeled. Disk capacity never becomes the selected folder's size. |
| UI-4 | Child rows, direct files and treemap remainder reconcile exactly once. Zero-byte groups do not produce invalid geometry. | Drill down, go Up, switch ranking/table/map and inspect the same folder. Test keyboard-only table alternative. Starting or cancelling the app survey does not replace the root scan. |
| UI-5 | F3: account and version isolation, oldest-version selection through refresh, stale versus unavailable states, space and collision decisions. | Check local-only use, offline cached view and disconnected state. Select an older version, test identical, different, unknown and insufficient-space destinations. No overwrite, merge or silent fallback. Repeat after switching accounts. |
| UI-6 | F4: state transitions, delayed progress, out-of-order events, zero-byte transfers, unstable rate, retries and history compaction. | Pause, relaunch and resume an upload. Interrupted downloads need review. Confirm no premature success at 100% bytes. Demonstrate Retry Saving History, preservation before reset, Cancel during untracked save and Repair Location without a second download. |
| UI-7 | F6: folder membership, unknown dependencies, deduplicated summaries and project exclusion from savings. | Inspect a project, choose folder backup and check the exact root. Verified bytes must not imply that external samples or plug-ins are recoverable. |
| UI-8 | Cancellation and cache eviction; late thumbnails cannot replace a different selected file. | Rapidly scroll, change grid size, switch to list, preview and revoke access. The same item stays selected; failures show a fallback, not an unsolicited download. |
| UI-9 | F6: reject equal-size different bytes, report exact matches and avoid double counting hard links. | Compare two matches and reveal each path. The installer and duplicate screens provide evidence, not deletion or a guaranteed savings claim. |
| UI-10 | Command availability follows focus, scope, review state and history warnings. Preferences persist independently from authorization. | Use only menu commands and keyboard. Verify editing shortcuts inside search, Escape in sheets, Settings persistence and layout reset without losing grants. |
| UI-11 | Coalesce repeated notifications and suppress private metadata. Do not instantiate a second queue. | Deny notifications, close the last window during work, reopen via the companion and quit. Check progress consistency, in-app failures and no unapproved background execution. |
| UI-12 | F0: onboarding skip, valid returning scope, invalid bookmark, no silent enrollment. | Launch without Google Drive, scan an authorized folder, reopen and renew an expired grant. Check icon in Finder, Dock and About on supported systems. |
| UI-13 | Repeat regression cases for all included IDs, including stale account, pin and evidence state. | Complete the accessibility, performance, safety and release checks below. Report every unsupported configuration or deferred feature. |

## End-to-end checkpoints

### Guided decisions

- [ ] Guided A: freeze evaluation and scan dates, reverse entry order and repeat. Compare membership, priority, logical bytes and confidence. Test exactly 90 days, missing dates, skipped entries, overlapping checks, pins, partial account state and evidence expiration at exactly 900 seconds.
- [ ] From a signed-out launch, scan F6. A project sample must not appear again as old media. Inspect an older collection in Explorer, narrow the search and open backup review. Only explicitly selected visible files may enter review. Going back, inspecting or cancelling must not enqueue anything.
- [ ] Change accounts or roots mid-computation and rescan with a group open. No old result, selection or preview survives invalidation. Check both windows, keyboard navigation, partial scans and empty states.
- [ ] Guided backup: select two visible files. Change a file or pin during review, cancel during recheck, or try to add a source already queued. No partial batch should appear. On a successful confirmation, check the same plan ID and separate source fingerprints after reloading the journal.
- [ ] Choose a batch destination, override one row, relaunch and retry. Confirm the managed paths in Transfers, destination-specific reuse, older versions still restorable, and the same path on the next scheduled check. An older journal must default to the managed root.
- [ ] Build twice with the same signing identity. Sign in, relaunch and install the update. Check the same account and catalog return. Deny Keychain access and retry in the foreground. Do not treat an access error as sign-out or reset the account.
- [ ] Delay a guided job behind a larger upload. Expire a covering check, change a pin or lose the check on relaunch. The affected job must wait for fresh review without uploading; an unrelated manual backup must still work. Repeat with unchanged evidence as a control.
- [ ] Guided B/C: use the [Drive checks](DRIVE_ORGANIZATION.md). Require zero writes during preview and a separate approval of each revision. Check protected infrastructure, reconciliation after interruption, safe undo and fresh restore.
- [ ] Try a cancelled Picker result, inaccessible ID, missing parent, project sibling, two same-named destinations and a collision on a later page. Confirm the partial scope warning, no automatic selection, disabled default writes and account-isolated history.
- [ ] Review-only D: ambiguous sessions, pins and missing project assets never imply completion, replacement or removal eligibility. No Trash actions.

### First milestone: local workspace

- [ ] With F0, skip sign-in, choose a folder, start a scan and cancel. A cancelled first run must not show an empty successful result.
- [ ] Complete a scan, follow a category to Explorer, sort and filter, select multiple files, check totals, narrow to one, preview and inspect. Back restores the previous view without rescanning.
- [ ] Change roots during pending search work. Old results cannot appear under the new path. Disconnect an external test volume and verify the UI distinguishes unavailable from empty.
- [ ] Repeat using keyboard and VoiceOver, including a no-results recovery and a long filename. Check that search focus does not start Quick Look on Space.

### Connected milestone: separate simulated and live results

- [ ] First use F3/F4 and the existing simulated services. Switch from account A to B while a review is open; A's selections, quota, previews and pending actions must disappear. B must not resume A's work.
- [ ] In a separately authorized, disposable test environment, open the packaged app, sign in, quit and reopen, then verify account continuity after an updated package. Distinguish signed out, offline and unable to read account state. Record no secret values.
- [ ] With a dedicated test Drive and explicit consent, back up a disposable nested project, verify, import into a fresh test catalog and save an older version to a new test folder. Compare paths, empty directories, sizes and digests. Confirm the original remains intact.
- [ ] Change a target between review and install; confirm refusal to replace it. Repeat with Keep Both, Save As and Use This Copy. Check which associations changed and verify the Drive version still exists.
- [ ] Simulate full disk and revoked access through test doubles rather than filling a real volume. Confirm a completed installation is still reported even if its location or journal write fails.
- [ ] Opt in to a schedule, test changed and unchanged sources, pause and stop it. Confirm overlapping outputs block work and an inaccessible path cannot be forgotten. Cancelled reservations must not block later unrelated work.

## Visual and accessibility matrix

| Dimension | Required checks |
| --- | --- |
| OS and appearance | macOS 15 and macOS 26 or newer where available, light and dark, alternate accent, high contrast, Reduce Transparency and Reduce Motion. Document unavailable hardware; do not infer a pass from another OS. |
| Size and layout | Existing 1040 × 680 default, narrowest supported window and full screen. Exercise sidebar/inspector combinations, enlarged text, long localized labels, repeated names, long paths and right-to-left layout. No unreachable confirmations or overlapping buttons. |
| Keyboard | Visit every meaningful control, check visible focus, logical order and standard shortcuts. Return confirms only valid reviewed actions; Escape dismisses the active sheet. Focus returns to the initiating item. |
| VoiceOver | Read table headers, row name, size, state, selected counts and chart alternatives. Announce meaningful stage changes and actionable failures, not every byte. Mark decorative symbols as decorative. |
| Trust and privacy | State uses text or symbols as well as color. Explain disabled actions. Do not expose filenames in notifications, screenshots or shared diagnostic reports. No action removes originals. |

## Performance budget

These are **proposed targets, not measurements**. Run a release build using F5 on a recorded reference Mac. Separate cold start from warmed runs. Use Instruments (Time Profiler, Hangs, Allocations and animation instruments) and collect at least 20 samples per timed interaction. Record median and 95th percentile, not only the best result.

| Interaction | Proposed target | Measurement boundary |
| --- | --- | --- |
| Input feedback | p95 under 100 ms | Selection or command to first visible response; measure long operations separately. |
| Cached page change | p95 under 200 ms | Sidebar selection to first usable cached rows, without rescan. |
| Search 100,000 entries | p95 under 300 ms after debounce | Query dispatch to matching visible rows; also report debounce and end-to-end latency. |
| Scroll and preview | Aim for smooth 60 fps on a 60 Hz display | Repeat a fixed long scroll with and without transfers. Record hitches, missed frames and thumbnail cancellations. |
| Sustained use | No unbounded growth or duplicate workers | Repeat scan, search, grid scroll, account switch and window close cycles. Inspect retained objects and cache size after settling. |

Profile a missed target before changing the data model. Record fixture size, before/after values, regressions and any agreed exception. Correctness, account isolation and cancellation are not negotiable performance trade-offs.

## Release decision and review record

Block release for data loss risk, stale account actions, false verification, broken packaged sign-in, inaccessible critical actions or unrecoverable transfer state. Disable unfinished optional surfaces rather than presenting placeholders as working controls. Passing CI does not establish live Drive or accessibility results.

For each review, record: **UI IDs and commit · environment · fixture · steps · expected and observed result · command and exit code · sanitized visual evidence · automated / manual / live · pass / fail / not run · follow-up owner**. Update the existing help and release notes when labels or workflows ship. Re-run affected cases after each fix and attach the final macOS workflow link.