import Foundation
import Testing
@testable import OffloadCore

private func restoreFixture(in parent: URL, size: Int64 = 200) -> RecoveryManifest {
    let file = Member(path: [], size: size, modified: Date(), digest: String(repeating: "a", count: 64), remote: "id")
    return RecoveryManifest(id: UUID(), name: "Song.wav", version: 1, original: parent.appendingPathComponent("Song.wav").path,
                            parent: "p", archived: Date(), members: [file])
}

private func restoreDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}

@Test func restoreBudgetIncludesOnlyLargestTemporaryFile() throws {
    let dir = Member(path: [], size: 0, modified: Date(), digest: nil)
    let files = [dir, Member(path: ["a"], size: 100, modified: Date(), digest: "a"),
                 Member(path: ["b"], size: 300, modified: Date(), digest: "b")]
    let shared = try RestoreVolumes(destination: 20_000, temporary: 22_000, shared: true).budget(for: files)
    #expect(shared.count == 1)
    #expect(shared[0].location == .combined)
    #expect(shared[0].required == 5 * 4096 + 700)
    #expect(shared[0].shortfall == 1180)
    let separate = try RestoreVolumes(destination: 10_000, temporary: 4_000, shared: false).budget(for: files)
    #expect(separate.map(\.shortfall) == [6784, 396])
    #expect(separate.map(\.location) == [.destination, .temporary])
    let unknown = RestoreVolumes(destination: nil, temporary: nil, shared: false)
    let empty = try unknown.budget(for: [dir])
    #expect(empty.count == 1)
    #expect(empty[0].shortfall == nil)
    let huge = restoreFixture(in: FileManager.default.temporaryDirectory, size: .max)
    #expect(throws: (any Error).self) { try unknown.budget(for: huge.members) }
}

@Test func restoreReviewRechecksDiskAndFolder() throws {
    let folder = try restoreDirectory(), other = try restoreDirectory()
    let fm = FileManager.default
    defer { for dir in [folder, other] { try? fm.removeItem(at: dir) } }
    let m = restoreFixture(in: folder), dest = RestoreDestination(selected: folder)
    let enough = RestoreVolumes(destination: 50_000, temporary: 50_000, shared: false)
    let plan = try RestorePlan(m, into: dest, mode: .saveAs("Other.wav"), volumes: enough)
    #expect(plan.result == .ready)
    #expect(plan.target.lastPathComponent == "Other.wav")
    try plan.recheck(volumes: enough)
    for low in [RestoreVolumes(destination: 0, temporary: 50_000, shared: false),
                RestoreVolumes(destination: 50_000, temporary: 0, shared: false)] {
        let blocked = try RestorePlan(m, into: dest, mode: .saveLocally, volumes: low)
        #expect(!blocked.canDownload)
        #expect(throws: (any Error).self) { try plan.recheck(volumes: low) }
    }
    try fm.moveItem(at: folder, to: other.appendingPathComponent("old"))
    #expect(throws: (any Error).self) { try RestorePlan(m, into: dest, mode: .saveLocally) }
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    #expect(throws: (any Error).self) { try plan.recheck(volumes: enough) }
    let link = folder.appendingPathComponent("link")
    try fm.createSymbolicLink(at: link, withDestinationURL: other)
    #expect(throws: (any Error).self) { try RestorePlan(m, into: RestoreDestination(selected: link), mode: .saveLocally) }
}

@Test func restoreNameValidation() throws {
    for invalid in ["", " ", ".", "..", "../name", "a/b", "a\0b", String(repeating: "a", count: 256)] {
        #expect(throws: (any Error).self) { try RestoreMode.saveAs(invalid).name(for: "Song.wav") }
    }
    let name = String(repeating: "é", count: 125) + ".wav"
    let copy = try RestoreMode.copyName(name, isFolder: false, number: 2)
    #expect(copy.utf8.count <= 255)
    #expect(copy.hasSuffix(" (Drive Copy 2).wav"))
    #expect(try RestoreMode.copyName("a.b", isFolder: true, number: 1) == "a.b (Drive Copy)")
}

@Test func restoreSuggestionsRequireExplicitAccountScopedApproval() throws {
    let folder = try restoreDirectory(), other = try restoreDirectory()
    defer { for dir in [folder, other] { try? FileManager.default.removeItem(at: dir) } }
    let suite = "OffloadTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let m = restoreFixture(in: folder)
    let item = try m.summary(for: DriveAccount(permissionID: "one", label: nil))
    let second = try m.summary(for: DriveAccount(permissionID: "two", label: nil))
    defaults.set(Data([0]), forKey: "folder") // A scan grant never authorizes a restore.
    #expect(try RestoreDestination.suggested(for: item, defaults: defaults) == nil)
    let chosen = RestoreDestination(selected: other)
    #expect(throws: (any Error).self) { try chosen.remember(for: item, asDefault: false, defaults: defaults) }
    try chosen.remember(for: item, asDefault: true, defaults: defaults)
    #expect(try RestoreDestination.suggested(for: item, defaults: defaults)?.folder
        .resolvingSymlinksInPath().standardizedFileURL.path == other.resolvingSymlinksInPath().standardizedFileURL.path)
    try RestoreDestination(selected: folder).remember(for: item, asDefault: false, defaults: defaults)
    #expect(try RestoreDestination.suggested(for: item, defaults: defaults)?.folder
        .resolvingSymlinksInPath().standardizedFileURL.path == folder.resolvingSymlinksInPath().standardizedFileURL.path)
    #expect(try RestoreDestination.suggested(for: second, defaults: defaults) == nil)
    defaults.set(Data([0]), forKey: "restore.\(item.accountKey).original.\(item.id.uuidString)")
    #expect(throws: (any Error).self) { try RestoreDestination.suggested(for: item, defaults: defaults) }
}

@Test func cancelledRestoreReviewDoesNotProceed() async throws {
    let folder = try restoreDirectory()
    defer { try? FileManager.default.removeItem(at: folder) }
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try RestorePlan(restoreFixture(in: folder), into: RestoreDestination(selected: folder), mode: .saveLocally)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
}
