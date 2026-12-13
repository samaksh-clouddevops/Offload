import Foundation
import Testing
@testable import OffloadCore

@Test(arguments: [false, true])
func cloudOnlyPersistsAndRecognizesReturnedOriginal(edited: Bool) async throws {
    let f = try ProjectFixture(); defer { f.clean() }
    let (item, review) = try await f.archive()
    let other = try RecoveryCatalog(root: f.catalog.directory.deletingLastPathComponent(),
                                    account: DriveAccount(permissionID: "another-account", label: nil))
    let trash = SimulatedTrash(target: f.trash)
    #expect(throws: (any Error).self) { try review.commit(in: other, acknowledged: true, trash: trash, defaults: f.defaults) }
    try review.commit(in: f.catalog, acknowledged: true, trash: trash, defaults: f.defaults)
    let reopened = try RecoveryCatalog(root: f.catalog.directory.deletingLastPathComponent(), account: f.catalog.account)
    let records = try reopened.projects()
    #expect(records.map(\.state) == [.cloudOnly])
    #expect(records.first?.files == 2 && records.first?.bytes == 3)
    #expect(try other.projects().isEmpty)
    #expect(throws: (any Error).self) { try other.writeProject(review.record) }
    let grant = try #require(try reopened.snapshot().loadTransfers().jobs.first?.input?.grant)
    try FileManager.default.moveItem(at: f.trash, to: f.folder)
    if edited { try Data([7, 8]).write(to: f.file) }
    try reopened.reconcileProject(item, grant: grant)
    #expect(try reopened.project(item.id)?.state == (edited ? .attention : .returned))
    #expect(try Data(contentsOf: f.file) == (edited ? Data([7, 8]) : Data([1, 2])))
    #expect(try reopened.snapshot().versions.count == 1)
}

@Test func cloudOnlyRestorePreservesCollisionsAndVerifiesTheWholeTree() async throws {
    let f = try ProjectFixture(); defer { f.clean() }
    let (item, review) = try await f.archive()
    try review.commit(in: f.catalog, acknowledged: true, trash: SimulatedTrash(target: f.trash), defaults: f.defaults)
    let output = f.root.appendingPathComponent("Local")
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
    let destination = RestoreDestination(selected: output), manifest = try f.catalog.manifest(for: item)
    let first = try RestorePlan(manifest, into: destination, mode: .saveLocally)
    try Data([7]).write(to: first.target)
    await #expect(throws: (any Error).self) { try await f.engine.save(item, using: first, catalog: f.catalog) }
    #expect(try f.catalog.project(item.id)?.state == .cloudOnly)
    let second = try RestorePlan(manifest, into: destination, mode: .saveLocally)
    #expect(second.result == .keepBoth)
    await f.drive.interruptDownload()
    await #expect(throws: CancellationError.self) { try await f.engine.save(item, using: second, catalog: f.catalog) }
    #expect(try f.catalog.project(item.id)?.state == .cloudOnly)
    #expect(!FileManager.default.fileExists(atPath: second.target.path))
    let copy = try await f.engine.save(item, using: second, catalog: f.catalog)
    #expect(!copy.needsRepair)
    #expect(try RestorePlan.matches(manifest, at: copy.url))
    #expect(try Data(contentsOf: first.target) == Data([7]))
    try f.catalog.reconcileProject(item, grant: nil)
    #expect(try f.catalog.project(item.id)?.state == .restored)
}