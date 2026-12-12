import Testing
import Foundation
@testable import OffloadCore

@Test func verifiedReviewDeduplicatesCoverageAndExcludesUnsafeSavings() throws {
    let now = Date(), a = UUID(), b = UUID()
    let entries = ["track", "linked", "project", "pinned"].map { name in
        Entry(url: URL(fileURLWithPath: "/Mix/" + name), size: 5, allocated: 4096, modified: now,
              created: nil, accessed: nil, category: "Audio", type: "", project: name == "project" ? "mix" : nil, identity: name)
    }
    let files = Dictionary(uniqueKeysWithValues: entries.map {
        ($0.id, CheckedFile(identity: $0.identity, bytes: 5, allocated: 4096, links: $0.identity == "linked" ? 2 : 1, modified: now))
    })
    let folder = BackupCheck(version: a, path: "/Mix", local: .identical, remoteVerified: now, checked: now, files: files)
    let pin = BackupCheck(version: b, path: "/Mix/pinned", local: .identical, remoteVerified: now, checked: now,
                          files: files.filter { $0.key == "/Mix/pinned" })
    let snapshot = Snapshot(entries: entries, skipped: 0, date: now)
    let checks = [a: folder, b: pin]
    let report = try BackupStorageReview(snapshot: snapshot, checks: checks, pins: [b], now: now)
    #expect(report.logical == 20 && report.count == 4)
    #expect(report.estimated == 4096 && report.projects == ["mix"])
    let expired = try BackupStorageReview(snapshot: snapshot, checks: checks, pins: [], now: now.addingTimeInterval(901))
    #expect(expired.logical == 0 && expired.estimated == 0)
    let unknown = BackupCheck(version: a, path: "/Mix", local: .unavailable, remoteVerified: now, checked: now, files: files)
    #expect(unknown.status(at: now) == .unknown)
    #expect(try BackupStorageReview(snapshot: snapshot, checks: [a: unknown], pins: [], now: now).estimated == 0)
}

@Test func localChecksDoNotRenewOrBorrowDriveVerification() {
    let origin = Date(), id = UUID()
    func local(_ version: UUID, seconds: TimeInterval) -> BackupCheck {
        BackupCheck(version: version, path: "/Mix", local: .identical, remoteVerified: nil,
                    checked: origin.addingTimeInterval(seconds), files: [:])
    }
    let prior = BackupCheck(version: id, path: "/Mix", local: .missing, remoteVerified: origin,
                            checked: origin, files: [:])
    let refreshed = local(id, seconds: 300).retainingRemote(from: prior)
    #expect(refreshed.remoteVerified == origin)
    #expect(refreshed.status(at: origin.addingTimeInterval(899)) == .backed)
    #expect(refreshed.status(at: origin.addingTimeInterval(900)) == .unknown)
    #expect(local(id, seconds: 900).retainingRemote(from: refreshed).remoteVerified == nil)
    #expect(local(UUID(), seconds: 300).retainingRemote(from: prior).remoteVerified == nil)
    #expect(local(id, seconds: -1).retainingRemote(from: prior).remoteVerified == nil)
}

@Test func newerOrTiedInconclusiveChecksOverrideOverlappingCoverage() throws {
    let now = Date(), folder = UUID(), single = UUID()
    let entry = Entry(url: URL(fileURLWithPath: "/Mix/track"), size: 3, allocated: 4096, modified: now,
                      created: nil, accessed: nil, category: "Audio", type: "", project: nil, identity: "track")
    let file = CheckedFile(identity: entry.identity, bytes: 3, allocated: 4096, links: 1, modified: now)
    let snapshot = Snapshot(entries: [entry], skipped: 0, date: now)
    for (covered, uncertain) in [("/Mix", entry.id), (entry.id, "/Mix"), (entry.id, entry.id)] {
        let valid = BackupCheck(version: folder, path: covered, local: .identical, remoteVerified: now,
                                checked: now, files: [entry.id: file])
        for delta in [-1.0, 0, 1] {
            let other = BackupCheck(version: single, path: uncertain, local: .unavailable, remoteVerified: nil,
                                    checked: now.addingTimeInterval(delta), files: [:])
            let report = try BackupStorageReview(snapshot: snapshot, checks: [folder: valid, single: other],
                                                 pins: [], now: now.addingTimeInterval(2))
            #expect(report.estimated == (delta < 0 ? 4096 : 0))
            #expect(report.logical == (delta < 0 ? 3 : 0))
        }
    }
}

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