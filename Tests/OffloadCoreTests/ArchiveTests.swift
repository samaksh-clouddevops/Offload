import Testing
import Foundation
@testable import OffloadCore

actor MemoryDrive: RecoverySource {
    func list(query: String) -> [String] { [] }
    var files = [String:Data]()
    var corrupt = false
    var refuse = false
    var mutate: URL?
    var competingTarget: URL?
    var interrupt = false
    private(set) var downloads = 0
    private(set) var copiedKeys = [String]()
    private(set) var uploadedKeys = [String]()
    func race(_ target: URL) { competingTarget = target }
    func interruptDownload() { interrupt = true }
    func fail(_ url: URL?) { mutate = url }
    func damage() { corrupt = true }
    func lose(_ id: String) { files[id] = nil }
    func deny() { refuse = true }
    func copyMember(_ source: FolderCopySource, name: String, key: String, parent: String) async throws -> UploadReceipt? {
        guard let data = files[source.id] else { return nil }
        copiedKeys.append(key)
        files[key] = data
        return UploadReceipt(id: key, metadata: nil)
    }
    func upload(_ url: URL,name: String,key: String,parent: String) throws -> String {
        if refuse { throw URLError(.userAuthenticationRequired) }
        uploadedKeys.append(key)
        files[key] = try Data(contentsOf:url)
        if let mutate { try Data("changed".utf8).write(to:mutate); self.mutate = nil }
        return key
    }
    func metadata(_ id: String) throws -> RemoteMetadata {
        guard let data = files[id] else { throw URLError(.fileDoesNotExist) }
        return RemoteMetadata(size:Int64(data.count),sha256:corrupt ? String(repeating:"0",count:64) : nil)
    }
    func download(_ id: String, to url: URL, progress: @escaping @Sendable (Int64) -> Void) throws {
        downloads += 1
        guard let data = files[id] else { throw URLError(.fileDoesNotExist) }
        progress(Int64(data.count / 2))
        try (corrupt ? Data([0]) : data).write(to:url,options:.withoutOverwriting)
        progress(Int64(data.count))
        if let competingTarget {
            try Data([99]).write(to: competingTarget, options: .withoutOverwriting)
            self.competingTarget = nil
        }
        if interrupt { interrupt = false; throw CancellationError() }
    }
    func recovery() throws -> RecoveryManifest {
        let entry = try #require(files.first { $0.key.hasPrefix("manifest-") })
        return try JSONDecoder().decode(RecoveryManifest.self,from:entry.value)
    }
}
private func directory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)
    return url
}

@Test func folderCopyCreatesIndependentVerifiedVersionAndOnlyUploadsChanges() async throws {
    let root = try directory(), catalog = try directory(), out = try directory()
    defer { for url in [root, catalog, out] { try? FileManager.default.removeItem(at: url) } }
    let drive = MemoryDrive(), engine = ArchiveEngine(service: drive), series = UUID()
    let track = root.appendingPathComponent("track"), mix = root.appendingPathComponent("mix")
    try Data([1, 2, 3]).write(to: track)
    try Data([4]).write(to: mix)
    let old = try await engine.archive(root, operation: UUID(), parent: "old", manifestParent: "m", catalog: catalog, series: series)
    try Data([5]).write(to: mix)
    try Data([6]).write(to: root.appendingPathComponent("added"))
    let (events, sink) = AsyncStream<TransferUpdate>.makeStream()
    let next = try await engine.archive(root, operation: UUID(), parent: "new", manifestParent: "m", catalog: catalog,
        series: series, parentWasCreated: true, previous: old) { sink.yield($0) }
    sink.finish()
    var running = [String]()
    for await event in events where event.state == .running { running.append(event.detail) }
    #expect(running == ["added", "mix"])
    let original = try #require(old.members.first { $0.path == ["track"] }?.remote)
    let copied = try #require(next.members.first { $0.path == ["track"] }?.remote)
    #expect(original != copied)
    #expect(await drive.copiedKeys == [copied])
    let uploaded = await drive.uploadedKeys.filter { $0.hasPrefix(next.id.uuidString) }
    #expect(uploaded.count == 2 && !uploaded.contains(copied))
    await drive.lose(original)
    let restored = try await engine.restore(next, into: out)
    #expect(try Data(contentsOf: restored.appendingPathComponent("track")) == Data([1, 2, 3]))
    #expect(try Data(contentsOf: restored.appendingPathComponent("mix")) == Data([5]))
    #expect(try Data(contentsOf: restored.appendingPathComponent("added")) == Data([6]))
}

@Test(arguments: ["missing", "retry", "corrupt"])
func folderCopyFallsBackBeforeCopyButNeverPublishesBadBytes(scenario: String) async throws {
    let root = try directory(), catalog = try directory()
    defer { for url in [root, catalog] { try? FileManager.default.removeItem(at: url) } }
    let drive = MemoryDrive(), engine = ArchiveEngine(service: drive), series = UUID(), operation = UUID()
    try Data([1]).write(to: root.appendingPathComponent("track"))
    let old = try await engine.archive(root, operation: UUID(), parent: "old", manifestParent: "m", catalog: catalog, series: series)
    let original = try #require(old.members.last?.remote)
    if scenario == "missing" { await drive.lose(original) }
    if scenario == "corrupt" {
        await drive.damage()
        await #expect(throws: ArchiveFailure.self) {
            try await engine.archive(root, operation: operation, parent: "new", manifestParent: "m", catalog: catalog,
                                     series: series, parentWasCreated: true, previous: old)
        }
        #expect(await drive.copiedKeys.count == 1)
        #expect(await !drive.uploadedKeys.contains { $0.contains(operation.uuidString) })
        #expect(!FileManager.default.fileExists(atPath: catalog.appendingPathComponent("\(operation).json").path))
    } else {
        let next = try await engine.archive(root, operation: operation, parent: "new", manifestParent: "m", catalog: catalog,
                                            series: series, parentWasCreated: scenario != "retry", previous: old)
        let id = try #require(next.members.last?.remote)
        #expect(await drive.copiedKeys.isEmpty)
        #expect(await drive.uploadedKeys.contains(id))
    }
}

@Test func unchangedBackupRequiresCompleteDriveVersionAndOldVersionsRestore() async throws {
    let root = try directory(), records = try directory(), out = try directory()
    defer { for url in [root, records, out] { try? FileManager.default.removeItem(at: url) } }
    let catalog = try RecoveryCatalog(root: records, account: DriveAccount(permissionID: "owner", label: nil))
    let source = root.appendingPathComponent("track"), group = UUID()
    let drive = MemoryDrive(), engine = ArchiveEngine(service: drive)
    try Data([1]).write(to: source)
    let initial = try engine.inventory(source)
    let first = try await engine.archive(source, operation: UUID(), parent: "p", manifestParent: "m", catalog: catalog.directory, series: group)
    #expect(first.original.isEmpty)
    let uploaded = try await drive.recovery()
    #expect(try uploaded.summary(for: catalog.account).originalParent == nil)
    let reopened = try RecoveryCatalog(root: records, account: catalog.account).snapshot()
    #expect(reopened.versions.first?.originalParent == root.path)
    #expect(reopened.versions.first?.series == group)
    #expect(try await engine.reusable(first, inventory: initial, catalog: catalog))
    try Data([2]).write(to: source)
    let changed = try engine.inventory(source)
    #expect(try await !engine.reusable(first, inventory: changed, catalog: catalog))
    let second = try await engine.archive(source, operation: UUID(), parent: "p2", manifestParent: "m", catalog: catalog.directory, series: group)
    #expect(first.id != second.id && first.series == second.series)
    let old = try await engine.restore(first, into: out, named: "old")
    let new = try await engine.restore(second, into: out, named: "new")
    #expect(try Data(contentsOf: old) == Data([1]))
    #expect(try Data(contentsOf: new) == Data([2]))
    let missing = try #require(second.members.first?.remote)
    await drive.lose(missing)
    #expect(try await !engine.reusable(second, inventory: changed, catalog: catalog))
}

@Test func batchReviewSkipsInvalidSourcesAndRejectsEditsAfterReview() async throws {
    let root = try directory(), records = try directory()
    defer { for url in [root, records] { try? FileManager.default.removeItem(at: url) } }
    let source = root.appendingPathComponent(".hidden")
    try Data([1]).write(to: source)
    let drive = MemoryDrive(), engine = ArchiveEngine(service: drive)
    let account = try DriveAccount(permissionID: "owner", label: nil)
    let batch = try engine.review([source, root, root, records], account: account, protected: records)
    #expect(batch.items.count == 1 && batch.bytes == 1 && batch.skipped.count == 1)
    let input = try #require(batch.items.first)
    try Data([2]).write(to: source)
    await #expect(throws: ArchiveFailure.self) {
        try await engine.archive(root, operation: UUID(), parent: "p", manifestParent: "m", catalog: records, reviewed: input)
    }
    #expect(await drive.files.isEmpty)
}
@Test func verifiedProjectRoundTripFromCloudManifest() async throws {
    let root = try directory(), out = try directory(), catalog = try directory()
    defer { for dir in [root,out,catalog] { try? FileManager.default.removeItem(at:dir) } }
    let empty = root.appendingPathComponent("Empty")
    try FileManager.default.createDirectory(at:empty,withIntermediateDirectories:false)
    let mix = root.appendingPathComponent("mix.wav")
    try Data([0,1,3,255]).write(to:mix)
    let drive = MemoryDrive(), engine = ArchiveEngine(service:drive)
    let m = try await engine.archive(root,operation:UUID(),parent:"p",manifestParent:"m",catalog:catalog)
    let imported = try await drive.recovery()
    #expect(imported.id == m.id)
    try await engine.restore(imported,into:out)
    let restored = out.appendingPathComponent(m.name)
    #expect(try checksum(restored.appendingPathComponent("mix.wav")) == checksum(mix))
    #expect(FileManager.default.fileExists(atPath:restored.appendingPathComponent("Empty").path))
    let destination = RestoreDestination(selected: out)
    let identical = try RestorePlan(imported, into: destination, mode: .saveLocally)
    #expect(identical.result == .identical)
    #expect(!identical.canDownload)
    #expect(identical.space.isEmpty)
    let extra = restored.appendingPathComponent(".hidden")
    try Data().write(to: extra)
    #expect(try RestorePlan(imported, into: destination, mode: .saveLocally).result == .keepBoth)
    try FileManager.default.removeItem(at: extra)
    try FileManager.default.removeItem(at: restored.appendingPathComponent("Empty"))
    #expect(try RestorePlan(imported, into: destination, mode: .saveLocally).result == .keepBoth)
    await #expect(throws:(any Error).self) { try await engine.restore(imported,into:out) }
    #expect(try checksum(restored.appendingPathComponent("mix.wav")) == checksum(mix))
    await drive.damage()
    try FileManager.default.removeItem(at:restored)
    await #expect(throws:(any Error).self) { try await engine.restore(imported,into:out) }
    #expect(try FileManager.default.contentsOfDirectory(atPath:out.path).isEmpty)
}
@Test func restoreFileComparisonAndKeepBoth() async throws {
    let root = try directory(), out = try directory(), catalog = try directory()
    defer { for dir in [root, out, catalog] { try? FileManager.default.removeItem(at: dir) } }
    let source = root.appendingPathComponent("Mix.wav"), local = out.appendingPathComponent("Mix.wav")
    try Data([1, 2]).write(to: source)
    let drive = MemoryDrive(), engine = ArchiveEngine(service: drive)
    let m = try await engine.archive(source, operation: UUID(), parent: "p", manifestParent: "m", catalog: catalog)
    let dest = RestoreDestination(selected: out)
    try Data([1, 2]).write(to: local)
    #expect(try RestorePlan(m, into: dest, mode: .saveLocally).result == .identical)
    try Data([2, 1]).write(to: local)
    try FileManager.default.setAttributes([.modificationDate: m.members[0].modified], ofItemAtPath: local.path)
    let occupied = out.appendingPathComponent("Mix (Drive Copy).wav")
    try FileManager.default.createSymbolicLink(at: occupied, withDestinationURL: out.appendingPathComponent("missing"))
    let plan = try RestorePlan(m, into: dest, mode: .saveLocally)
    #expect(plan.result == .keepBoth)
    #expect(plan.target.lastPathComponent == "Mix (Drive Copy 2).wav")
    let installed = try await engine.restore(m, into: out, named: plan.target.lastPathComponent)
    #expect(installed.path == plan.target.path)
    #expect(try Data(contentsOf: installed) == Data([1, 2]))
    #expect(try Data(contentsOf: local) == Data([2, 1]))
    #expect(throws: (any Error).self) { try plan.recheck() }
    try FileManager.default.createSymbolicLink(at: out.appendingPathComponent("link"), withDestinationURL: source)
    #expect(try RestorePlan(m, into: dest, mode: .saveAs("link")).result == .keepBoth)
}

@Test(arguments: [true, false]) func restoreFailureNeverPublishesPartialData(race: Bool) async throws {
    let root = try directory(), out = try directory(), catalog = try directory()
    defer { for dir in [root, out, catalog] { try? FileManager.default.removeItem(at: dir) } }
    let source = root.appendingPathComponent("mix"), target = out.appendingPathComponent("renamed")
    try Data([1]).write(to: source)
    let drive = MemoryDrive(), engine = ArchiveEngine(service: drive)
    let m = try await engine.archive(source, operation: UUID(), parent: "p", manifestParent: "m", catalog: catalog)
    if race { await drive.race(target) } else { await drive.interruptDownload() }
    await #expect(throws: (any Error).self) { try await engine.restore(m, into: out, named: "renamed") }
    let contents = try FileManager.default.contentsOfDirectory(atPath: out.path)
    #expect(contents == (race ? ["renamed"] : []))
    if race { #expect(try Data(contentsOf: target) == Data([99])) }
    #expect(try Data(contentsOf: source) == Data([1]))
}
@Test(arguments:["checksum","changed","denied"]) func failedArchiveRetainsSource(_ mode: String) async throws {
    let dir = try directory(), catalog = try directory()
    defer { for url in [dir,catalog] { try? FileManager.default.removeItem(at:url) } }
    let file = dir.appendingPathComponent("recording")
    try Data([7]).write(to:file)
    let drive = MemoryDrive()
    switch mode { case "checksum": await drive.damage(); case "changed": await drive.fail(file); default: await drive.deny() }
    await #expect(throws:(any Error).self) { try await ArchiveEngine(service:drive).archive(file,operation:UUID(),parent:"p",manifestParent:"m",catalog:catalog) }
    #expect(FileManager.default.fileExists(atPath:file.path))
    #expect(try FileManager.default.contentsOfDirectory(atPath:catalog.path).isEmpty)
}
@Test func rejectEscapingManifest() throws {
    let m = RecoveryManifest(id:UUID(),name:"song",version:1,original:"/unused",parent:"p",archived:Date(),members:[Member(path:[],size:0,modified:Date(),digest:nil),Member(path:[".."],size:0,modified:Date(),digest:nil)])
    #expect(throws:(any Error).self) { try m.validate() }
}

@Test func restoreReportsActualBytesAndVerifiesBeforeSaving() async throws {
    let root = try directory(), out = try directory(), catalog = try directory()
    defer { for dir in [root, out, catalog] { try? FileManager.default.removeItem(at: dir) } }
    try Data([0, 1, 2, 3]).write(to: root.appendingPathComponent("a"))
    try Data([4, 5]).write(to: root.appendingPathComponent("b"))
    let engine = ArchiveEngine(service: MemoryDrive())
    let m = try await engine.archive(root, operation: UUID(), parent: "p", manifestParent: "m", catalog: catalog)
    let (stream, sink) = AsyncStream<RestoreProgress>.makeStream()
    try await engine.restore(m, into: out) { sink.yield($0) }
    sink.finish()
    var events: [RestoreProgress] = []
    for await event in stream { events.append(event) }
    #expect(events.allSatisfy { $0.totalBytes == 6 && $0.totalFiles == 2 })
    #expect(events.map(\.downloadedBytes) == [0, 2, 4, 4, 4, 5, 6, 6, 6])
    #expect(events.filter { $0.phase == .verifying }.map(\.path) == ["a", "b"])
    #expect(events.filter { $0.phase == .verifying }.map(\.verifiedFiles) == [0, 1])
    #expect(events.last?.phase == .saving)
    #expect(events.last?.verifiedFiles == 2)
    #expect(events.last?.fraction == 1)
}

@Test func saveLocallyRemembersKeepBothButNotExports() async throws {
    let root = try directory(), out = try directory(), records = try directory()
    defer { for dir in [root, out, records] { try? FileManager.default.removeItem(at: dir) } }
    let account = try DriveAccount(permissionID: "one", label: nil)
    let catalog = try RecoveryCatalog(root: records, account: account)
    let drive = MemoryDrive(), engine = ArchiveEngine(service: drive)
    let source = root.appendingPathComponent("Mix.wav")
    try Data([1]).write(to: source)
    try Data([2]).write(to: out.appendingPathComponent("Mix.wav"))
    let m = try await engine.archive(source, operation: UUID(), parent: "p", manifestParent: "m", catalog: catalog.directory)
    let item = try m.summary(for: account), destination = RestoreDestination(selected: out)
    let plan = try RestorePlan(m, into: destination, mode: .saveLocally)
    let result = try await engine.save(item, using: plan, catalog: catalog)
    #expect(!result.needsRepair)
    #expect(result.url.lastPathComponent == "Mix (Drive Copy).wav")
    let record = try catalog.locationFile(for: item)
    let before = try Data(contentsOf: record)
    let export = try RestorePlan(m, into: destination, mode: .saveAs("export.wav"))
    let exported = try await engine.save(item, using: export, catalog: catalog)
    #expect(!exported.needsRepair)
    #expect(try Data(contentsOf: record) == before)
    let reopened = try RecoveryCatalog(root: records, account: account)
    let remembered = try #require(try RestoreDestination.saved(for: item, in: reopened))
    let same = try RestorePlan(m, into: remembered, mode: .saveLocally)
    #expect(same.result == .identical)
    let downloads = await drive.downloads
    let local = try await engine.save(item, using: same, catalog: reopened)
    #expect(local.alreadyLocal)
    #expect(local.url.resolvingSymlinksInPath().standardizedFileURL.path ==
            result.url.resolvingSymlinksInPath().standardizedFileURL.path)
    try Data([7]).write(to: result.url)
    await #expect(throws: ArchiveFailure.self) { try await engine.save(item, using: same, catalog: reopened) }
    #expect(await drive.downloads == downloads)
    let other = try RecoveryCatalog(root: records, account: DriveAccount(permissionID: "two", label: nil))
    #expect(throws: ArchiveFailure.self) { try RestoreDestination.saved(for: item, in: other) }
    #expect(try RestoreDestination.saved(for: m.summary(for: other.account), in: other) == nil)
}

@Test func restoreLocationFailureCanBeRepairedWithoutDownloading() async throws {
    let root = try directory(), out = try directory(), records = try directory()
    let fm = FileManager.default
    defer { for dir in [root, out, records] { try? fm.removeItem(at: dir) } }
    let account = try DriveAccount(permissionID: "repair", label: nil)
    let catalog = try RecoveryCatalog(root: records, account: account)
    let drive = MemoryDrive(), engine = ArchiveEngine(service: drive)
    let source = root.appendingPathComponent("song")
    try Data([3]).write(to: source)
    let m = try await engine.archive(source, operation: UUID(), parent: "p", manifestParent: "m", catalog: catalog.directory)
    let item = try m.summary(for: account)
    let plan = try RestorePlan(m, into: RestoreDestination(selected: out), mode: .saveLocally)
    let location = try catalog.locationFile(for: item)
    try fm.createDirectory(at: location, withIntermediateDirectories: false)
    try Data([5]).write(to: location.appendingPathComponent("blocker"))
    let result = try await engine.save(item, using: plan, catalog: catalog)
    #expect(result.needsRepair)
    #expect(try Data(contentsOf: result.url) == Data([3]))
    let downloads = await drive.downloads
    let snapshot = try catalog.snapshot()
    var book = TransferBook(account: account.key)
    let transfer = Transfer(item, plan: plan)
    book.jobs.append(transfer)
    book.finish(transfer.id, state: .complete, detail: "Verified", version: item.id, needsRepair: result.needsRepair)
    book.compactHistory()
    try snapshot.persist(book)
    var reopened = try snapshot.loadTransfers()
    let pending = try #require(reopened.jobs.first)
    #expect(pending.needsRepair && pending.bytes == item.bytes)
    #expect(throws: ArchiveFailure.self) { try catalog.repair(pending, for: item, selected: source) }
    try fm.moveItem(at: location, to: root.appendingPathComponent("blocker"))
    try Data([9]).write(to: result.url)
    #expect(throws: ArchiveFailure.self) { try result.repaired(in: catalog) }
    #expect(throws: ArchiveFailure.self) { try catalog.repair(pending, for: item, selected: result.url) }
    #expect(!fm.fileExists(atPath: location.path))
    try Data([3]).write(to: result.url)
    let restored = try catalog.repair(pending, for: item, selected: result.url)
    #expect(restored.alreadyLocal && !restored.needsRepair)
    reopened.resolveRepair(version: item.id, target: pending.target)
    try snapshot.persist(reopened)
    #expect(try snapshot.loadTransfers().jobs.first?.needsRepair == false)
    let repaired = try result.repaired(in: catalog)
    #expect(!repaired.needsRepair)
    #expect(try RestoreDestination.saved(for: item, in: catalog)?.savedName == "song")
    #expect(await drive.downloads == downloads)
}
