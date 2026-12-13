import Foundation
import Testing
@testable import OffloadCore

struct ProjectFixture {
    let root: URL
    let folder: URL
    let catalog: RecoveryCatalog
    let drive = MemoryDrive()
    var engine: ArchiveEngine { ArchiveEngine(service: drive) }
    var file: URL { folder.appendingPathComponent("Song.flp") }
    var index: Index { Index(path: root.appendingPathComponent("index.sqlite").path) }
    var trash: URL { root.appendingPathComponent("simulated-trash") }
    var defaults: UserDefaults { UserDefaults(suiteName: root.lastPathComponent)! }

    init() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        folder = root.appendingPathComponent("Song", isDirectory: true)
        catalog = try RecoveryCatalog(root: root.appendingPathComponent("Support/Recovery"),
                                      account: DriveAccount(permissionID: "owner", label: nil))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Empty"), withIntermediateDirectories: true)
        try Data([1, 2]).write(to: file)
        try Data([3]).write(to: folder.appendingPathComponent(".hidden"))
    }

    func clean() {
        defaults.removePersistentDomain(forName: root.lastPathComponent)
        try? FileManager.default.removeItem(at: root)
    }

    func review(required: [String] = []) async throws -> (ProjectArchiveReview, BackupBatch) {
        let saved = try await index.save(Scanner.scan(folder), root: folder)
        let scan = try #require(saved.scan)
        let project = ProjectArchiveReview(folder: folder, account: catalog.account.key, scan: scan, scope: folder, required: required)
        let batch = try engine.review([folder], account: catalog.account, protected: catalog.support, project: project)
        return (project, batch)
    }

    func archive() async throws -> (BackupSummary, ArchiveRemoval) {
        let (project, batch) = try await review()
        try project.approve(batch)
        var book = TransferBook(account: catalog.account.key)
        let input = try #require(batch.items.first)
        book.enqueue(input, location: .music)
        let job = try #require(book.jobs.first)
        let manifest = try await engine.archive(folder, operation: job.id, parent: "project", manifestParent: "records",
                                                catalog: catalog.directory, reviewed: input, series: job.series)
        try catalog.recordProject(job, manifest: manifest, at: folder)
        book.finish(job.id, state: .complete, detail: "Verified", version: manifest.id)
        try catalog.snapshot().persist(book)
        _ = try await catalog.refresh(from: drive)
        let item = try #require(try catalog.snapshot().versions.first)
        let review = try await ArchiveRemoval.prepare(item, selected: folder, stamp: project.scan, scope: folder,
                                                      catalog: catalog, engine: engine)
        return (item, review)
    }
}

@Test func projectArchiveReviewIncludesHiddenAndEmptyPathsButNoTransfer() async throws {
    let fixture = try ProjectFixture(); defer { fixture.clean() }
    let (review, batch) = try await fixture.review(required: ["Song.flp", "External.wav"])
    let project = try #require(batch.items.first?.project)
    #expect(batch.items.map(\.id) == [fixture.folder.path])
    #expect(batch.bytes == 3 && batch.skipped.isEmpty)
    #expect(project.rows.contains { $0.id == "Empty" && $0.empty })
    #expect(project.rows.contains { $0.id == ".hidden" && $0.bytes == 1 })
    #expect(project.unresolved == ["External.wav"] && !project.eligible)
    try review.approve(batch)
    let wrong = try DriveAccount(permissionID: "someone-else", label: nil)
    let other = try fixture.engine.review([fixture.folder], account: wrong, protected: fixture.catalog.support, project: review)
    #expect(other.items.isEmpty)
    #expect(throws: (any Error).self) { try review.approve(other) }
    _ = try await fixture.review()
    #expect(throws: Index.OutdatedScan.self) { try review.approve(batch) }
    #expect(try fixture.catalog.snapshot().loadTransfers().jobs.isEmpty)
    #expect(await fixture.drive.files.isEmpty)
}

@Test func projectArchiveDriveVerificationDoesNotProveAnUnchangedSource() async throws {
    let f = try ProjectFixture(); defer { f.clean() }
    let (item, review) = try await f.archive()
    let record = review.record, now = Date()
    let check = record.source.completedCheck(version: item.id, verified: now)
    #expect(record.matchesOriginal(check, at: now))
    #expect(!record.matchesOriginal(check, at: now.addingTimeInterval(BackupCheck.lifetime)))
    let grant = try #require(try f.catalog.snapshot().loadTransfers().jobs.first?.input?.grant)
    let original = try f.catalog.inspect(item, grant: grant, remote: now)
    #expect(record.matchesOriginal(original, at: Date()))
    try Data([1, 2]).write(to: f.file, options: .atomic)
    let replaced = try f.catalog.inspect(item, grant: grant, remote: now)
    #expect(replaced.remoteVerified == now && replaced.local == .changed)
    #expect(!record.matchesOriginal(replaced, at: Date()))
}

@Test func projectArchiveReviewRejectsChangedAndSkippedChildren() async throws {
    let f = try ProjectFixture(); defer { f.clean() }
    let (review, batch) = try await f.review()
    try Data([1, 2]).write(to: f.file, options: .atomic)
    #expect(throws: (any Error).self) { try review.approve(batch) }
    try FileManager.default.createSymbolicLink(at: f.folder.appendingPathComponent("sample-link"), withDestinationURL: f.file)
    let (_, blocked) = try await f.review()
    #expect(blocked.items.isEmpty && blocked.skipped.first?.contains("sample-link") == true)
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        try review.approve(batch)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}