/// Aggregate observations only. A skipped directory counts once, not once per descendant.
public struct ScanCoverage: Equatable, Sendable, Codable {
    public enum Status: Sendable {
        case withinPolicy, accessGaps, unknown
    }

    public enum Reason: String, Hashable, Sendable, Codable, CaseIterable {
        case policyExclusion, symbolicLink, providerPlaceholder, accessDenied, unreadableMetadata
    }

    public enum Outcome: Sendable {
        case indexed(bytes: Int64)
        case skipped(Reason)
    }

    public enum Completion: Sendable {
        case finished, cancelled, failed
    }

    public enum Problem: Error {
        case invalidSize, byteOverflow, invalidCount, closedAttempt
    }

    public private(set) var indexedFiles = 0
    public private(set) var indexedBytes: Int64 = 0
    public private(set) var skippedLocations = 0
    /// Legacy snapshots only recorded a total. An absent breakdown is not zero skips.
    public private(set) var reasons: [Reason: Int]?

    public var status: Status {
        guard let reasons else { return .unknown }
        return reasons[.accessDenied] != nil || reasons[.unreadableMetadata] != nil
            ? .accessGaps : .withinPolicy
    }

    private init() { reasons = [:] }

    public init(legacy snapshot: Snapshot) throws {
        guard snapshot.skipped >= 0 else { throw Problem.invalidCount }
        skippedLocations = snapshot.skipped
        for entry in snapshot.entries { try index(entry.size) }
    }

    private mutating func index(_ bytes: Int64) throws {
        guard bytes >= 0 else { throw Problem.invalidSize }
        let (total, overflow) = indexedBytes.addingReportingOverflow(bytes)
        guard !overflow else { throw Problem.byteOverflow }
        indexedBytes = total
        indexedFiles += 1
    }

    /// One attempt per traversal. Only a successful finish publishes a result.
    public struct Attempt: Sendable {
        private var coverage = ScanCoverage()
        private var closed = false

        public init() {}

        public mutating func record(_ outcome: Outcome) throws {
            guard !closed else { throw Problem.closedAttempt }
            switch outcome {
            case .indexed(let bytes):
                do { try coverage.index(bytes) }
                catch { closed = true; throw error }
            case .skipped(let reason):
                coverage.skippedLocations += 1
                coverage.reasons?[reason, default: 0] += 1
            }
        }

        public mutating func finish(_ completion: Completion) -> ScanCoverage? {
            guard !closed else { return nil }
            closed = true
            return completion == .finished ? coverage : nil
        }
    }
}