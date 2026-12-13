import Foundation
import Testing
@testable import OffloadCore

private let scanDate = Date(timeIntervalSince1970: 1_800_000_000)

private func media(_ path: String, days: Int? = 91, project: String? = nil, size: Int64 = 10) -> Entry {
    Entry(url: URL(fileURLWithPath: path, isDirectory: false), size: size, allocated: 4096,
          modified: days.map { scanDate.addingTimeInterval(-Double($0) * 86_400) }, created: nil,
          accessed: nil, category: path.hasSuffix(".flp") ? "DAW sessions" : "Audio", type: "",
          project: project, identity: path)
}

private func recommendations(_ entries: [Entry], skipped: Int = 0, checks: [UUID: BackupCheck] = [:],
                             pins: Set<UUID> = [], history: Bool = true, seconds: Double = 0) throws -> GuidedStorage {
    try GuidedStorage(snapshot: Snapshot(entries: entries, skipped: skipped, date: scanDate),
                      checks: checks, pins: pins, historyAvailable: history,
                      now: scanDate.addingTimeInterval(seconds))
}

@Test func guidedReviewUsesExactIndexedGroupsAndFixedScanAge() throws {
    let old = media("/Audio/first.wav"), other = media("/Another/first.wav")
    let session = media("/Mix/Final.flp", days: 3, project: "/Mix")
    let sample = media("/Mix/Samples/old.wav", project: "/Mix")
    let entries = [old, other, session, sample, old, media("/Audio/new.wav", days: 90),
                   media("/Audio/unknown.wav", days: nil)]
    let report = try recommendations(entries)
    let later = try recommendations(Array(entries.reversed()), seconds: 365 * 86_400)
    #expect(report.groups == later.groups)
    #expect(report.categories == ["Audio": 50, "DAW sessions": 10])
    #expect(report.groups.map(\.folder) == ["/Another", "/Audio", "/Mix"])
    #expect(report.groups.map(\.logicalBytes) == [10, 10, 20])
    #expect(report.groups[1].members == [old.id])
    #expect(report.groups[2].members == [session.id, sample.id])
    #expect(report.groups[2].reason == .recentProject)
    #expect(try recommendations([sample]).groups.first?.reason == .project)
    #expect(try recommendations([]).groups.isEmpty)
}

@Test func guidedReviewPrioritizesByEvidenceWithoutGuessingProjectCompletion() throws {
    let first = media("/Mix/Song v1.flp", days: 120, project: "/Mix")
    let next = media("/Mix/Song v2.flp", days: 100, project: "/Mix")
    let audio = media("/Mix/sample.wav", project: "/Mix")
    let entries = [first, audio, next]
    let report = try recommendations(entries)
    #expect(report.groups[0].decision.action == .archiveFirst)
    #expect(try recommendations(entries, skipped: 1).groups[0].decision.action == .inspect)
    #expect(try recommendations(entries + [media("/Mix/new.wav", days: 1, project: "/Mix")]).groups[0].decision.action == .keep)
    let rows = try ExplorerQuery().results(Snapshot(entries: entries, skipped: 0, date: scanDate), checks: [:], pins: [], now: scanDate)
    let review = ProjectReview(members: rows)
    #expect(review.audio == 1 && review.sessions.map(\.id) == [next.id, first.id])
    #expect(review.assessment(review.sessions[1]).hasPrefix("Needs review"))
    #expect(BackupLocation.suggested(for: audio) == .music)
    #expect(BackupLocation.suggested(for: media("/Downloads/file.wav")) == .downloads)
    #expect(BackupLocation.photos.components == ["Personal Media", "Photos"])
}

@Test func creatorActionsRespectFreshnessAndEvidence() throws {
    let clip = media("/Clips/track.wav"), session = media("/Mix/Song.flp", project: "/Mix")
    let group = try #require(try recommendations([clip]).groups.first)
    #expect(group.nextAction(current: false, connected: true, stale: false) == .rescan)
    #expect(group.nextAction(current: true, connected: false, stale: true) == .connect)
    #expect(group.nextAction(current: true, connected: true, stale: true) == .refresh)
    #expect(group.nextAction(current: true, connected: true, stale: false) == .media)
    func action(_ entry: Entry, skipped: Int = 0, changed: Bool = false) throws -> CreatorAction {
        let check = BackupCheck(version: UUID(), path: entry.id, local: .changed, remoteVerified: nil, checked: scanDate, files: [:])
        let result = try recommendations([entry], skipped: skipped, checks: changed ? [check.version: check] : [:])
        return try #require(result.groups.first).nextAction(current: true, connected: true, stale: false)
    }
    #expect(try action(session) == .project)
    #expect(try action(session, skipped: 1) == .dependencies)
    #expect(try action(session, changed: true) == .compare)
    #expect(try action(clip, changed: true) == .inspect)
    #expect(try action(media(session.id, days: 1, project: "/Mix")) == .keep)
}

@Test func creatorSpaceEstimateRequiresFreshSingleFileEvidence() {
    let clip = media("/Clips/track.wav")
    func check(links: Int = 1, remote: Date? = scanDate, path: String? = nil) -> BackupCheck {
        let file = CheckedFile(identity: clip.identity, bytes: clip.size, allocated: 4096, links: links, modified: clip.modified)
        return BackupCheck(version: UUID(), path: path ?? clip.id, local: .identical, remoteVerified: remote,
                           checked: scanDate, files: [clip.id: file])
    }
    let verified = check()
    #expect(verified.reviewBytes(for: clip, at: scanDate) == clip.size)
    #expect(verified.reviewBytes(for: clip, at: scanDate.addingTimeInterval(BackupCheck.lifetime)) == nil)
    #expect(verified.reviewBytes(for: media(clip.id, size: 20), at: scanDate) == nil)
    #expect(verified.reviewBytes(for: media(clip.id, project: "/Clips"), at: scanDate) == nil)
    #expect(check(links: 2).reviewBytes(for: clip, at: scanDate) == nil)
    #expect(check(remote: nil).reviewBytes(for: clip, at: scanDate) == nil)
    #expect(check(path: "/Clips").reviewBytes(for: clip, at: scanDate) == nil)
}

@Test func guidedReviewLargeArchiveBoundaryAndDestination() throws {
    func archive(_ name: String, _ size: Int64) -> Entry {
        let file = media("/Old/" + name)
        return Entry(url: file.url, size: size, allocated: size, modified: file.modified, created: nil, accessed: nil,
                     category: "Archives", type: "", project: nil, identity: file.identity)
    }
    let big = archive("old.zip", 104_857_600), small = archive("small.zip", 104_857_599)
    let report = try recommendations([small, big])
    #expect(report.groups.first?.members == [big.id])
    #expect(report.groups.first?.reason == .largeArchive)
    #expect(report.groups.first?.nextAction(current: true, connected: true, stale: false) == .files)
    #expect(BackupLocation.suggested(for: big) == .archives)
}

@Test func guidedReviewProtectsPinsAndDowngradesIncompleteEvidence() throws {
    let entry = media("/Mix/track.wav"), id = UUID()
    let check = BackupCheck(version: id, path: "/Mix", local: .changed, remoteVerified: nil,
                            checked: scanDate, files: [:])
    let report = try recommendations([entry, media("/Mixes/track.wav")], checks: [id: check], pins: [id])
    #expect(report.groups.map(\.reason) == [.olderMedia, .pinned])
    #expect(try recommendations([entry], checks: [id: check]).groups.first?.reason == .conflicting)
    #expect(try recommendations([entry], pins: [id]).groups.first?.reason == .incomplete)
    #expect(try recommendations([entry], history: false).groups.first?.reason == .incomplete)
    #expect(try recommendations([entry], skipped: 1).groups.first?.reason == .incomplete)
}

@Test func guidedReviewExpiresRemoteEvidenceAndRespectsOverlappingChecks() throws {
    let entry = media("/Mix/track.wav"), a = UUID(), b = UUID()
    let file = CheckedFile(identity: entry.identity, bytes: 10, allocated: 4096, links: 1, modified: entry.modified)
    let folder = BackupCheck(version: a, path: "/Mix", local: .identical, remoteVerified: scanDate,
                             checked: scanDate.addingTimeInterval(300), files: [entry.id: file])
    let conflict = BackupCheck(version: b, path: entry.id, local: .changed, remoteVerified: nil,
                               checked: folder.checked, files: [:])
    let fresh = try recommendations([entry], checks: [a: folder], seconds: 899)
    #expect(fresh.groups.isEmpty)
    #expect(fresh.verifiedBytes == 10 && fresh.indexedBytes == 10)
    #expect(try recommendations([entry], checks: [a: folder], history: false, seconds: 899).verifiedBytes == nil)
    #expect(fresh.refreshAt == scanDate.addingTimeInterval(900))
    let expired = try recommendations([entry], checks: [a: folder], seconds: 900)
    #expect(expired.groups.first?.members == [entry.id])
    #expect(expired.refreshAt == nil)
    #expect(expired.verifiedBytes == nil)
    let overlapping = try recommendations([entry], checks: [a: folder, b: conflict], seconds: 899)
    #expect(overlapping.groups.first?.reason == .conflicting)
    let changed = media("/Mix/track.wav", size: 11)
    #expect(try recommendations([changed], checks: [a: folder], seconds: 899).groups.count == 1)
}

@Test func explorerIntersectsScopeFiltersAndVisibleSelection() throws {
    let first = media("/Mix/A.wav", days: 2, size: 20)
    let nested = media("/Mix/Sub/A.wav", days: 2, size: 30)
    let outside = media("/Mixes/A.wav", days: 2, size: 40)
    let entries = [outside, nested, first, first, media("/Mix/old.wav"), media("/Mix/unknown.wav", days: nil)]
    let snapshot = Snapshot(entries: entries, skipped: 0, date: scanDate)
    var query = ExplorerQuery()
    query.folder = URL(fileURLWithPath: "/Mix", isDirectory: true)
    query.kinds = ["Video", "Audio"]; query.recentDays = 7; query.text = "a.WAV"
    let rows = try query.results(snapshot, checks: [:], pins: [], now: scanDate)
    #expect(rows.map(\.id) == [nested.id, first.id])
    query.direct = true
    let direct = try query.results(snapshot, checks: [:], pins: [], now: scanDate)
    let selection = FileSelection(visible: direct, ids: [outside.id, nested.id, first.id])
    #expect(selection.rows.map(\.id) == [first.id] && selection.logical == 20)
    #expect(selection.verified == 0 && selection.kinds == ["Audio": 1])
    query.members = [nested.id]
    #expect(try query.results(snapshot, checks: [:], pins: [], now: scanDate).isEmpty)
}

@Test func explorerProjectsSortAndRespectKnownPins() throws {
    let items = [media("/Mix/b.wav", project: "/Mix"), media("/Mix/a.wav", project: "/Mix"), media("/Other/file.wav")]
    let version = UUID()
    let check = BackupCheck(version: version, path: "/Mix", local: .changed, remoteVerified: nil, checked: scanDate, files: [:])
    let snapshot = Snapshot(entries: items, skipped: 0, date: scanDate)
    var query = ExplorerQuery(); query.collection = .projects; query.pinnedOnly = true; query.status = .conflict
    let results = try query.results(snapshot, checks: [version: check], pins: [version], now: scanDate)
    #expect(results.map(\.name) == ["a.wav", "b.wav"])
    #expect(try query.results(snapshot, checks: [version: check], pins: [], now: scanDate).isEmpty)
    #expect(try query.results(snapshot, checks: [version: check], pins: [version], now: scanDate.addingTimeInterval(901)).isEmpty)
}

@Test func transferSpeedResetsAfterStallOffsetChangeAndPause() {
    var estimate = TransferSamples()
    for i in 0...3 { estimate.record(Int64(i * 110), at: Double(i)) }
    #expect(estimate.speed == 110)
    estimate.record(330, at: 4)
    #expect(estimate.speed == nil)
    estimate.record(10, at: 5)
    #expect(estimate.speed == nil)
    for i in 1...3 { estimate.record(Int64(10 + i * 10), at: Double(5 + i)) }
    #expect(estimate.speed == 10)
    estimate.record(100, at: 20)
    #expect(estimate.speed == nil)
}

@Test func approvalIsRestrictedToExactReviewedMembersAndScope() throws {
    let entry = media("/Mix/track.wav"), plan = UUID()
    let report = try recommendations([entry])
    let group = report.groups[0]
    func approval(_ scope: String, _ path: String) -> GuidedApproval? {
        GuidedApproval(plan: plan, scope: scope, scan: scanDate, approved: scanDate, group: group, path: path, pinDigest: Data())
    }
    #expect(approval("/Mi", entry.id) == nil)
    #expect(approval("/Mix", "/Mix/different.wav") == nil)
    let data = try PropertyListEncoder().encode(approval("/Mix", entry.id))
    let receipt = try PropertyListDecoder().decode(GuidedApproval.self, from: data)
    #expect(receipt.plan == plan && receipt.evidence == group.evidence[entry.id])
    #expect(receipt.isCurrent(path: entry.id, pinDigest: Data(), checks: [:], at: scanDate))
    #expect(!receipt.isCurrent(path: "/Mix/different.wav", pinDigest: Data(), checks: [:], at: scanDate))
    #expect(!receipt.isCurrent(path: entry.id, pinDigest: Data([1]), checks: [:], at: scanDate))
    let updated = try recommendations([media(entry.id, size: 300)])
    #expect(updated.groups.first != group)
}

@Test func guidedApprovalRechecksCoveringVerificationAtDispatch() throws {
    let entry = media("/Mix/clip.wav"), id = UUID()
    let check = BackupCheck(version: id, path: "/Mix", local: .changed, remoteVerified: scanDate,
                            checked: scanDate.addingTimeInterval(300), files: [:])
    let group = try recommendations([entry], checks: [id: check], seconds: 300).groups[0]
    let approval = GuidedApproval(plan: UUID(), scope: "/", scan: scanDate, approved: check.checked,
                                  group: group, path: entry.id, pinDigest: Data())
    func valid(_ checks: [UUID: BackupCheck], seconds: Double) -> Bool {
        approval?.isCurrent(path: entry.id, pinDigest: Data(), checks: checks,
                            at: scanDate.addingTimeInterval(seconds)) == true
    }
    #expect(valid([id: check], seconds: 899))
    #expect(!valid([id: check], seconds: 900))
    #expect(!valid([:], seconds: 400))
    let newer = BackupCheck(version: UUID(), path: entry.id, local: .changed, remoteVerified: nil,
                            checked: scanDate.addingTimeInterval(350), files: [:])
    #expect(!valid([id: check, newer.version: newer], seconds: 400))
}