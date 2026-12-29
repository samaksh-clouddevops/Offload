import SwiftUI
import OffloadCore
import CryptoKit

// One owner across windows, independent of the currently visible sidebar page.
@MainActor @Observable final class CloudLibrary {
    static let shared = CloudLibrary()
    let cloud = CloudWorkspace.shared
    private var opened = false
    private(set) var signedIn = false
    private(set) var accountUnavailable = false
    private(set) var catalog: BackupCatalog?
    private(set) var job: Task<Void, Never>?
    private(set) var progress: RestoreProgress?
    private(set) var saved: LocalSave?
    private(set) var retry: SaveReviewRequest?
    private(set) var status = ""
    private(set) var stale = true
    private(set) var book: TransferBook?
    private(set) var unreadableHistory = false
    private(set) var unsavedHistory = false
    var historyWarning: String? {
        if unreadableHistory { return "Transfer history is unreadable. Automatic work is off. Save Locally is available without transfer history. See Transfers to recover." }
        if unsavedHistory { return "Transfer history was not saved. The queue is stopped. Check free space and retry saving in Transfers before quitting." }
        return nil
    }
    private var inspectionID: UUID?
    private(set) var checks: [UUID: BackupCheck] = [:]
    private(set) var projects = [ProjectArchive]()
    private(set) var projectIssue: String?
    private(set) var projectVerification = [UUID: Date]()
    private var plans: [UUID: RestorePlan] = [:]
    private var lastWrite = Date.distantPast
    private var lastPinCheck = Date.distantPast
    private var active: UUID?
    private let signals = ProjectConditionsMonitor()
    private let watcher = ScheduleWatcher()
    private var watchAccount: String?
    private var watchIDs = Set<UUID>()
    private var watchRevision = 0
    private var changes = FolderChanges()
    private var refreshRetry: UploadRetry?
    private(set) var monitored = Set<UUID>()
    private(set) var watchChanges = UserDefaults.standard.bool(forKey: "watchScheduledFolders")
    private(set) var retryUploads = UserDefaults.standard.bool(forKey: "retryNetworkUploads")
    private(set) var offline = false
    private(set) var samples = TransferSamples()
    var canReviewBackup: Bool {
        signedIn && catalog != nil && !accountUnavailable && historyWarning == nil && (job == nil || active != nil)
    }
    private var stopping: TransferState?
    var transfers: [Transfer] { book?.jobs ?? [] }
    var rules: [BackupSchedule] { book?.schedules ?? [] }
    var pins: Set<UUID> { book?.pins ?? [] }
    // One fixed-size value per guided job, independent of how many versions are pinned.
    var pinDigest: Data {
        let ids = pins.map(\.uuidString).sorted().joined(separator: ",")
        return Data(SHA256.hash(data: Data(ids.utf8)))
    }

    func open() {
        guard !opened else { return }
        opened = true
        signals.start { [weak self] in
            guard let self else { return }
            self.offline = self.signals.online == false
            self.tick()
        }
        Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                guard let self else { return }
                self.tick()
            }
        }
        retryAccount()
    }

    func didWake() {
        syncWatches(restart: true)
        tick()
    }

    func setWatching(_ enabled: Bool) {
        watchChanges = enabled
        UserDefaults.standard.set(enabled, forKey: "watchScheduledFolders")
        syncWatches()
    }

    func setRetryUploads(_ enabled: Bool) {
        retryUploads = enabled
        UserDefaults.standard.set(enabled, forKey: "retryNetworkUploads")
        if !enabled {
            refreshRetry = nil
            pauseDisabledRetries()
        }
        tick()
    }

    private func pauseDisabledRetries() {
        guard !retryUploads, transfers.contains(where: { $0.state == .queued && $0.networkRetry != nil }) else { return }
        book?.pauseNetworkRetries()
        persistOutcome()
    }

    private func syncWatches(restart: Bool = false) {
        let account = catalog?.accountKey
        let enabled = watchChanges && historyWarning == nil && signedIn ? rules.filter { !$0.paused } : []
        let ids = Set(enabled.map(\.id))
        let reset = restart || account != watchAccount
        guard reset || ids != watchIDs else { return }
        if reset { changes = FolderChanges(); monitored = [] }
        changes.retain(ids)
        monitored.formIntersection(ids)
        // A fresh stream cannot tell us what happened while it wasn't listening.
        for id in ids.subtracting(reset ? [] : watchIDs) { changes.observe(id) }
        watchIDs = ids; watchAccount = account; watchRevision += 1
        let revision = watchRevision
        Task {
            let started = await watcher.update(enabled, revision: revision, restart: reset) { [weak self] id in
                Task { @MainActor in
                    guard let self, self.watchAccount == account, self.watchIDs.contains(id) else { return }
                    self.changes.observe(id)
                }
            }
            if revision == watchRevision { monitored = started }
        }
    }

    func checkSchedulesNow() {
        let ids = Set(rules.filter { !$0.paused }.map(\.id))
        guard !ids.isEmpty else { return }
        do {
            try change { $0.requestChecks(ids) }
            changes.consume(ids)
            tick()
        } catch { status = error.localizedDescription }
    }

    func retryAccount() {
        run("Reading saved backups…") {
            try await self.reload()
            guard self.signedIn else { return }
            try await self.reconcileDownloads()
            try await self.checkPins()
            try await self.refresh()
        }
    }

    private func reload() async throws {
        signedIn = try await cloud.connected()
        let next = signedIn ? try await cloud.cachedCatalog() : nil
        if catalog?.accountKey != next?.accountKey || next == nil {
            refreshRetry = nil
            projects = []; projectVerification = [:]; projectIssue = nil
            book = nil; checks = [:]; plans = [:]; saved = nil; retry = nil; stale = true
            unsavedHistory = false; unreadableHistory = false
            do { book = try next?.loadTransfers() }
            catch { unreadableHistory = true }
        }
        catalog = next
        accountUnavailable = false
        pauseDisabledRetries()
        syncWatches()
        await loadProjects()
    }

    func loadProjects(reconcile: Bool = false) async {
        guard let account = catalog?.accountKey else { return }
        do {
            let records = try await cloud.projectRecords(account: account, reconcile: reconcile)
            guard catalog?.accountKey == account else { return }
            projects = records; projectIssue = nil
        } catch {
            if catalog?.accountKey == account && !Task.isCancelled { projectIssue = error.localizedDescription }
        }
    }

    func verified(_ project: ProjectArchive, at now: Date) -> Bool {
        guard !stale, signedIn, !accountUnavailable, historyWarning == nil, projectIssue == nil,
              catalog?.accountKey == project.account, item(project.id) != nil,
              let date = checks[project.id]?.remoteVerified ?? projectVerification[project.id] else { return false }
        return now >= date && now.timeIntervalSince(date) < BackupCheck.lifetime
    }

    func recoverHistory(reset: Bool) {
        guard job == nil, let catalog, unreadableHistory else { return }
        do {
            book = try reset ? catalog.recoverTransfers() : catalog.loadTransfers()
            unreadableHistory = false
            pauseDisabledRetries()
            status = "Transfer history ready."
            tick()
        } catch { status = "Could not read or preserve transfer history. Check disk space and permissions." }
    }

    private func persistOutcome() {
        guard let catalog, let book else { return }
        do {
            try catalog.persist(book)
            unsavedHistory = false
        } catch { unsavedHistory = true }
    }

    func retryHistoryWrite() {
        guard job == nil, unsavedHistory else { return }
        persistOutcome()
        if !unsavedHistory { status = "Transfer history saved."; tick() }
    }

    func compactHistory() {
        guard job == nil else { return }
        do {
            let before = transfers.count
            try change { $0.compactHistory() }
            status = "Removed \(before - transfers.count) redundant history entries. Backups and files are unchanged."
        } catch { status = error.localizedDescription }
    }

    private func change(_ edit: (inout TransferBook) throws -> Void) throws {
        if let historyWarning { throw ArchiveFailureUI.history(historyWarning) }
        guard let catalog, var next = book, next.account == catalog.accountKey else {
            throw ArchiveFailureUI.noAccount
        }
        try edit(&next)
        try catalog.persist(next)
        book = next
    }

    func refresh() async throws {
        status = "Refreshing Google Drive backups…"
        stale = true; projectVerification = [:]; checks = checks.filter { $0.value.remoteVerified == nil }
        let skipped: Int
        do { skipped = try await cloud.recover() }
        catch {
            // Only URL failures go through driveUnavailable to calculate another delay.
            if !(error is URLError) { refreshRetry = nil }
            throw error
        }
        refreshRetry = nil
        // First sign-in loads a new account and resets its state before we mark it fresh.
        try await reload()
        stale = skipped > 0
        await loadProjects(reconcile: true)
        status = skipped == 0 ? "Catalog refreshed." : "Skipped \(skipped) invalid or conflicting Drive records."
    }

    private func driveUnavailable(_ error: Error) {
        stale = true; checks = [:]; projectVerification = [:]
        // Project schedules require a fresh catalog even when the interruption
        // happened during inspection rather than the startup refresh.
        refreshRetry = retryUploads && !Task.isCancelled && rules.contains { !$0.paused && $0.conditions != nil }
            ? UploadRetry(error: error, previous: refreshRetry) : nil
    }

    func run(_ label: String, keeping result: LocalSave? = nil, activity: ProcessInfo.ActivityOptions? = nil,
             operation: @escaping @MainActor () async throws -> Void) {
        guard job == nil else { return }
        if let result { saved = result }
        else if saved?.needsRepair != true { saved = nil }
        retry = nil; status = label
        job = Task {
            // The job, not a window, owns App Nap protection. Never hold it between attempts.
            let token = activity.map { ProcessInfo.processInfo.beginActivity(options: $0, reason: label) }
            defer { if let token { ProcessInfo.processInfo.endActivity(token) } }
            do {
                try await operation()
                if status == label { status = "" }
            } catch {
                if error is URLError { driveUnavailable(error) }
                status = Task.isCancelled || error is CancellationError ? "Cancelled." : error.localizedDescription
            }
            self.inspectionID = nil
            do { try await reload() }
            catch {
                accountUnavailable = true; signedIn = false; projects = []; projectVerification = [:]
                catalog = nil; book = nil; checks = [:]; saved = nil; retry = nil; stale = true; status = error.localizedDescription
                syncWatches()
            }
            job = nil
            pump()
        }
    }

    func enqueue(_ batch: BackupBatch, minutes: Int?, approvals: [String: GuidedApproval]? = nil,
                 locations: [String: BackupLocation], conditions: ProjectConditions? = nil,
                 projectScan: ScanStamp? = nil) throws {
        guard canReviewBackup, batch.account == catalog?.accountKey else { throw ArchiveFailureUI.noAccount }
        guard batch.items.allSatisfy({ locations[$0.id] != nil }) else { throw GuidedSelection.Changed() }
        var projectApprovals: [GuidedApproval]?
        if let approvals {
            guard minutes == nil, batch.skipped.isEmpty, let plan = approvals.values.first?.plan,
                  approvals.allSatisfy({ $0.value.plan == plan && $0.key == $0.value.source })
            else { throw GuidedSelection.Changed() }
            if batch.items.count == 1, let item = batch.items.first, item.project != nil {
                guard !stale, approvals.values.allSatisfy({ $0.source.hasPrefix(item.id + "/") && $0.location == locations[item.id] })
                else { throw GuidedSelection.Changed() }
                projectApprovals = approvals.values.sorted { $0.source < $1.source }
            } else {
                guard approvals.count == batch.items.count, batch.items.allSatisfy({ !$0.folder && approvals[$0.id]?.location == locations[$0.id] })
                else { throw GuidedSelection.Changed() }
            }
        }
        let batchID = batch.items.count > 1 ? UUID() : nil
        try change { book in
            for item in batch.items {
                guard let location = locations[item.id] else { throw GuidedSelection.Changed() }
                if let minutes {
                    guard !book.schedules.contains(where: { $0.grant.identity == item.grant.identity }) else {
                        throw ArchiveFailureUI.enrolled
                    }
                    book.schedules.append(try BackupSchedule(item, minutes: minutes, location: location,
                                                             conditions: conditions, projectScan: projectScan))
                } else {
                    let previous = book.jobs.count
                    book.enqueue(item, approval: approvals?[item.id], location: location, batchID: batchID,
                                 projectApprovals: projectApprovals)
                    if book.jobs.count == previous { throw ArchiveFailureUI.duplicateUpload }
                }
            }
        }
        tick()
    }

    func save(_ item: BackupSummary, using plan: RestorePlan) {
        let entry = Transfer(item, plan: plan)
        if unreadableHistory, catalog?.accountKey == entry.account {
            // Do not replace a damaged journal just to recover a verified local copy.
            run("Saving without transfer history…", activity: .userInitiated) {
                self.active = entry.id; self.plans[entry.id] = plan
                defer { self.active = nil; self.plans[entry.id] = nil; self.progress = nil }
                _ = try await self.perform(entry)
                self.checks[item.id] = nil
            }
            return
        }
        do {
            try change { book in
                guard book.account == entry.account else { throw ArchiveFailureUI.noAccount }
                for i in book.jobs.indices where book.jobs[i].state == .waiting && !book.jobs[i].upload &&
                    book.jobs[i].version == item.id && book.jobs[i].target == entry.target {
                    book.jobs[i].state = .cancelled; book.jobs[i].detail = "Replaced by a fresh review"
                }
                book.jobs.append(entry)
            }
            plans[entry.id] = plan
            pump()
        } catch { status = error.localizedDescription }
    }

    func control(_ entry: Transfer, _ state: TransferState) {
        guard entry.account == book?.account, let current = transfers.first(where: { $0.id == entry.id }),
              current.state == entry.state || (current.state.active && entry.state.active),
              current.state != .cancelled, current.state != .complete else { return }
        if entry.id == active {
            stopping = state; job?.cancel(); return
        }
        if state == .paused || state == .cancelled {
            guard let i = transfers.firstIndex(where: { $0.id == entry.id && $0.state != .complete }) else { return }
            book?.jobs[i].state = state
            book?.jobs[i].networkRetry = nil
            book?.jobs[i].detail = ""
            if state == .cancelled { plans[entry.id] = nil }
            persistOutcome()
            pump()
            return
        }
        do {
            try change { book in
                guard let i = book.jobs.firstIndex(where: { $0.id == entry.id }), book.jobs[i].state != .complete else { return }
                book.jobs[i].state = state; book.jobs[i].detail = ""
                book.jobs[i].networkRetry = nil
            }
            pump()
        } catch { status = error.localizedDescription }
    }

    func pauseAllTransfers() {
        guard let account = book?.account else { return }
        let pending = transfers.filter { $0.account == account && ($0.state.active || $0.state == .queued) }
        guard !pending.isEmpty else { return }
        do {
            try change { book in
                for i in book.jobs.indices where book.jobs[i].account == account && book.jobs[i].state == .queued {
                    book.jobs[i].state = .paused
                    book.jobs[i].detail = ""
                }
            }
            if let current = pending.first(where: { $0.state.active }) {
                control(current, .paused)
            } else {
                status = "Paused \(pending.count) pending transfers. They’re saved and can be resumed later."
            }
        } catch { status = error.localizedDescription }
    }

    private func waiting(_ rule: BackupSchedule) -> String? {
        guard let conditions = rule.conditions else { return nil }
        guard signedIn, !stale, !accountUnavailable else { return "Refresh Drive to resume project protection" }
        return signals.reason(conditions)
    }

    private func dispatchable(_ entry: Transfer) -> Bool {
        guard entry.state == .queued else { return false }
        if entry.upload && offline { return false }
        if let retry = entry.networkRetry {
            guard entry.upload, retry.ready(at: Date(), online: signals.online, enabled: retryUploads) else { return false }
        }
        guard let id = entry.schedule else { return true }
        guard let rule = rules.first(where: { $0.id == id }), !rule.paused else { return false }
        return waiting(rule) == nil
    }

    private func pump() {
        guard job == nil, historyWarning == nil, let entry = transfers.first(where: { dispatchable($0) }) else { return }
        do {
            try change { book in
                guard let i = book.jobs.firstIndex(where: { $0.id == entry.id }) else { return }
                book.jobs[i].state = .running; book.jobs[i].detail = "Checking…"
            }
        } catch { status = error.localizedDescription; return }
        active = entry.id; stopping = nil; samples = TransferSamples()
        run(entry.upload ? "Checking backup…" : "Preparing local copy…",
            activity: entry.schedule == nil ? .userInitiated : .userInitiatedAllowingIdleSystemSleep) {
            defer { self.active = nil; self.progress = nil; self.plans[entry.id] = nil }
            let version: UUID
            do { version = try await self.perform(entry) }
            catch {
                if !Task.isCancelled, self.stopping == nil, self.retryUploads, self.historyWarning == nil,
                   let i = self.transfers.firstIndex(where: { $0.id == entry.id }),
                   self.book?.jobs[i].deferUpload(after: error) == true {
                    self.driveUnavailable(error)
                    self.status = self.transfers[i].detail
                    self.persistOutcome()
                    if self.unsavedHistory { TransferAlerts.notify() }
                    return
                }
                let needsReview = !entry.upload || error is GuidedSelection.Changed || error is ProjectArchiveReview.Changed
                let state: TransferState = Task.isCancelled ? (self.stopping ?? .cancelled) : (needsReview ? .waiting : .failed)
                if !entry.upload, let plan = self.plans[entry.id], let item = self.item(entry.version) {
                    self.retry = SaveReviewRequest(item, retrying: plan)
                }
                if state == .paused {
                    self.status = self.unsavedHistory
                        ? "Upload paused because transfer progress could not be saved. Check disk space and permissions before resuming."
                        : "Upload paused. Resume in Transfers."
                    self.finish(entry, state: state, detail: self.status, version: nil)
                    return
                }
                let reason = error is URLError ? "Drive unavailable. Check the connection and retry." : error.localizedDescription
                let detail = state == .queued ? self.status : (state == .failed || state == .waiting ? reason : state.rawValue)
                self.finish(entry, state: state, detail: detail, version: nil)
                if state == .queued { return }
                throw error
            }
            if !entry.upload, let remote = self.checks[version]?.remoteVerified,
               self.projects.contains(where: { $0.id == version }) {
                self.projectVerification[version] = remote
            }
            self.checks[version] = nil
            if let source = entry.input?.project {
                let verified = Date()
                self.projectVerification[version] = verified
                self.checks[version] = await Task.detached(priority: .utility) {
                    source.completedCheck(version: version, verified: verified)
                }.value
            } else if let input = entry.input, input.mediaFolders != nil {
                let verified = Date()
                self.checks[version] = await Task.detached(priority: .utility) {
                    try? input.completedMediaCheck(version: version, verified: verified)
                }.value
            }
            if entry.upload { self.status = "Backup verified. See Transfers for individual results." }
            self.finish(entry, state: .complete, detail: version != entry.id && entry.upload ? "Unchanged · verified" : "Verified", version: version)
        }
    }

    private func perform(_ entry: Transfer) async throws -> UUID {
        if let input = entry.input {
            if let approvals = entry.projectApprovals {
                let digest = pinDigest, now = Date()
                guard !stale, catalog?.accountKey == entry.account, input.project != nil, entry.schedule == nil,
                      !approvals.isEmpty, approvals.allSatisfy({ proof in
                          proof.source.hasPrefix(input.id + "/") && proof.location == entry.location &&
                          proof.isCurrent(path: proof.source, pinDigest: digest, checks: checks, at: now)
                      }) else { throw GuidedSelection.Changed() }
            }
            if let approval = entry.approval {
                guard !stale, catalog?.accountKey == entry.account, entry.schedule == nil, !input.folder,
                      approval.isCurrent(path: input.id, pinDigest: pinDigest, checks: checks, at: Date())
                else { throw GuidedSelection.Changed() }
            }
            let last = book?.latest(input.grant, in: entry.location)
            let previous = last?.input?.mediaFolders == input.mediaFolders ? last?.version : nil
            let rule = entry.schedule.flatMap { id in rules.first { $0.id == id } }
            return try await cloud.archive(entry, previous: previous, scheduledBy: rule) { update in
                Task { @MainActor in self.record(entry.id, update) }
            }
        }
        guard let item = item(entry.version), let plan = plans[entry.id] else { throw ArchiveFailureUI.review }
        saved = try await cloud.saveLocally(item, using: plan) { event in
            Task { @MainActor in
                guard self.active == entry.id else { return }
                self.progress = event
                self.record(entry.id, TransferUpdate(event))
            }
        }
        return item.id
    }

    private func record(_ id: UUID, _ update: TransferUpdate) {
        guard active == id, let i = transfers.firstIndex(where: { $0.id == id }) else { return }
        if update.state == .running {
            samples.acknowledge(update.bytes, at: ProcessInfo.processInfo.systemUptime,
                                reset: update.resetRate || transfers[i].state != .running)
        } else if transfers[i].state == .running { samples = TransferSamples() }
        book?.jobs[i].apply(update)
        guard Date().timeIntervalSince(lastWrite) >= 1, let book else { return }
        do { try catalog?.persist(book); lastWrite = Date() }
        catch {
            unsavedHistory = true
            if stopping == nil { stopping = transfers[i].upload ? .paused : .waiting }
            job?.cancel()
        }
    }

    private func finish(_ entry: Transfer, state: TransferState, detail: String, version: UUID?) {
        book?.finish(entry.id, state: state, detail: detail, version: version,
                     needsRepair: !entry.upload && saved?.needsRepair == true)
        persistOutcome()
        if state == .failed || state == .waiting || unsavedHistory || (!entry.upload && saved?.needsRepair == true) {
            TransferAlerts.notify()
        }
    }

    func item(_ version: UUID) -> BackupSummary? { catalog?.versions.first { $0.id == version } }

    func associated(_ entry: Entry) -> Transfer? {
        transfers.last { job in
            !job.export && job.state == .complete && (entry.id == job.target || entry.id.hasPrefix(job.target + "/"))
        }
    }

    func label(_ entry: Entry, at now: Date) -> String {
        if let current = transfers.first(where: { ($0.state.active || $0.state == .queued) &&
            (entry.id == $0.target || entry.id.hasPrefix($0.target + "/")) }) { return current.state.rawValue.capitalized }
        let last = associated(entry)
        let check = checks.values.lazy.filter { $0.covers(entry) }.max { $1.supersedes($0, at: now) }
        let status = check?.status(for: entry, at: now) ?? (last == nil && !stale ? .local : .unknown)
        let pinned = pins.contains { id in checks[id]?.covers(entry) == true || id == last?.version }
        return status.rawValue + (pinned ? " · Pinned" : "")
    }

    func togglePin(_ item: BackupSummary) {
        guard catalog?.versions.contains(item) == true else { return }
        do {
            try change { book in
                if !book.pins.insert(item.id).inserted { book.pins.remove(item.id) }
            }
            if pins.contains(item.id) { verify([item], drive: false) }
        } catch { status = error.localizedDescription }
    }

    private func inspection(_ label: String) -> @Sendable (InspectionProgress) -> Void {
        let id = UUID()
        inspectionID = id
        status = label
        return { [weak self] report in
            Task { @MainActor in
                guard let self, self.inspectionID == id else { return }
                self.status = "\(label) · \(report.name) · \(report.files) files · \(bytes(report.bytes)) · \(Int(report.seconds))s"
            }
        }
    }

    @discardableResult private func inspect(_ item: BackupSummary, drive: Bool, label: String) async throws -> BackupCheck {
        let grant = transfers.last { $0.version == item.id && $0.upload && $0.state == .complete }?.input?.grant
        let previous = checks.removeValue(forKey: item.id)
        defer { inspectionID = nil }
        let local = try await cloud.check(item, source: grant, verifyDrive: drive, inspection: inspection(label))
        let result = drive ? local : local.retainingRemote(from: previous)
        checks[item.id] = result
        if drive { book?.checks[item.id] = result.remoteVerified }
        return result
    }

    func verify(_ items: [BackupSummary], drive: Bool = true) {
        run("Checking file contents…") {
            let start = ProcessInfo.processInfo.systemUptime
            var verified = 0, unavailable = 0, failures = [String]()
            if drive {
                for item in items { self.checks[item.id] = nil; self.projectVerification[item.id] = nil }
            }
            defer { if drive { self.persistOutcome() } }
            // Check newer versions last so old versions of the same path don't mask them.
            for (index, item) in items.sorted(by: { $0.archived < $1.archived }).enumerated() {
                try Task.checkCancellation()
                do {
                    let result = try await self.inspect(item, drive: drive, label: "Checking \(index + 1)/\(items.count) · \(item.name)")
                    if drive ? result.remoteVerified != nil : result.local == .identical { verified += 1 }
                    else { unavailable += 1 }
                } catch let error as BackupItemFailure {
                    if drive { self.book?.checks[item.id] = nil }
                    failures.append("\(item.name): \(error.localizedDescription)")
                }
            }
            let elapsed = Int(ProcessInfo.processInfo.systemUptime - start)
            self.status = "\(drive ? "Drive" : "Local") check: \(verified) verified · \(unavailable) unavailable · \(failures.count) failed · \(elapsed)s"
            if let first = failures.first { self.status += " · \(first)" }
            if items.contains(where: { item in self.projects.contains { $0.id == item.id && $0.state != .archived } }) {
                await self.loadProjects(reconcile: true)
            }
        }
    }

    private func checkPins() async throws {
        lastPinCheck = Date()
        for id in pins {
            try Task.checkCancellation()
            guard let item = item(id) else { continue }
            if let check = checks[id], Date().timeIntervalSince(check.checked) < 300 { continue }
            do { try await inspect(item, drive: false, label: "Checking pinned copy · \(item.name)") }
            catch is BackupItemFailure { continue }
        }
    }

    func tick() {
        syncWatches()
        // Poll active automatic work too. A user pause or cancellation takes priority.
        if let active, stopping == nil, job?.isCancelled == false,
           let id = transfers.first(where: { $0.id == active && $0.state.active })?.schedule,
           let rule = rules.first(where: { $0.id == id && !$0.paused }), let reason = waiting(rule) {
            status = reason
            stopping = .queued
            job?.cancel()
            return
        }
        guard job == nil, historyWarning == nil, !offline, book != nil else { return }
        if let refreshRetry, refreshRetry.ready(at: Date(), online: signals.online, enabled: retryUploads),
           rules.contains(where: { !$0.paused && $0.conditions != nil }) {
            run("Reconnecting to Drive…") { try await self.refresh() }
            return
        }
        if transfers.contains(where: { dispatchable($0) }) { pump(); return }
        let ready = changes.ready(at: Date())
        if !ready.isEmpty {
            do {
                try change { $0.requestChecks(ready) }
                changes.consume(ready)
            } catch { status = error.localizedDescription; return }
        }
        for rule in rules where !rule.paused && (rule.next <= Date() || transfers.contains { $0.schedule == rule.id && $0.state == .queued }) {
            guard let reason = waiting(rule) else { continue }
            // Keep the check due. Re-evaluate on the next signal or poll without
            // rewriting the entire transfer journal while conditions are unchanged.
            if rule.note == reason { continue }
            do {
                try change { next in
                    guard let i = next.schedules.firstIndex(where: { $0.id == rule.id }) else { return }
                    next.schedules[i].note = reason
                }
            } catch { status = error.localizedDescription; return }
        }
        if let book, let rule = rules.first(where: { $0.due(at: Date(), jobs: transfers) && waiting($0) == nil }) {
            // A timed check also covers earlier events. Keep any changes that arrive during the check.
            changes.consume([rule.id])
            run("Checking scheduled folder…", activity: .userInitiatedAllowingIdleSystemSleep) {
                do {
                    let last = book.latest(rule.grant, in: rule.location)?.input
                    let input = try await self.cloud.scheduledInput(rule, account: book.account, previous: last,
                                                                   inspection: self.inspection("Checking scheduled folder"))
                    self.inspectionID = nil
                    self.status = input == nil ? "Scheduled folder unchanged." : "Changes queued."
                    try Task.checkCancellation()
                    let blocked = self.waiting(rule)
                    try self.change { next in
                        guard let i = next.schedules.firstIndex(where: { $0.id == rule.id && !$0.paused }) else { return }
                        if let blocked {
                            next.schedules[i].note = blocked
                            next.schedules[i].next = Date().addingTimeInterval(30)
                            self.status = blocked
                            return
                        }
                        next.schedules[i].checked(at: Date(), note: input == nil ? "No changes" : "Changes queued")
                        if let input { next.enqueue(input, schedule: rule.id, location: rule.location) }
                    }
                } catch {
                    try self.change { next in
                        if let i = next.schedules.firstIndex(where: { $0.id == rule.id }) {
                            next.schedules[i].checked(at: Date(), note: error is URLError ? "Offline. Will check again." : error.localizedDescription)
                        }
                    }
                    throw error
                }
            }
        } else if !pins.isEmpty && Date().timeIntervalSince(lastPinCheck) >= 300 {
            run("Checking pinned copies…", keeping: saved) { try await self.checkPins() }
        }
    }

    func editRule(_ rule: BackupSchedule, remove: Bool) {
        do {
            try change { book in
                guard let i = book.schedules.firstIndex(where: { $0.id == rule.id }) else { return }
                if remove { book.schedules.remove(at: i) }
                else { book.schedules[i].paused.toggle(); book.schedules[i].next = Date() }
                if remove || !rule.paused {
                    for j in book.jobs.indices where book.jobs[j].schedule == rule.id && book.jobs[j].state != .complete {
                        book.jobs[j].state = .cancelled
                        book.jobs[j].networkRetry = nil
                        book.jobs[j].detail = "Schedule paused or stopped."
                    }
                }
            }
            if let active, transfers.contains(where: { $0.id == active && $0.schedule == rule.id }) {
                stopping = .cancelled; job?.cancel()
            }
            tick()
        } catch { status = error.localizedDescription }
    }

    private func reconcileDownloads() async throws {
        for entry in transfers where !entry.upload && entry.state == .waiting {
            try Task.checkCancellation()
            guard let item = item(entry.version), let destination = try? entry.retryDestination() else { continue }
            let mode: RestoreMode = entry.export ? .saveAs((entry.target as NSString).lastPathComponent) : .saveLocally
            if let plan = try? await cloud.plan(item, into: destination, mode: mode), plan.result == .identical {
                finish(entry, state: .waiting, detail: "Matching copy found. Review to use it without downloading.", version: nil)
            }
        }
    }

    func repair(_ result: LocalSave) {
        run("Rechecking the local copy…", keeping: result) {
            self.saved = try await self.cloud.repairLocation(result)
            self.book?.resolveRepair(version: result.item.id, target: result.url.path)
            self.persistOutcome()
            self.checks[result.item.id] = nil
            self.status = "Location repaired."
        }
    }

    func repair(_ entry: Transfer, selected: URL? = nil) {
        guard let item = item(entry.version), entry.needsRepair, entry.account == book?.account else { return }
        run("Rechecking the saved copy…") {
            let result = try await self.cloud.repairLocation(entry, for: item, selected: selected)
            self.saved = result
            guard !result.needsRepair else { self.status = "Still unable to save the location. Check disk space."; return }
            self.book?.resolveRepair(version: item.id, target: entry.target)
            self.persistOutcome()
            self.checks[item.id] = nil
            self.status = "Location repaired without downloading."
        }
    }

    func show(_ result: LocalSave, reveal: Bool) {
        do {
            try result.withAccess { url in
                if reveal { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                else if !NSWorkspace.shared.open(url) { status = "Couldn’t open this item. Try Reveal in Finder." }
            }
        } catch { status = error.localizedDescription }
    }
}

private enum ArchiveFailureUI: LocalizedError {
    case noAccount, enrolled, review, duplicateUpload
    case history(String)
    var errorDescription: String? {
        switch self {
        case .noAccount: "Connect the correct Google account and refresh the catalog."
        case .enrolled: "This folder already has a schedule. Manage it in Transfers."
        case .review: "Review the download destination again."
        case .duplicateUpload: "A selected file is already queued or uploading. Nothing was added. Review the remaining files."
        case .history(let message): message
        }
    }
}
