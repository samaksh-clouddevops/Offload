# Offload UI 2.0 — screen and interaction specifications

**Target design.** Read with the [delivery plan](UIUX.md), [implementation tracker](IMPLEMENTATION_TRACKER.md) and [acceptance checks](UI_ACCEPTANCE.md). All layout sizes are starting points in macOS points, not rigid constraints. All amounts, names and progress in previews must come from synthetic fixtures, never user data.

## UI-1 — Workspace

Keep the native `NavigationSplitView`. Use a sidebar, central workspace and optional trailing inspector. The inspector describes the current selection; it is not a third independent browser. Let the system draw window controls, title bar, sidebar and toolbar.

| Region | Proposed contents | Behavior |
| --- | --- | --- |
| Sidebar: Workspace | Overview, Recommendations, Storage Explorer, Smart Storage | Keep the selected route visible. Show the scan root in the content header; changing a page never changes the root. |
| Sidebar: Library | Music Projects, Media Library, Installers, Duplicates | Reuse the last completed snapshot. Make active filters visible, including those set by Overview. |
| Sidebar: Google Drive | Backups, Transfers | Badge Transfers with unfinished work; a separate labeled warning indicates items needing attention. When signed out, offer reconnection without exposing prior account records. |
| Toolbar | Sidebar toggle, Back/Forward, page title, contextual actions, search and inspector | Explorer: view options, filters, Back Up. Overview: Choose Folder and Rescan. Backups: Refresh and Save Locally. Put rare actions in an overflow menu. |
| Content | Current page, scope breadcrumb where meaningful, optional warning, primary list or chart | Prefer a single scrolling surface. Avoid a second oversized page title and permanent explanatory paragraphs above lists. |
| Inspector | Preview, metadata, reason, backup evidence and relevant actions | Show/hide via toolbar and View menu. Hide when inapplicable; remember visibility by window and destination. |
| Status bar | Item count, selected logical bytes, freshness and compact activity | Show scope-specific progress with Cancel. Link shared transfer activity to Transfers. Critical errors must also appear beside the affected action. |

**Sizing:** start at the existing 1040 × 680 window. Try a 200–240 sidebar and 280–340 inspector. When space is tight, collapse optional columns, then the inspector, before truncating primary actions. Respect explicit sidebar toggles. Keep the selected name, size and status usable. Allow review sheets to grow, wrap and scroll with confirmation controls reachable.

**Navigation:** record destination, root, folder trail, query, filters, sort, selection and scroll anchor in window history. Back/Forward restore still-valid state without starting a scan. On a changed root discard invalid file selections and previews. Never replay a confirmation, transfer or authorization prompt as history.

**Appearance:** use system fonts, SF Symbols, real file icons where accessible, semantic colors and monospaced numeric columns. Start with 4/8/12/16/24 spacing. Use the system accent for selection and primary actions; reserve warning and error colors for actionable states. Pair color with a label and symbol. Restrict category colors to charts and legends. Support macOS 15 using native materials; on macOS 26+ let supported system components adopt Liquid Glass. Do not put translucent panels behind dense file data.

## UI-2 — Storage Explorer and inspector

| Name | Size | Kind | Modified | Backup |
| --- | ---: | --- | --- | --- |
| Mix.wav | 240 MB | Audio | Today | Backed Up |
| Studio.mov | 1.2 GB | Video | Yesterday | Changes Pending |

The rows above illustrate layout only. Use a native `Table` with sortable headings, resizable columns and stable multi-selection. Offer Location, Last Accessed, Allocated Size and Project as optional columns. Sort by underlying values, not formatted labels. Treat unknown dates as unknown, and access time as filesystem metadata, not proof of use. Distinguish same-name files by parent location.

- **Search:** focus toolbar search with ⌘F. Search indexed paths within the current scope. Combine text with visible kind, size, date, project, pin and backup filters. Combine different filters with AND; alternatives in one filter with OR. Show a count and Clear Filters. Never silently widen scope.
- **Selection:** support Shift range and Command toggle. Sorting preserves IDs; filtering removes hidden items from actionable selection. Right-click inside the selection targets that set; outside targets that row. Show the exact count and logical size in review. No selection means no selection-only action.
- **Open and preview:** Space toggles Quick Look when file content has focus. Double-click opens an available file or drills into a folder. Reveal in Finder and Copy Path remain available for authorized local items. Validate access before preview; offer Locate or Reauthorize rather than downloading missing content.
- **Back up:** use the existing review sheet from toolbar, context menu or a supported drop. Dropping files proposes a selection; it never starts an upload. Distinguish Back Up Selection from Back Up Containing Folder. Explain when the account, active operation or transfer history blocks confirmation.

| Selection | Inspector content | Primary actions |
| --- | --- | --- |
| None | Scope, scan date, item count, skipped count | Choose Folder or Rescan |
| One file | Preview, kind, logical and allocated size, location, dates, project, recommendation and reason, current Drive evidence and pin | Quick Look, Reveal, Save to Google Drive…, Check Contents when associated |
| Multiple files | Selected count, logical total, kind distribution and verified/unverified counts; no misleading combined preview | Review selected backups; make excluded or unavailable items explicit |
| Folder | Indexed descendants, largest children, partial-scan caveat, coverage and schedule if known | Open breakdown, review folder backup or explicitly configure a schedule |

## UI-3 — Overview

Show scope and freshness first, then the top recommendation with **Review Files** and **See All**, one volume capacity bar and indexed categories. Keep the local experience useful without Google. Make category labels and values keyboard reachable. A selected folder is not the entire volume.

### Recommendations inbox

Show the reason, confidence, scope, indexed count and logical bytes for each group. Empty means no matching suggestions in this scan, not that all content is backed up. Distinguish missing scope, loading, failure and a partial scan. Open Explorer with the precise member set, no preselection and a visible way back. Changing scope or account must not leave a stale group actionable.

- **Back Up to Drive** (not “Move”) keeps originals. Inspect the actual files first. Explicit folder backup may include more than the indexed selection and requires its own existing review.
- **Review Local Versions** starts with project member inspection. Keep projects local and show dependency uncertainty. Do not claim a newest editable version or display Trash actions.
- **Organize Drive** arrives with Guided B only. Label partial access and compare editable trees. Guided C adds separate approval, partial results and conditional Undo in **Activity → Plan History**. Hide unavailable destinations; see [boundaries](DRIVE_ORGANIZATION.md).

| Figure | Source and meaning | Missing or partial data |
| --- | --- | --- |
| Volume space | Total and available capacity from the same volume and observation; used is their difference when valid. | Omit the ratio when unavailable or inconsistent. Never fill the rest of the bar with guessed categories. |
| Indexed contents | Logical bytes of entries in the completed snapshot for the selected scope, grouped once per path. | Show skipped or inaccessible count, exclusions and scan date. Keep this chart separate from volume usage. |
| Verified coverage | Logical bytes of matching indexed paths with current local and Drive evidence, divided by indexed logical bytes in the same scope. | Label as verified share of indexed bytes. With no checks, unknown account, unreadable pin history or zero denominator, show unavailable, not 0% or 100%. |
| Allocation for review | Conservative estimate from applicable core analysis. Do not add logical totals, duplicate groups and overlapping estimates together. | Explain APFS sharing, hard links, unresolved pins and project exclusions. Never label an estimate as guaranteed free space. |

Each insight includes a reason, evidence date, affected scope, a named proposed operation and a matching action button. Prefer **Back Up Project**, **Back Up Media**, **Restore to Original Location**, **Compare Revisions** or **Keep Local** over a generic **Review**. Use **Review Move to Trash** only for a separately gated destructive decision. Drill-down must reproduce the displayed population. Keep the last complete scan visible during refresh and label it as previous; do not show it under a different root.

## UI-4 — Smart Storage

Keep **Folders**, **Apps & caches** and **Review** distinct. The app survey is separate, optional and may inspect locations outside the current folder. Explain its scope before starting. Show cancellation, skipped locations and whether results are in memory.

- In Folders, offer ranking, detailed table and later a treemap driven by the same immediate-child breakdown. **Files here** represents direct files, not another copy of descendants. Use breadcrumbs and Up to return to the exact parent.
- Show numeric values alongside bars. Label ranking bars as relative to the largest row; size treemap tiles by logical bytes. A selected tile highlights the matching table entry. Group tiny tiles into a navigable remainder. Handle an empty or all-zero dataset without division by zero.
- Review separates caches, temporary items, project cautions and verified file contents. Keep the original Drive verification time on local pin checks. Offer Check Backup Contents and explain why checks can expire or estimates be hidden.

## UI-5 — Backups and Save Locally

Show the current account, available quota if known, last complete refresh and a compact connection state. Display Offload-managed backups only. Default to the latest version per account and stable series ID. Keep ungrouped legacy records separate, even with identical names. The inspector exposes a dated version list, file count, size, last check, remembered location, pin and relevant schedule.

| State | What the user sees | Next action |
| --- | --- | --- |
| Signed out | Local work remains available; no previous account's rows or quota | Connect Google Drive |
| Account cannot be read | Connection could not be checked; do not imply the user signed out | Retry or open account settings; do not reset history |
| Known account, offline | Dated cached catalog, clearly stale; no implied current verification | Retry refresh or inspect an authorized existing copy |
| Connected, no versions | Explain the managed-backup scope | Save to Google Drive… or Refresh Catalog |
| Account changed | Clear old selections, reviews, previews, pins and pending account-specific UI | Load only the new account's records |

**Upload review:** identify destination account, selected roots, ignored or nested selections, file count, bytes, quota uncertainty and progress during inspection. Allow cancellation. Only explicit confirmation queues work. Automatic backup needs separate consent, folder, interval and a statement that Offload must be running.

**Local restore:** when Offload has a trusted local origin record, **Restore to Original Location** targets that path directly and shows transfer progress. Never overwrite a different existing item; report the conflict and offer **Save to Another Folder…**. Imported backups with no trusted local origin use explicit destination selection. Preserve the [Drive action contract](../GoogleDriveSync.md).

| Condition | Primary action and outcome |
| --- | --- |
| Verified identical | **Use This Copy** rechecks the original target without downloading. |
| Recorded original path is empty and writable | **Restore to Original Location** downloads, verifies and installs exclusively at that path. |
| New destination selected | **Save to Another Folder** downloads, verifies and installs exclusively. **Save As…** exports without changing the remembered location. |
| Existing or inconclusive | Preserve the existing item and report a conflict. **Save to Another Folder…** can create a separate copy; never replace or merge. |
| Missing grant, shortage or changed target | Explain the affected location, request renewed access, Check Again or Choose Folder. Do not silently use another volume. |
| Installation finished, location write failed | Show the installed path and **Repair Location**. Never present this as a failed download. |

## UI-6 — Transfers

Group **Active**, **Queued**, **Needs Attention** and **History**. Keep schedules and Review Exclusions reachable without mixing future checks with queued jobs. Show direction, name, phase, byte progress, verified items and a specific action. Treat pin state, local availability, remote verification and transfer state as separate facts.

- Measure speed from acknowledged bytes over elapsed active time. Reset samples after a pause, restart or offset change. Omit ETA when totals are unknown, samples unstable or during verification. Finishing byte transfer is not completion.
- Keep multiple project and media backups in one durable queue. Show a per-item and batch rate/progress summary; allow independently cancelling or retrying a project. Queue approval and source identity remain item-specific.
- Active uploads can pause or cancel. Interrupted uploads need Resume; interrupted downloads need fresh destination review. Do not advertise download byte resume. Expose Retry and explain what will be checked again.
- If a journal write fails, show the stopped queue and Retry Saving History. If history is unreadable, keep Retry Reading, confirmed preservation/reset and untracked Save Locally available. Cancellation remains reachable. Compaction affects history only.
- Keep routine progress compact outside Transfers. Show persistent failures beside recovery actions. Dismissing a notification, hiding the sidebar or closing an inspector never cancels a job.

## UI-7 to UI-9 — Library views

| ID | Primary surface | Selection and guardrails |
| --- | --- | --- |
| UI-7 | **Music Projects:** project name, recognizable DAW where supported, folder size, file count, latest known change and backup state. Expand to members. | Show the exact proposed root before backup. Label directory-based association, unverified external samples, plug-ins and licenses. A verified folder does not establish that a session will reopen. |
| UI-8 | **Media Library:** responsive grid and table, thumbnail-size control, kind/date/folder filters, optional duration and resolution. | Use Quick Look thumbnails and native media metadata only for accessible local content. Load on demand, cancel offscreen work and bound caches. Use a file icon on failure. Preserve selection when switching views. |
| UI-9 | **Duplicates:** group hash-confirmed matches, select two to compare previews, paths, sizes, dates, project context and evidence. **Installers:** show type, location and replacement uncertainty. | Equal size alone is not a match. Distinguish known hard links and unknown shared allocation. Installer removal is an exact selection, evidence review and explicit macOS Trash action behind the cleanup gate; never permanently delete. |

**Music Projects batch and automation:** support multi-selection and persistent per-project queueing. Offer opt-in automatic backup for explicitly selected project roots. After verification, keep the project listed with its local/cloud state and an optional separate local Trash review. Restore to the trusted original path when possible. See [creator workflow requirements](CREATOR_WORKFLOWS_AND_ACTIONS.md).

**Media Library:** offer **Back Up Selected** and **Back Up All Eligible Media**, then a separate review of verified local copies. Do not clear local files as an upload side effect. Report partial failures and only offer Trash for successfully verified items after the cleanup gate.

## UI-10 to UI-12 — Mac integration and identity

**Commands (UI-10).** Use the focused window's selection and the same availability rules as toolbar and contextual actions. Respect text-field editing and active sheets. Keep standard system menus, including Window and Help.

| Menu | Commands and suggested shortcuts |
| --- | --- |
| Offload / File | About, Settings (⌘ + comma), New Window ⌘N, Choose Folder ⌘O, Scan This Mac, Rescan or Refresh ⌘R where appropriate |
| Edit / View | Select All ⌘A, Find ⌘F, icon/list ⌘1 / ⌘2 when supported, toggle sidebar ⌥⌘S and inspector ⌥⌘I |
| Go / Backup | Back ⌘[, Forward ⌘], Enclosing Folder, Save to Google Drive…, Save Locally…, Check Contents, Show Transfers |
| Help | Getting Started, Backup Safety, troubleshooting and explanation of scan exclusions |

Use a native Settings scene. Group implemented preferences into General, Scanning, Google Drive, Backups, Transfers and Privacy. Link to schedule and recovery management rather than duplicating them. Make defaults and reset scope explicit. Never clear grants or history as part of resetting layout.

**Companion (UI-11).** Optional menu bar item reads the shared state, opens the relevant window and explains when automation runs. Request notification permission only when enabled. Coalesce failures, omit filenames, paths and account details on the lock screen, and handle denied permission in-app. Quit stops app-owned work; no implicit login item.

**First run (UI-12).** Offer Choose Folder, Scan This Mac with exclusions, or Skip. Explain local analysis and optional Drive connection in plain language. Show what will be read before seeking permission. Returning users resume a valid scope; an expired bookmark gets a reauthorization prompt. Package an original icon, verify Finder/Dock/About rendering and provide version and Help links.

## UI-13 — Consistency review

Every page needs useful empty, loading, cancelled, unavailable, failed and completed states where applicable. Prefer a short explanation and one next action over a technical dump. Provide keyboard alternatives to hover, drag and charts. Respect VoiceOver, contrast, motion and transparency preferences. See [UI acceptance checks](UI_ACCEPTANCE.md) for the release matrix.

Apple references: [sidebars](https://developer.apple.com/design/human-interface-guidelines/sidebars), [tables](https://developer.apple.com/design/human-interface-guidelines/lists-and-tables), [keyboard conventions](https://developer.apple.com/design/human-interface-guidelines/keyboards) and [SwiftUI design guidance](https://developer.apple.com/videos/play/wwdc2025/323/).
