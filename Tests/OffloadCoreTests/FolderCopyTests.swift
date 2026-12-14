import Foundation
import Testing
@testable import OffloadCore

@Test func folderCopiesMatchFullPathAndContentRatherThanPositionOrDate() throws {
    let operation = UUID(), series = UUID(), date = Date(timeIntervalSince1970: 300)
    let digest = String(repeating: "a", count: 64)
    let old = RecoveryManifest(id: UUID(), name: "Session", version: 1, original: "", parent: "old",
        archived: date, members: [
            Member(path: [], size: 0, modified: date, digest: nil),
            Member(path: ["Audio"], size: 0, modified: date, digest: nil),
            Member(path: ["Audio", "mix"], size: 5, modified: date, digest: digest, remote: "original")
        ], series: series)
    let plan = try FolderCopies(previous: old, name: old.name, series: series, operation: operation, parent: "new")
    let local = Member(path: ["Audio", "mix"], size: 5, modified: .distantFuture, digest: digest)
    let candidate = try #require(plan.source(for: local))
    #expect(candidate.id == "original" && candidate.parent == "old")
    #expect(candidate.key == "\(old.id)-2-\(digest)")
    #expect(FolderCopySource.memberKey(operation, index: 3, digest: digest) == "\(operation)-3-\(digest)")
    #expect(plan.source(for: Member(path: ["mix"], size: 5, modified: date, digest: digest)) == nil)
    #expect(plan.source(for: Member(path: local.path, size: 6, modified: date, digest: digest)) == nil)
    #expect(plan.source(for: Member(path: local.path, size: 5, modified: date, digest: String(repeating: "b", count: 64))) == nil)
    #expect(plan.source(for: old.members[1]) == nil)
    for (name, group, id, parent) in [(old.name, UUID(), operation, "new"), ("Other", series, operation, "new"),
                                     (old.name, series, old.id, "new"), (old.name, series, operation, old.parent)] {
        let unrelated = try FolderCopies(previous: old, name: name, series: group, operation: id, parent: parent)
        #expect(unrelated.source(for: local) == nil)
    }
}

@Test func folderCopiesRejectAmbiguousManifestPaths() throws {
    let series = UUID(), date = Date()
    let member = Member(path: ["mix"], size: 5, modified: date, digest: String(repeating: "a", count: 64), remote: "file")
    let old = RecoveryManifest(id: UUID(), name: "Session", version: 1, original: "", parent: "old", archived: date,
        members: [Member(path: [], size: 0, modified: date, digest: nil), member, member], series: series)
    #expect(throws: ArchiveFailure.self) {
        try FolderCopies(previous: old, name: old.name, series: series, operation: UUID(), parent: "new")
    }
}
