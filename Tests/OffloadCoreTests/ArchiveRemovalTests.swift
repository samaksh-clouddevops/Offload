import Foundation
import Testing
@testable import OffloadCore

struct SimulatedTrash: ProjectTrash {
    let target: URL
    var denied = false
    func move(_ selected: URL) throws -> URL {
        if denied { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.moveItem(at: selected, to: target)
        return target
    }
}

@Test func archiveRemovalRequiresFreshUnchangedEvidence() async throws {
    let f = try ProjectFixture(); defer { f.clean() }
    let (item, review) = try await f.archive()
    let trash = SimulatedTrash(target: f.trash)
    func commit() throws { try review.commit(in: f.catalog, acknowledged: true, trash: trash, defaults: f.defaults) }
    let snapshot = try f.catalog.snapshot(), initial = try snapshot.loadTransfers()
    var book = initial
    book.pins.insert(item.id); try snapshot.persist(book)
    #expect(throws: (any Error).self) { try commit() }
    book = initial; book.jobs[0].state = .running; try snapshot.persist(book)
    #expect(throws: (any Error).self) { try commit() }
    book = initial; book.checks[item.id] = nil; try snapshot.persist(book)
    #expect(throws: (any Error).self) { try commit() }
    let input = try #require(initial.jobs.first?.input)
    book = initial
    book.schedules.append(try BackupSchedule(input, minutes: 15, conditions: ProjectConditions(), projectScan: review.stamp))
    try snapshot.persist(book)
    #expect(throws: (any Error).self) { try commit() }
    try snapshot.persist(initial)
    f.defaults.set(try JSONEncoder().encode([f.folder.path]), forKey: "keptProjects")
    #expect(throws: (any Error).self) { try commit() }
    f.defaults.removeObject(forKey: "keptProjects")
    #expect(throws: (any Error).self) {
        try review.commit(in: f.catalog, acknowledged: false, trash: trash, defaults: f.defaults)
    }
    #expect(throws: (any Error).self) {
        try review.commit(in: f.catalog, acknowledged: true, trash: trash, defaults: f.defaults,
                          journal: { _ in throw CocoaError(.fileWriteOutOfSpace) })
    }
    #expect(try f.catalog.project(item.id)?.state == .archived)
    let manifest = try f.catalog.manifest(for: item)
    let remote = try #require(manifest.members.compactMap(\.remote).first)
    await f.drive.lose(remote)
    await #expect(throws: (any Error).self) {
        try await ArchiveRemoval.prepare(item, selected: f.folder, stamp: review.stamp, scope: f.folder,
                                         catalog: f.catalog, engine: f.engine)
    }
    try Data([9, 9]).write(to: f.file)
    #expect(throws: (any Error).self) { try commit() }
    #expect(try Data(contentsOf: f.file) == Data([9, 9]))
    #expect(!FileManager.default.fileExists(atPath: f.trash.path))
}

@Test(arguments: [Date.distantPast, Date.distantFuture])
func archiveRemovalRejectsExpiredOrFutureChecks(_ date: Date) async throws {
    let f = try ProjectFixture(); defer { f.clean() }
    let (item, review) = try await f.archive()
    let snapshot = try f.catalog.snapshot()
    var book = try snapshot.loadTransfers()
    book.checks[item.id] = date
    try snapshot.persist(book)
    await #expect(throws: ArchiveFailure.self) {
        try await ArchiveRemoval.prepare(item, selected: f.folder, stamp: review.stamp, scope: f.folder,
                                         catalog: f.catalog, engine: f.engine)
    }
    #expect(try f.catalog.project(item.id)?.state == .archived)
    #expect(try Data(contentsOf: f.file) == Data([1, 2]))
}

@Test(arguments: ["added", "missing", "replaced", "link", "denied", "collision", "intent", "outcome", "lateEdit"])
func archiveRemovalNeverReplaysUncertainWork(_ change: String) async throws {
    let f = try ProjectFixture(); defer { f.clean() }
    let (item, review) = try await f.archive()
    let fm = FileManager.default, trash = SimulatedTrash(target: f.trash, denied: change == "denied")
    switch change {
    case "added": try Data([4]).write(to: f.folder.appendingPathComponent("Extra"))
    case "missing": try fm.moveItem(at: f.file, to: f.root.appendingPathComponent("Moved"))
    case "replaced": try Data([1, 2]).write(to: f.file, options: .atomic)
    case "link": try fm.linkItem(at: f.file, to: f.root.appendingPathComponent("Linked"))
    case "collision": try Data([5]).write(to: f.trash)
    case "intent":
        var record = review.record; record.state = .moving; try f.catalog.writeProject(record)
    default: break
    }
    func commit() throws {
        try review.commit(in: f.catalog, acknowledged: true, trash: trash, defaults: f.defaults) { record in
            if change == "outcome" && record.state != .moving { throw CocoaError(.fileWriteOutOfSpace) }
            try f.catalog.writeProject(record)
            if change == "lateEdit" && record.state == .moving { try Data([7, 8]).write(to: f.file) }
        }
    }
    #expect(throws: (any Error).self) { try commit() }
    #expect(throws: (any Error).self) { try commit() }
    #expect(fm.fileExists(atPath: f.folder.path) == (change != "outcome"))
    if change == "lateEdit" {
        #expect(try Data(contentsOf: f.file) == Data([7, 8]))
        #expect(!fm.fileExists(atPath: f.trash.path))
    }
    if ["intent", "outcome", "denied", "collision", "lateEdit"].contains(change) {
        #expect(try f.catalog.projects().first?.state == .attention)
    }
    #expect(try f.catalog.project(item.id)?.state != .cloudOnly)
}