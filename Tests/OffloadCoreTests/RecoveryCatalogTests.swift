import Foundation
import Testing
@testable import OffloadCore

private struct CatalogDrive: RecoverySource {
    var records: [Data]
    var offline = false

    func list(query: String) async throws -> [String] {
        if offline { throw URLError(.notConnectedToInternet) }
        #expect(query.contains("'me' in owners"))
        return query.contains("in parents") ? records.indices.map { String($0) } : ["recovery"]
    }
    func metadata(_ id: String) async throws -> RemoteMetadata {
        let index = try #require(Int(id))
        return RemoteMetadata(size: Int64(records[index].count), sha256: nil)
    }
    func download(_ id: String, to url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let index = try #require(Int(id))
        try records[index].write(to: url, options: .withoutOverwriting)
        progress(Int64(records[index].count))
    }
    func upload(_ url: URL, name: String, key: String, parent: String) async throws -> String {
        Issue.record("Refreshing the catalog must not upload files")
        throw URLError(.unsupportedURL)
    }
}

private func backup(sizes: [Int64] = [8, 12], id: UUID = UUID()) -> RecoveryManifest {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    var members = [Member(path: [], size: 0, modified: date, digest: nil),
                   Member(path: ["Empty"], size: 0, modified: date, digest: nil)]
    for (i, size) in sizes.enumerated() {
        members.append(Member(path: ["\(i).wav"], size: size, modified: date,
                              digest: String(repeating: "a", count: 64), remote: "file\(i)"))
    }
    return RecoveryManifest(id: id, name: "Mix", version: 1, original: "/Music/Mix",
                            parent: "parent", archived: date, members: members)
}

@Test func accountCatalogIgnoresLegacyDataAndRejectsAnotherAccountsSelection() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let item = backup()
    let data = try JSONEncoder().encode(item)
    let legacy = root.appendingPathComponent("\(item.id).json")
    try data.write(to: legacy)
    let one = try DriveAccount(permissionID: "one", label: "Same name")
    let two = try DriveAccount(permissionID: "two", label: "Same name")
    let a = try RecoveryCatalog(root: root, account: one)
    let b = try RecoveryCatalog(root: root, account: two)
    #expect(a.directory != b.directory)
    #expect(try a.snapshot().versions.isEmpty)
    let source = CatalogDrive(records: [data])
    #expect(try await a.refresh(from: source) == 0)
    #expect(try b.snapshot().versions.isEmpty)
    #expect(try Data(contentsOf: legacy) == data)
    let renamed = try DriveAccount(permissionID: "one", label: "New name")
    let reopened = try RecoveryCatalog(root: root, account: renamed)
    let cached = try reopened.snapshot()
    let selection = try #require(cached.versions.first)
    #expect(cached.accountLabel == "New name")
    #expect(selection.isFolder && selection.fileCount == 2 && selection.bytes == 20)
    #expect(try reopened.manifest(for: selection) == item)
    // Even the same backup UUID in another catalog must not authorize an old selection.
    #expect(try await b.refresh(from: source) == 0)
    #expect(throws: ArchiveFailure.self) { _ = try b.manifest(for: selection) }
}

@Test func failedAndPartialRefreshPreserveLastCompleteCatalog() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let account = try DriveAccount(permissionID: "owner", label: nil)
    let catalog = try RecoveryCatalog(root: root, account: account)
    defer { try? FileManager.default.removeItem(at: root) }
    let first = backup(), second = backup(sizes: [])
    let encoder = JSONEncoder()
    let initial = CatalogDrive(records: [try encoder.encode(first)])
    #expect(try await catalog.refresh(from: initial) == 0)
    let snapshot = try catalog.snapshot()
    #expect(snapshot.lastRefresh != nil)
    let offline = CatalogDrive(records: [], offline: true)
    await #expect(throws: URLError.self) { _ = try await catalog.refresh(from: offline) }
    #expect(try catalog.snapshot().versions.map(\.id) == [first.id])
    let partial = CatalogDrive(records: [Data("invalid".utf8), try encoder.encode(backup(sizes: [.max, 1])),
                                        try encoder.encode(backup(sizes: [42], id: first.id)), try encoder.encode(second)])
    #expect(try await catalog.refresh(from: partial) == 3)
    try Data().write(to: catalog.directory.appendingPathComponent("broken.json"))
    let result = try catalog.snapshot()
    #expect(result.lastRefresh == snapshot.lastRefresh)
    #expect(result.unreadable == 1)
    #expect(result.versions.count == 2)
    #expect(result.versions.first { $0.id == first.id }?.bytes == 20)
    #expect(result.versions.first { $0.id == second.id }?.fileCount == 0)
}
