import Foundation
import Testing
@testable import OffloadCore

private func copy(_ name: String, identity: String? = nil, project: String? = nil, size: Int64 = 12) -> Entry {
    Entry(url: URL(fileURLWithPath: "/Music/" + name), size: size, allocated: 4096,
          modified: Date(timeIntervalSince1970: 100), created: nil, accessed: nil, category: "Audio",
          type: "", project: project, identity: identity ?? name)
}

private func report(_ entries: [Entry], disk: String? = "disk-A", gap: Bool = false,
                    digest: (Entry) throws -> Data? = { _ in Data([1]) }) throws -> DuplicateReport {
    var attempt = ScanCoverage.Attempt()
    for entry in entries { try attempt.record(.indexed(bytes: entry.size)) }
    if gap { try attempt.record(.skipped(.accessDenied)) }
    let result = attempt.finish(.finished)
    let coverage = try #require(result)
    let scan = ScanStamp(generation: UUID(), scope: "/Music", identity: disk, policy: 1, coverage: coverage)
    return try DuplicateReport(entries, scan: scan, digest: digest, fingerprint: { $0.base64EncodedString() })
}

@Test func duplicateReviewBindsExactEvidenceAcrossScans() throws {
    let entries = [copy("first"), copy("second"), copy("alias", identity: "first")]
    let original = try #require(try report(entries).groups.first)
    #expect(original.independent == 2 && original.members.count == 3)
    let context = Data([1]), now = Date()
    var history = DuplicateReviewHistory()
    history.set(.reviewed, for: original, context: context, now: now)
    let saved = try JSONEncoder().encode(history)
    let reopened = try JSONDecoder().decode(DuplicateReviewHistory.self, from: saved)
    let fresh = try #require(try report(entries.reversed()).groups.first)
    #expect(reopened.decision(for: fresh, context: context, now: now) == .reviewed)
    #expect(reopened.decision(for: fresh, context: Data([2]), now: now) == nil)
    let changed = try [report(entries, disk: "disk-B"), report(entries, disk: nil), report(entries, gap: true),
                       report(entries) { _ in Data([2]) }, report(entries + [copy("new")]),
                       report([copy("first"), copy("second")]),
                       report([entries[0], copy("second", identity: "replacement"), entries[2]]),
                       report([entries[0], copy("second", project: "/Music"), entries[2]])]
    for result in changed {
        let group = try #require(result.groups.first)
        #expect(reopened.decision(for: group, context: context, now: now) == nil)
    }
    #expect(try report([entries[0], entries[2]]).groups.isEmpty)
}

@Test func duplicateReviewRemindersExpireAndCanBeReset() throws {
    var history = DuplicateReviewHistory()
    let group = try #require(try report([copy("a"), copy("b")]).groups.first)
    let context = Data(), now = Date(timeIntervalSince1970: 100), due = now.addingTimeInterval(7 * 86400)
    history.set(.remind(due), for: group, context: context, now: now)
    #expect(history.decision(for: group, context: context, now: now) == .remind(due))
    #expect(history.decision(for: group, context: context, now: due) == nil)
    history.set(.reviewed, for: group, context: context, now: due)
    history.set(nil, for: group, context: context, now: due)
    #expect(history.decision(for: group, context: context, now: due) == nil)
}

@Test func duplicateReviewDoesNotHideIncompleteComparisons() throws {
    let entries = [copy("a"), copy("b"), copy("changed"), copy("denied"), copy("different"), copy("solo", size: 99)]
    var checked = 0
    let result = try report(entries) { entry in
        checked += 1
        switch entry.identity {
        case "changed": return nil
        case "denied": throw CocoaError(.fileReadNoPermission)
        case "different": return Data([9])
        default: return Data([1])
        }
    }
    #expect(checked == 5)
    #expect(result.unverified.map(\.identity) == ["changed", "denied"])
    let group = try #require(result.groups.first)
    #expect(group.members.map(\.identity) == ["a", "b"] && group.reviewKey == nil)
    #expect(throws: CancellationError.self) { try report(entries) { _ in throw CancellationError() } }
}