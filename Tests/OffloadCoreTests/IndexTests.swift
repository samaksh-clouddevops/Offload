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
    try await db.save(snapshot,root:music)
    #expect(try await db.load(music)?.entries == snapshot.entries)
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
}
