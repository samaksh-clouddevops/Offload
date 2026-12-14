import Foundation
import Testing
@testable import OffloadCore

@Test func selectionAndQuotaBoundaries() throws {
    let paths = ["/Mix/Track", "/Mixes", "/Mix", "/Mix/Other", "/Mix"].map { URL(fileURLWithPath: $0) }
    #expect(Set(BackupBatch.roots(paths).map(\.path)) == ["/Mix", "/Mixes"])
    #expect(DriveQuota(limit: "3", usage: "4").available == 0)
    #expect(DriveQuota(limit: "4", usage: "1").available == 3)
    #expect(DriveQuota(limit: nil, usage: "1").available == nil)
    #expect(DriveQuota(limit: "3", usage: "-1").available == nil)
    #expect(throws: ArchiveFailure.self) { try BackupBatch.sum([Int64.max, 1]) }
}

@Test func transferRelaunchPreservesPinsAndPausesButNeverRestartsDownloads() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let source = root.appendingPathComponent("music")
    try fm.createDirectory(at: source, withIntermediateDirectories: false)
    try Data([1, 2, 3]).write(to: source.appendingPathComponent("track"))
    var reports = [InspectionProgress]()
    let members = try ArchiveEngine.localInventory(source) { reports.append($0) }
    let final = try #require(reports.last)
    #expect(final.name == "music" && final.files == 1 && final.bytes == 3)
    let input = try BackupInput(grant: BackupGrant(source), members: members)
    let account = try DriveAccount(permissionID: "a", label: nil)
    let catalog = try RecoveryCatalog(root: root, account: account).snapshot()
    let other = try RecoveryCatalog(root: root, account: DriveAccount(permissionID: "b", label: nil)).snapshot()
    var book = TransferBook(account: account.key)
    book.enqueue(input); book.enqueue(input)
    #expect(book.jobs.count == 1)
    book.jobs[0].state = .running
    book.jobs[0].apply(TransferUpdate(.running, 2, "track"))
    let version = UUID()
    let file = Member(path: [], size: 3, modified: Date(), digest: String(repeating: "a", count: 64), remote: "r")
    let manifest = RecoveryManifest(id: version, name: "mix", version: 1, original: "", parent: "p", archived: Date(), members: [file])
    let plan = try RestorePlan(manifest, into: RestoreDestination(selected: root), mode: .saveLocally)
    book.jobs.append(Transfer(try manifest.summary(for: account), plan: plan))
    book.jobs[1].state = .saving
    book.pins.insert(version)
    var rule = try BackupSchedule(input, minutes: 15, location: .music)
    rule.paused = true; book.schedules.append(rule)
    try catalog.persist(book)
    var resumed = try catalog.loadTransfers()
    #expect(resumed.jobs.map(\.state) == [.paused, .waiting])
    #expect(resumed.jobs[0].bytes == 2 && resumed.jobs[0].id == book.jobs[0].id)
    #expect(try resumed.jobs[1].retryDestination()?.savedName == "mix")
    #expect(resumed.pins.contains(version))
    #expect(resumed.schedules[0].location == .music)
    #expect(!resumed.schedules[0].due(at: .distantFuture, jobs: []))
    resumed.jobs[0].state = .queued; resumed.pins.remove(version)
    try catalog.persist(resumed)
    #expect(try catalog.loadTransfers().jobs[0].state == .queued)
    // Only a durable, explicitly recorded network retry may survive relaunch as queued.
    resumed.jobs[0].state = .running
    let deferred = resumed.jobs[0].deferUpload(after: URLError(.timedOut))
    #expect(deferred)
    try catalog.persist(resumed)
    var queued = try catalog.loadTransfers()
    #expect(queued.jobs[0].state == .queued && queued.jobs[0].networkRetry?.attempt == 1)
    queued.pauseNetworkRetries()
    #expect(queued.jobs[0].state == .paused && queued.jobs[0].networkRetry == nil)
    let paused = queued.jobs[0].deferUpload(after: URLError(.timedOut))
    #expect(!paused)
    resumed.jobs[0].state = .running
    try resumed.reconcile()
    #expect(resumed.jobs[0].state == .paused && resumed.jobs[0].networkRetry == nil)
    resumed.jobs[1].state = .running
    let download = resumed.jobs[1].deferUpload(after: URLError(.notConnectedToInternet))
    #expect(!download)
    let requested = rule.next.addingTimeInterval(-60)
    resumed.requestChecks([rule.id], now: requested)
    #expect(resumed.schedules[0].next == rule.next)
    resumed.schedules[0].paused = false
    resumed.requestChecks([rule.id], now: requested)
    #expect(resumed.schedules[0].next == requested)
    let enabled = resumed.schedules[0]
    var scheduled = Transfer(input, account: account.key, series: UUID(), schedule: rule.id)
    for state in [TransferState.paused, .waiting, .failed, .queued, .running, .verifying] {
        scheduled.state = state
        #expect(!enabled.due(at: requested, jobs: [scheduled]))
    }
    scheduled.state = .complete
    #expect(enabled.due(at: requested, jobs: [scheduled]))
    #expect(try other.loadTransfers().jobs.isEmpty)
    #expect(throws: ArchiveFailure.self) { try other.persist(resumed) }
    #expect(try Data(contentsOf: source.appendingPathComponent("track")) == Data([1, 2, 3]))
}

@Test func unavailableWatchLeavesTheTimedScheduleIntact() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let folder = root.appendingPathComponent("enrolled")
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    try Data([1]).write(to: folder.appendingPathComponent("track"))
    let input = try BackupInput(grant: BackupGrant(folder), members: ArchiveEngine.localInventory(folder))
    let rule = try BackupSchedule(input, minutes: 15)
    try fm.moveItem(at: folder, to: root.appendingPathComponent("moved"))
    let watcher = ScheduleWatcher()
    let started = await watcher.update([rule], revision: 1, restart: false) { _ in
        Issue.record("An unavailable source must not deliver events.")
    }
    #expect(started.isEmpty)
    #expect(rule.due(at: rule.next, jobs: []))
    #expect(throws: (any Error).self) { try rule.grant.resolve() }
}

@Test func guidedApprovalStaysWithItsSourceAfterJournalReload() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let account = try DriveAccount(permissionID: "guided", label: nil)
    let catalog = try RecoveryCatalog(root: root, account: account).snapshot()
    let plan = UUID()
    var book = TransferBook(account: account.key)
    let urls = ["first.flp", "second.flp", "manual.flp"].map { root.appendingPathComponent($0) }
    for url in urls {
        try Data([1, 2, 3]).write(to: url)
    }
    let snapshot = try OffloadCore.Scanner.scan(root)
    let report = try GuidedStorage(snapshot: snapshot, checks: [:], pins: [], historyAvailable: true, now: snapshot.date)
    let group = try #require(report.groups.first { $0.members.contains(urls[0].path) })
    for (index, url) in urls.enumerated() {
        let input = try BackupInput(grant: BackupGrant(url), members: ArchiveEngine.localInventory(url))
        let approval = GuidedApproval(plan: plan, scope: root.path, scan: snapshot.date, approved: Date(),
                                      group: group, path: url.path, pinDigest: Data([1]), location: .music)
        book.enqueue(input, approval: index < 2 ? approval : nil)
    }
    try catalog.persist(book)
    let jobs = try catalog.loadTransfers().jobs
    try #require(jobs.count == 3)
    for job in jobs.prefix(2) {
        let receipt = try #require(job.approval)
        var guided = job
        guided.state = .running
        let deferred = guided.deferUpload(after: URLError(.networkConnectionLost))
        #expect(!deferred && guided.networkRetry == nil)
        #expect(job.location == .music)
        #expect(receipt.plan == plan && receipt.source == job.input?.id)
        #expect(receipt.evidence == group.evidence[job.target])
    }
    #expect(jobs[2].approval == nil)
    #expect(jobs[2].location == .standard)
    let input = try #require(jobs[0].input)
    book.finish(jobs[0].id, state: .complete, detail: "Verified", version: jobs[0].version)
    #expect(book.latest(input.grant, in: .music)?.version == jobs[0].version)
    #expect(book.latest(input.grant, in: .standard) == nil)
    let encoded = try PropertyListEncoder().encode(jobs[0])
    var legacy = try #require(try PropertyListSerialization.propertyList(from: encoded, format: nil) as? [String: Any])
    var receipt = try #require(legacy["approval"] as? [String: Any])
    receipt.removeValue(forKey: "managedLocation")
    legacy["approval"] = receipt
    let data = try PropertyListSerialization.data(fromPropertyList: legacy, format: .binary, options: 0)
    let restored = try PropertyListDecoder().decode(Transfer.self, from: data)
    #expect(restored.approval?.location == .standard)
    #expect(restored.approval?.plan == plan)
}

@Test func journalRecoveryPreservesDamageAndNeverResetsReadableHistory() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let account = try DriveAccount(permissionID: "recovery", label: nil)
    let catalog = try RecoveryCatalog(root: root, account: account).snapshot()
    let journal = catalog.directory.appendingPathComponent("transfers.plist")
    let damaged = Data([0, 1, 2, 3])
    try damaged.write(to: journal)
    #expect(throws: DecodingError.self) { try catalog.loadTransfers() }
    #expect(try Data(contentsOf: journal) == damaged)
    var fresh = try catalog.recoverTransfers()
    #expect(fresh.account == account.key && fresh.jobs.isEmpty)
    #expect(try catalog.loadTransfers().pins.isEmpty)
    let version = UUID()
    fresh.pins.insert(version)
    try catalog.persist(fresh)
    #expect(try catalog.recoverTransfers().pins == [version])
    #expect(try catalog.loadTransfers().pins == [version])
    let preserved = try fm.contentsOfDirectory(at: catalog.directory, includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent.hasPrefix("transfers-preserved-") }
    try #require(preserved.count == 1)
    #expect(try Data(contentsOf: preserved[0]) == damaged)
}

@Test func scheduledBackupWaitsForIntervalAndUnresolvedTransfers() throws {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: folder) }
    let input = try BackupInput(grant: BackupGrant(folder), members: ArchiveEngine.localInventory(folder))
    let now = Date()
    var rule = try BackupSchedule(input, minutes: 15, now: now)
    #expect(rule.due(at: now, jobs: []))
    rule.checked(at: now, note: "Changes queued")
    let next = now.addingTimeInterval(900)
    #expect(!rule.due(at: next.addingTimeInterval(-1), jobs: []))
    #expect(rule.due(at: next, jobs: []))
    var upload = Transfer(input, account: "one", series: UUID(), schedule: rule.id)
    for state in [TransferState.queued, .running, .verifying, .paused, .waiting, .failed] {
        upload.state = state
        #expect(!rule.due(at: next, jobs: [upload]))
    }
    upload.state = .cancelled
    #expect(rule.due(at: next, jobs: [upload]))
    upload.state = .complete
    #expect(rule.due(at: next, jobs: [upload]))
}

@Test func automationRejectsNestedExportsAndCatalogButNotSimilarNames() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = URL(fileURLWithPath: "/Music"), support = URL(fileURLWithPath: "/Library/Offload")
    BackupPolicy.reserve(root.appendingPathComponent("Exports/copy"), defaults: defaults)
    #expect(throws: ArchiveFailure.self) { try BackupPolicy.check(root, protected: support, automatic: true, defaults: defaults) }
    #expect(throws: ArchiveFailure.self) { try BackupPolicy.check(support, protected: support, automatic: false, defaults: defaults) }
    try BackupPolicy.check(root.appendingPathComponent("Exports2"), protected: support, automatic: true, defaults: defaults)
    try BackupPolicy.check(root, protected: support, automatic: false, defaults: defaults)
}

@Test func outputReservationsReconcileWithoutDiscardingInstalledCopies() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let target = root.appendingPathComponent("copy")
    let path = BackupPolicy.beginOutput(target, defaults: defaults)
    #expect(BackupPolicy.conflicts(root, defaults: defaults) == [path])
    BackupPolicy.endOutput(path, installed: false, defaults: defaults)
    #expect(BackupPolicy.conflicts(root, defaults: defaults).isEmpty)

    // Crash before installation: a confirmed missing target releases its reservation.
    _ = BackupPolicy.beginOutput(target, defaults: defaults)
    BackupPolicy.reconcileOutputs(defaults: defaults)
    #expect(BackupPolicy.conflicts(root, defaults: defaults).isEmpty)

    // Crash after installation: cancelling another attempt cannot remove the exclusion.
    _ = BackupPolicy.beginOutput(target, defaults: defaults)
    try Data([8]).write(to: target)
    BackupPolicy.reconcileOutputs(defaults: defaults)
    _ = BackupPolicy.beginOutput(target, defaults: defaults)
    BackupPolicy.endOutput(path, installed: false, defaults: defaults)
    #expect(BackupPolicy.conflicts(root, defaults: defaults) == [path])
    #expect(throws: ArchiveFailure.self) { try BackupPolicy.forgetMissing(path, under: root, defaults: defaults) }
    let moved = root.appendingPathComponent("moved")
    try fm.moveItem(at: target, to: moved)
    try BackupPolicy.forgetMissing(path, under: root, defaults: defaults)
    #expect(BackupPolicy.conflicts(root, defaults: defaults).isEmpty)
    #expect(try Data(contentsOf: moved) == Data([8]))

    let unavailable = BackupPolicy.beginOutput(root.appendingPathComponent("disconnected/copy"), defaults: defaults)
    BackupPolicy.reconcileOutputs(defaults: defaults)
    #expect(BackupPolicy.conflicts(root, defaults: defaults) == [unavailable])
    #expect(throws: ArchiveFailure.self) { try BackupPolicy.forgetMissing(unavailable, under: root, defaults: defaults) }
}