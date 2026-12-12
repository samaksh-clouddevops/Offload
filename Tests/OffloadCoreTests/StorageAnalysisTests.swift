import Testing
import Foundation
@testable import OffloadCore

@Test func disjointFoldersAndTemporaryReview() throws {
    let root = URL(fileURLWithPath: "/Workspace", isDirectory: true)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func file(_ path: String, _ size: Int64, age: Int? = 31, project: String? = nil) -> Entry {
        Entry(url: root.appendingPathComponent(path, isDirectory: false), size: size, allocated: size,
              modified: age.map { now.addingTimeInterval(-Double($0) * 86_400) }, created: nil, accessed: nil,
              category: "Other", type: "", project: project, identity: path)
    }
    let snapshot = Snapshot(entries: [
        file("Mix/a.TMP", 10, age: 30), file("Mix/deep/b.temp", 40), file("Mix/deep/keep.tmp", 7, project: "Mix"),
        file("Mixes/unknown.tmp", 11, age: nil), file("Mixes/new.tmp", 9, age: 29), file("root.wav", 3)
    ], skipped: 0, date: now)
    let report = try FolderBreakdown(snapshot: snapshot, folder: root, now: now)
    #expect(report.groups.map(\.name) == ["Mix", "Mixes", "Files here"])
    #expect(report.groups.map(\.bytes) == [57, 20, 3])
    #expect(report.bytes == 80)
    #expect(report.temporary.map(\.bytes) == [40, 10])
    #expect(report.temporary.allSatisfy { $0.estimatedBytes == 0 })
    let mix = try FolderBreakdown(snapshot: snapshot, folder: root.appendingPathComponent("Mix"), now: now)
    #expect(mix.bytes == 57)
    #expect(mix.groups.map(\.name) == ["deep", "Files here"])
}

@Test func estimatesRequireKnownCachesAndSingleLinks() {
    let url = URL(fileURLWithPath: "/cache")
    var cache = StorageUsage(url: url, name: "npm", kind: .npm)
    cache.add(size: 10, allocated: 4096, links: 1)
    cache.add(size: 20, allocated: 8192, links: 2)
    cache.add(size: 30, allocated: 4096, links: nil)
    #expect(cache.bytes == 60)
    #expect(cache.estimatedBytes == 4096)
    for kind in [StorageUsage.Kind.workspace, .application, .temporary, .cache, .build] {
        var protected = StorageUsage(url: url, name: "pip", kind: kind)
        protected.add(size: 10, allocated: 4096, links: 1)
        #expect(protected.estimatedBytes == 0)
    }
}

@Test func applicationSurveyIsScopedAndReadOnly() throws {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: home) }
    func write(_ path: String, _ count: Int) throws -> URL {
        let file = home.appendingPathComponent(path, isDirectory: false)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: count).write(to: file)
        return file
    }
    let pip = try write("Library/Caches/pip/wheels/item", 4096)
    let linked = try write(".npm/_cacache/linked", 1024)
    try fm.linkItem(at: linked, to: home.appendingPathComponent("outside"))
    _ = try write("Library/Application Support/Code/User/workspaceStorage/one/data", 8192)
    _ = try write("Applications/Test.app/Contents/MacOS/tool", 2000)
    _ = try write("Library/Caches/unrecognized/pip/file", 300)
    _ = try write("Projects/pip/file", 5000)
    try fm.createSymbolicLink(at: pip.deletingLastPathComponent().appendingPathComponent("loop"), withDestinationURL: home)
    try fm.createSymbolicLink(at: home.appendingPathComponent("Library/Caches/redirect"), withDestinationURL: home)
    let survey = try ApplicationSurvey.scan(home: home, applications: home.appendingPathComponent("SystemApps"))
    #expect(survey.locations.map(\.bytes) == [8192, 4096, 2000, 1024, 300])
    #expect(survey.locations.map(\.kind) == [.workspace, .pip, .application, .npm, .cache])
    #expect(survey.skipped >= 1)
    let allocated = try pip.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize ?? 0
    #expect(survey.estimatedBytes == Int64(allocated))
    #expect(try Data(contentsOf: pip).count == 4096)
    #expect(try Scanner.scan(home).entries.allSatisfy { !$0.url.path.contains("/Library/") })
}