import Foundation
import Testing
@testable import OffloadCore

@Test func creatorProjectBatchIsolatesApprovalsAndQueueRecovery() async throws {
    let f = try ProjectFixture(); defer { f.clean() }
    let folders = [f.folder, f.folder.appendingPathComponent("Second"), f.folder.appendingPathComponent("Third")]
    for folder in folders.dropFirst() {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data([4]).write(to: folder.appendingPathComponent("Song.flp"))
    }
    let snapshot = try await f.index.save(Scanner.scan(f.folder), root: f.folder)
    let stamp = try #require(snapshot.scan), account = f.catalog.account
    let requests = folders.map { ProjectArchiveReview(folder: $0, account: account.key, scan: stamp,
                                                      scope: f.folder, required: ["Song.flp"]) }
    let batch = try f.engine.review(folders, account: account, protected: f.catalog.support, projects: requests)
    #expect(batch.items.map(\.id) == folders.map(\.path))
    try ProjectArchiveReview.approve(batch, projects: requests)
    #expect(throws: (any Error).self) { try ProjectArchiveReview.approve(batch, projects: [requests[0], requests[0], requests[2]]) }
    var book = TransferBook(account: account.key)
    let batchID = UUID()
    for item in batch.items { book.enqueue(item, location: .music, batchID: batchID) }
    book.jobs[0].state = .running
    book.jobs[1].state = .failed
    let catalog = try f.catalog.snapshot()
    try catalog.persist(book)
    let recovered = try catalog.loadTransfers()
    #expect(recovered.jobs.map(\.state) == [.paused, .failed, .queued])
    #expect(recovered.jobs.map(\.target) == folders.map(\.path))
    #expect(Set(recovered.jobs.map(\.series)).count == 3)
    #expect(recovered.jobs.allSatisfy { $0.batchID == batchID && $0.location == .music })
    let remaining = try batch.queueable(jobs: recovered.jobs, rules: [], automatic: false)
    #expect(remaining.items.count == 2 && remaining.skipped.count == 1)
    try Data([9]).write(to: folders[1].appendingPathComponent("Song.flp"))
    #expect(throws: (any Error).self) { try ProjectArchiveReview.approve(batch, projects: requests) }
    let unaffected = try #require(recovered.jobs.last?.input?.project)
    try unaffected.recheck(folders[2])
}

@Test func creatorScheduleRequiresResolvedDependenciesAndExplicitConditions() async throws {
    let f = try ProjectFixture(); defer { f.clean() }
    let (_, missing) = try await f.review(required: ["Outside.wav"])
    let blocked = try #require(missing.items.first)
    #expect(try missing.queueable(jobs: [], rules: [], automatic: true).items.isEmpty)
    #expect(throws: (any Error).self) { try BackupSchedule(blocked, minutes: 60, conditions: ProjectConditions()) }
    let (request, ready) = try await f.review(required: ["Song.flp"])
    let input = try #require(ready.items.first)
    #expect(throws: (any Error).self) { try BackupSchedule(input, minutes: 60) }
    let policy = ProjectConditions(waitOnBattery: true, waitOnExpensiveNetwork: true)
    #expect(throws: (any Error).self) { try BackupSchedule(input, minutes: 60, conditions: policy) }
    let rule = try BackupSchedule(input, minutes: 60, location: .music, conditions: policy, projectScan: request.scan)
    let saved = try PropertyListDecoder().decode(BackupSchedule.self, from: PropertyListEncoder().encode(rule))
    #expect(saved.projectPaths == ["Song.flp"] && saved.conditions == policy && saved.location == .music)
    #expect(try ready.queueable(jobs: [], rules: [saved], automatic: true).items.isEmpty)
    try saved.validateScope(for: f.folder)
    _ = try await f.index.save(Scanner.scan(f.folder), root: f.folder)
    try saved.validateScope(for: f.folder)
    #expect(throws: (any Error).self) {
        try BackupSchedule(input, minutes: 60, conditions: policy, projectScan: request.scan)
    }
    try FileManager.default.moveItem(at: f.folder, to: f.root.appendingPathComponent("Previous"))
    try FileManager.default.createDirectory(at: f.folder, withIntermediateDirectories: false)
    #expect(throws: (any Error).self) { try saved.validateScope(for: f.folder) }
}

@Test func creatorMediaPreservesSubfoldersAndRejectsChangedFiles() async throws {
    let f = try ProjectFixture(); defer { f.clean() }
    let clip = f.folder.appendingPathComponent("Empty/clip.wav")
    try Data([4, 5]).write(to: clip)
    let snapshot = try await f.index.save(Scanner.scan(f.folder), root: f.folder)
    let entry = try #require(snapshot.entries.first { $0.id == clip.path })
    let review = MediaReview(scope: f.folder, scan: try #require(snapshot.scan), entries: [entry])
    let batch = try f.engine.review([clip], account: f.catalog.account, protected: f.catalog.support, media: review)
    try review.approve(batch)
    #expect(batch.items.first?.mediaFolders == ["Empty"] && batch.items.first?.mediaCategory == "Audio")
    let input = try #require(batch.items.first)
    let manifest = try await f.engine.archive(clip, operation: UUID(), parent: "media", manifestParent: "records",
                                              catalog: f.catalog.directory, reviewed: input)
    let check = try #require(try input.completedMediaCheck(version: manifest.id, verified: Date()))
    #expect(check.status(for: entry, at: Date()) == .backed)
    try Data([7, 8]).write(to: clip, options: .atomic)
    let stale = try? input.completedMediaCheck(version: manifest.id, verified: Date())
    #expect(stale == nil)
    #expect(throws: (any Error).self) { try review.approve(batch) }
    let changed = try f.engine.review([clip], account: f.catalog.account, protected: f.catalog.support, media: review)
    #expect(changed.items.isEmpty && changed.skipped.count == 1 && changed.bytes == 0)
}

@Test func creatorMediaFailureDoesNotVerifyTheFailedFileOrLoseItsSibling() async throws {
    let f = try ProjectFixture(); defer { f.clean() }
    let clips = ["first.wav", "second.wav"].map { f.folder.appendingPathComponent($0) }
    for url in clips { try Data([7, 9]).write(to: url) }
    let snapshot = try await f.index.save(Scanner.scan(f.folder), root: f.folder)
    let entries = snapshot.entries.filter { $0.category == "Audio" }
    let review = MediaReview(scope: f.folder, scan: try #require(snapshot.scan), entries: entries)
    let batch = try f.engine.review(clips, account: f.catalog.account, protected: f.catalog.support, media: review)
    try review.approve(batch)
    try #require(batch.items.count == 2)
    var book = TransferBook(account: batch.account)
    let batchID = UUID()
    for input in batch.items { book.enqueue(input, batchID: batchID) }
    let first = book.jobs[0], second = book.jobs[1]
    let manifest = try await f.engine.archive(clips[0], operation: first.id, parent: "media", manifestParent: "records",
                                              catalog: f.catalog.directory, reviewed: first.input, series: first.series)
    book.finish(first.id, state: .complete, detail: "Verified", version: manifest.id)
    await f.drive.damage()
    await #expect(throws: ArchiveFailure.self) {
        try await f.engine.archive(clips[1], operation: second.id, parent: "media", manifestParent: "records",
                                   catalog: f.catalog.directory, reviewed: second.input, series: second.series)
    }
    book.finish(second.id, state: .failed, detail: "Checksum mismatch", version: nil)
    let catalog = try f.catalog.snapshot()
    try catalog.persist(book)
    let restored = try catalog.loadTransfers()
    #expect(restored.jobs.map(\.state) == [.complete, .failed])
    #expect(restored.checks[first.id] != nil && restored.checks[second.id] == nil)
    #expect(restored.jobs[1].verified == nil && catalog.versions.map(\.id) == [first.id])
    for url in clips { #expect(try Data(contentsOf: url) == Data([7, 9])) }
}

@Test func creatorRestoreRejectsMissingAndReplacedParents() async throws {
    let f = try ProjectFixture(); defer { f.clean() }
    let account = f.catalog.account
    let batch = try f.engine.review([f.file], account: account, protected: f.catalog.support)
    let input = try #require(batch.items.first)
    var upload = Transfer(input, account: account.key, series: UUID())
    let manifest = try await f.engine.archive(f.file, operation: upload.id, parent: "file", manifestParent: "records",
                                              catalog: f.catalog.directory, reviewed: input, series: upload.series)
    let item = try manifest.summary(for: account)
    upload.state = .complete; upload.verified = Date()
    try FileManager.default.moveItem(at: f.folder, to: f.root.appendingPathComponent("Relocated"))
    #expect(throws: (any Error).self) { try RestorePlan.original(manifest, item: item, upload: upload) }
    try FileManager.default.createDirectory(at: f.folder, withIntermediateDirectories: false)
    #expect(throws: (any Error).self) { try RestorePlan.original(manifest, item: item, upload: upload) }
    #expect(!FileManager.default.fileExists(atPath: f.file.path))
}

@Test func creatorRestoreUsesLocalVersionAndRejectsConflicts() async throws {
    let f = try ProjectFixture(); defer { f.clean() }
    let (item, review) = try await f.archive()
    let manifest = try f.catalog.manifest(for: item)
    let upload = try #require(try f.catalog.snapshot().loadTransfers().jobs.first)
    let same = try RestorePlan.original(manifest, item: item, upload: upload)
    #expect(same.result == .identical && same.target.path == f.folder.path)
    var pending = upload
    pending.verified = nil
    #expect(throws: (any Error).self) { try RestorePlan.original(manifest, item: item, upload: pending) }
    let other = try manifest.summary(for: DriveAccount(permissionID: "other", label: nil))
    #expect(throws: (any Error).self) { try RestorePlan.original(manifest, item: other, upload: upload) }
    try review.commit(in: f.catalog, acknowledged: true, trash: SimulatedTrash(target: f.trash), defaults: f.defaults)
    let ready = try RestorePlan.original(manifest, item: item, upload: upload)
    #expect(ready.result == .ready && ready.target.path == f.folder.path)
    let saved = try await f.engine.save(item, using: ready, catalog: f.catalog)
    #expect(try RestorePlan.matches(manifest, at: saved.url))
    try Data([9]).write(to: f.file)
    #expect(throws: (any Error).self) { try RestorePlan.original(manifest, item: item, upload: upload) }
    #expect(try Data(contentsOf: f.file) == Data([9]))
}