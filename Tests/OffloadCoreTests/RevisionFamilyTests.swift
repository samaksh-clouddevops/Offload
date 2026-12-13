import Foundation
import Testing
@testable import OffloadCore

private func revision(_ name: String, _ date: Double? = nil, project: String = "/Music/A") -> Entry {
    Entry(url: URL(fileURLWithPath: project + "/" + name), size: 12, allocated: 4096,
          modified: date.map { Date(timeIntervalSince1970: $0) }, created: nil, accessed: nil,
          category: "DAW sessions", type: "", project: project, identity: name)
}

@Test func revisionFamiliesAreDeterministicAndScoped() throws {
    let root = URL(fileURLWithPath: "/Music/A")
    let files = [revision("Café.flp"), revision("CAFE\u{301}_v02.FLP", 11), revision("Café 2025-10-04 16-25-30.flp", 18),
                 revision("Café rev 3.flp", .nan), revision("Café 34.flp"), revision("Café 2025-02-30 12-00-00.flp"),
                 revision("Café_v2.als"), revision("Café_v4.flp", project: "/Music/AB"),
                 revision("Café.flp", project: "/Music/AB"), revision("Café.flp")]
    let families = try RevisionFamily.groups(files, under: root)
    #expect(families.count == 1)
    let group = try #require(families.first)
    #expect(group.bytes == 48)
    #expect(group.members.first?.url.lastPathComponent == "Café 2025-10-04 16-25-30.flp")
    #expect(group.members[1].url.lastPathComponent == "CAFE\u{301}_v02.FLP")
    #expect(group.members.last?.chronology == nil)
    #expect(try RevisionFamily.groups(files.reversed(), under: root).first?.members.map(\.id) == group.members.map(\.id))
    #expect(try RevisionFamily.groups(files, under: root.deletingLastPathComponent()).count == 2)
}

@Test func revisionComparisonRequiresStableIndependentContent() throws {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: folder) }
    let urls = (1...5).map { folder.appendingPathComponent("Song v\($0).flp") }
    for i in 0...3 { try Data([i == 2 ? 1 : 2]).write(to: urls[i]) }
    try fm.linkItem(at: urls[0], to: urls[4])
    let entries = try Scanner.scan(folder).entries.sorted { $0.id < $1.id }
    try Data([2]).write(to: urls[3], options: .atomic)
    let result = try DuplicateDetector.compare(entries)
    #expect(result[urls[0].path] == .match(urls[1].path))
    #expect(result[urls[2].path] == .different)
    #expect(result[urls[3].path] == .unchecked)
    #expect(result[urls[4].path] == .sharedIdentity)
}

@Test func revisionFamilyCancellation() async {
    let work = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try RevisionFamily.groups([], under: URL(fileURLWithPath: "/Music"))
    }
    await #expect(throws: CancellationError.self) { try await work.value }
}