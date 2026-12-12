import Foundation
import Testing
@testable import OffloadCore

@Test func scanCoverageEmptyAndExcludedRootsAreDistinct() throws {
    var empty = ScanCoverage.Attempt()
    let emptyResult = empty.finish(.finished)
    let readable = try #require(emptyResult)
    #expect(readable.status == .withinPolicy)
    #expect(readable.indexedFiles == 0 && readable.skippedLocations == 0)
    #expect(readable.reasons == [:])

    var excluded = ScanCoverage.Attempt()
    for reason: ScanCoverage.Reason in [.policyExclusion, .symbolicLink, .providerPlaceholder, .policyExclusion] {
        try excluded.record(.skipped(reason))
    }
    let excludedResult = excluded.finish(.finished)
    let report = try #require(excludedResult)
    #expect(report.status == .withinPolicy)
    #expect(report.indexedFiles == 0 && report.indexedBytes == 0)
    #expect(report.skippedLocations == 4)
    #expect(report.reasons == [.policyExclusion: 2, .symbolicLink: 1, .providerPlaceholder: 1])
}

@Test func scanCoverageCountsOnlyIndexedBytesAndReportedGaps() throws {
    var attempt = ScanCoverage.Attempt()
    for bytes: Int64 in [100, 300, 600, 0] { try attempt.record(.indexed(bytes: bytes)) }
    try attempt.record(.skipped(.accessDenied))
    let result = attempt.finish(.finished)
    let report = try #require(result)
    #expect(report.status == .accessGaps)
    #expect(report.indexedFiles == 4 && report.indexedBytes == 1_000)
    #expect(report.skippedLocations == 1 && report.reasons == [.accessDenied: 1])

    var unreadable = ScanCoverage.Attempt()
    try unreadable.record(.skipped(.unreadableMetadata))
    #expect(unreadable.finish(.finished)?.status == .accessGaps)
}

@Test func scanCoverageFailedRootAndCancelledTraversalNeverPublish() throws {
    var deniedRoot = ScanCoverage.Attempt()
    #expect(deniedRoot.finish(.failed) == nil)
    #expect(deniedRoot.finish(.finished) == nil)

    var cancelled = ScanCoverage.Attempt()
    try cancelled.record(.indexed(bytes: 12))
    #expect(cancelled.finish(.cancelled) == nil)
    #expect(throws: ScanCoverage.Problem.closedAttempt) { try cancelled.record(.skipped(.accessDenied)) }
    #expect(cancelled.finish(.finished) == nil)
}

@Test func scanCoverageLegacyTotalsNeverImplyFullCoverage() throws {
    let file = Entry(url: URL(fileURLWithPath: "/Mix/A.wav", isDirectory: false), size: 500, allocated: 4096,
                     modified: nil, created: nil, accessed: nil, category: "Audio", type: "", project: nil, identity: "a")
    for count in [0, 3] {
        let report = try ScanCoverage(legacy: Snapshot(entries: [file], skipped: count, date: .distantPast))
        #expect(report.status == .unknown && report.reasons == nil)
        #expect(report.skippedLocations == count)
        #expect(report.indexedFiles == 1 && report.indexedBytes == 500)
    }
}

@Test func scanCoverageInvalidSizesFailClosed() throws {
    var oversized = ScanCoverage.Attempt()
    try oversized.record(.indexed(bytes: .max))
    #expect(throws: ScanCoverage.Problem.byteOverflow) { try oversized.record(.indexed(bytes: 1)) }
    #expect(oversized.finish(.finished) == nil)

    var invalid = ScanCoverage.Attempt()
    #expect(throws: ScanCoverage.Problem.invalidSize) { try invalid.record(.indexed(bytes: -1)) }
    #expect(invalid.finish(.finished) == nil)
}