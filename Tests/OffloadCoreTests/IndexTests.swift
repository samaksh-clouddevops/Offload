import Testing
import Foundation
@testable import OffloadCore

@Test func scanAndRecover() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    defer { try? FileManager.default.removeItem(at:root) }
    let music = root.appendingPathComponent("Song")
    try FileManager.default.createDirectory(at:music,withIntermediateDirectories:true)
    try Data([1,2]).write(to:music.appendingPathComponent("Lead.wav"))
    try Data([3]).write(to:music.appendingPathComponent("Session.als"))
    try FileManager.default.createSymbolicLink(at:music.appendingPathComponent("loop"),withDestinationURL:music)
    let snapshot = try Scanner.scan(music)
    #expect(snapshot.entries.count == 2)
    #expect(snapshot.entries.allSatisfy { $0.project == $0.url.deletingLastPathComponent().path })
    let db = Index(path:root.appendingPathComponent("index.sqlite").path)
    let saved = try await db.save(snapshot,root:music)
    #expect(saved.scan?.coverage.reasons?[.symbolicLink] == 1)
    #expect(saved.scan?.coverage.indexedBytes == 3)
    #expect(try await db.load(music)?.entries == snapshot.entries)
    let file = music.appendingPathComponent("Bass.wav")
    try Data([4, 5]).write(to: file)
    let next = try Scanner.scan(music)
    let updated = try await db.save(next, root: music)
    if saved.history != nil {
        #expect(updated.history?.points.map(\.bytes) == [3, 5])
        #expect(updated.history?.change == nil) // The loop was skipped on both passes.
    }
    let old = Snapshot(entries: [], skipped: 0, date: .distantPast)
    await #expect(throws: Index.OutdatedScan.self) { try await db.save(old, root: music) }
    let interrupted = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await db.save(Snapshot(entries: [], skipped: 0, date: .distantFuture), root: music)
    }
    await #expect(throws: CancellationError.self) { try await interrupted.value }
    let reopened = Index(path: root.appendingPathComponent("index.sqlite").path)
    let cached = try await reopened.load(music)
    #expect(cached?.scan?.generation == next.scan?.generation)
    #expect(saved.scan?.current == false)
    let superseded = try Scanner.scan(music)
    _ = try Scanner.scan(music)
    await #expect(throws: Index.OutdatedScan.self) { try await reopened.save(superseded, root: music) }
    #expect(throws: (any Error).self) { try Scanner.scan(file) }
    #expect(cached?.entries == next.entries)
    #expect(cached?.history?.points.map(\.bytes) == updated.history?.points.map(\.bytes))
}

@Test func duplicateContentAndLinks() throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
    defer { try? FileManager.default.removeItem(at:root) }
    for (name,content) in [("one","abc"),("two","abc"),("three","xyz")] {
        try Data(content.utf8).write(to:root.appendingPathComponent(name))
    }
    try FileManager.default.linkItem(at:root.appendingPathComponent("one"),to:root.appendingPathComponent("linked"))
    let groups = try DuplicateDetector.groups(Scanner.scan(root).entries)
    #expect(groups.count == 1)
    #expect(groups.first?.count == 2)
    let expanded = try DuplicateDetector.groups(Scanner.scan(root).entries, includeLinks: true)
    #expect(expanded.first?.map(\.url.lastPathComponent) == ["linked", "one", "two"])
}
