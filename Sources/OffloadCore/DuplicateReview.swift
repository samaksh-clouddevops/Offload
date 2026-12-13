import Foundation

public struct DuplicateReport: Sendable {
    public struct Group: Identifiable, Sendable {
        public let members: [Entry]
        public let independent: Int
        public let reviewKey: String?
        public var id: String { members[0].id }
    }

    public let groups: [Group]
    public let unverified: [Entry]

    /// Bind a decision to the disk, root, exact content and every path, including hard links.
    /// A new scan generation and last access dates alone should not reopen an unchanged group.
    struct Evidence: Encodable {
        struct Member: Encodable {
            let path, identity: String
            let size: Int64
            let created, modified: Date?
            let project: String?
        }
        let scope, location: String
        let policy: Int
        let digest: Data
        let members: [Member]

        func encoded() throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return try encoder.encode(self)
        }
    }

    init(_ files: [Entry], scan: ScanStamp?, includeLinks: Bool = true,
         digest: (Entry) throws -> Data?, fingerprint: (Data) -> String) throws {
        try Task.checkCancellation()
        var candidates = [Int64: [Entry]]()
        for file in files {
            try Task.checkCancellation()
            candidates[file.size, default: []].append(file)
        }
        var matches = [Group](), skipped = [Entry]()
        for bucket in candidates.values where bucket.count > 1 {
            var hashes = [Data: [Entry]](), seen = Set<String>()
            let before = skipped.count
            for file in bucket where includeLinks || seen.insert(file.identity).inserted {
                try Task.checkCancellation()
                do {
                    guard let hash = try digest(file) else { skipped.append(file); continue }
                    hashes[hash, default: []].append(file)
                } catch is CancellationError { throw CancellationError() }
                catch { skipped.append(file) }
            }
            for (hash, files) in hashes where files.count > 1 {
                try Task.checkCancellation()
                let count = Set(files.map(\.identity)).count
                guard count > 1 else { continue }
                let members = files.sorted { $0.id < $1.id }
                var key: String?
                // An unreadable candidate of this size might be another copy.
                if includeLinks, before == skipped.count, let scan, let location = scan.identity,
                   scan.coverage.status == .withinPolicy {
                    let evidence = Evidence(scope: scan.scope, location: location, policy: scan.policy, digest: hash,
                        members: members.map { .init(path: $0.id, identity: $0.identity, size: $0.size,
                            created: $0.created, modified: $0.modified, project: $0.project) })
                    key = fingerprint(try evidence.encoded())
                }
                matches.append(Group(members: members, independent: count, reviewKey: key))
            }
        }
        groups = matches.sorted { a, b in
            let lhs = a.members[0].size, rhs = b.members[0].size
            return lhs == rhs ? a.id < b.id : lhs > rhs
        }
        unverified = skipped.sorted { $0.id < $1.id }
        try Task.checkCancellation()
    }
}

/// Local preferences only. No paths, account identifiers or content digests are stored directly.
public struct DuplicateReviewHistory: Codable, Sendable {
    public enum Decision: Codable, Equatable, Sendable { case reviewed, remind(Date) }
    private struct Record: Codable, Sendable {
        let decision: Decision
        let context: Data
    }
    private var records = [String: Record]()
    public init() {}

    public func decision(for group: DuplicateReport.Group, context: Data, now: Date) -> Decision? {
        guard let key = group.reviewKey, let record = records[key], record.context == context else { return nil }
        if case .remind(let date) = record.decision, date <= now { return nil }
        return record.decision
    }

    public mutating func set(_ decision: Decision?, for group: DuplicateReport.Group, context: Data, now: Date) {
        guard let key = group.reviewKey else { return }
        records = records.filter { _, record in
            if case .remind(let date) = record.decision { return date > now }
            return true
        }
        records[key] = decision.map { Record(decision: $0, context: context) }
    }
}