import Foundation

/// A read-only snapshot projection. Membership is never an upload selection or folder grant.
public struct StorageRecommendation: Identifiable, Equatable, Sendable {
    public enum Reason: String, Sendable {
        case olderMedia, largeArchive, project, recentProject, pinned, incomplete, conflicting
    }

    public let id: String
    public let folder: String
    public let isProject: Bool
    public let members: Set<String>
    public let logicalBytes: Int64
    public let reason: Reason
    public let decision: StorageDecision
    public struct Evidence: Codable, Equatable, Sendable {
        let identity: String
        let size: Int64
        let modified: Date?
        let fileStatus: String?
        let verification: Verification?

        struct Verification: Codable, Equatable, Sendable {
            let version: UUID
            let checked: Date
            let remoteVerified: Date?
            let status: String

            init(_ check: BackupCheck, at now: Date) {
                version = check.version; checked = check.checked; remoteVerified = check.remoteVerified
                status = check.status(at: now).rawValue
            }
        }
    }
    public let evidence: [String: Evidence]
}

/// Per-file approval envelope. The owning transfer carries the account, reviewed grant,
/// exact inventory fingerprint, destination version and outcome in the same atomic write.
public struct GuidedApproval: Codable, Sendable {
    public let plan: UUID
    public let scope: String
    public let scan: Date
    public let approved: Date
    public let source: String
    // Journals created before editable destinations always used the managed root.
    private let managedLocation: BackupLocation?
    public var location: BackupLocation { managedLocation ?? .standard }
    private let pinDigest: Data
    public let group: String
    public let rule: String
    public let evidence: StorageRecommendation.Evidence
    public let policy: Int

    public init?(plan: UUID, scope: String, scan: Date, approved: Date,
                 group: StorageRecommendation, path: String, pinDigest: Data, location: BackupLocation = .standard) {
        guard group.members.contains(path), let proof = group.evidence[path],
              scope.hasPrefix("/"), path.hasPrefix(scope == "/" ? "/" : scope + "/") else { return nil }
        self.plan = plan; self.scope = scope; self.scan = scan; self.approved = approved
        source = path; self.pinDigest = pinDigest; managedLocation = location
        self.group = group.id; rule = group.reason.rawValue; evidence = proof; policy = 1
    }

    /// Queued jobs can outlive a check, or resume after the in-memory checks were lost.
    /// The transfer separately validates its account, source grant and inventory fingerprint.
    public func isCurrent(path: String, pinDigest: Data, checks: [UUID: BackupCheck], at now: Date) -> Bool {
        guard policy == 1, source == path, self.pinDigest == pinDigest, now >= approved else { return false }
        let latest = checks.values.lazy.filter { $0.covers(path: path) }.max { $1.supersedes($0, at: now) }
        return evidence.verification == latest.map { StorageRecommendation.Evidence.Verification($0, at: now) }
    }
}

public struct GuidedStorage: Sendable {
    public let groups: [StorageRecommendation]
    public let categories: [String: Int64]
    public let refreshAt: Date?
    public let verifiedBytes: Int64?
    public let indexedBytes: Int64

    public init(snapshot: Snapshot, checks: [UUID: BackupCheck], pins: Set<UUID>,
                historyAvailable: Bool, now: Date) throws {
        try Task.checkCancellation()
        let index = try BackupCheckIndex(checks: checks, now: now)
        let pinned = try BackupCheckIndex(checks: checks.filter { pins.contains($0.key) }, now: now)
        let incomplete = !historyAvailable || snapshot.skipped > 0 || pins.contains { checks[$0]?.path == nil }
        let cutoff = snapshot.date.addingTimeInterval(-90 * 86_400)
        var expiry: Date?
        for check in checks.values {
            let status = check.status(at: now)
            guard status == .backed || status == .changed || status == .conflict else { continue }
            let end = min(check.remoteVerified ?? check.checked, check.checked).addingTimeInterval(BackupCheck.lifetime)
            expiry = min(expiry ?? end, end)
        }

        struct Collection {
            let folder: String
            let project: Bool
            let archive: Bool
            var members = Set<String>()
            var evidence = [String: StorageRecommendation.Evidence]()
            var bytes: Int64 = 0
            var recent = false
            var pinned = false
            var conflict = false
            var verified = 0
            var latest: Date?
        }
        var collections = [String: Collection]()
        var totals = [String: Int64]()
        var seen = Set<String>()
        var verified: Int64 = 0
        var observed = false
        for entry in snapshot.entries {
            try Task.checkCancellation()
            let path = entry.id
            guard seen.insert(path).inserted else { continue }
            totals[entry.category] = try BackupBatch.sum([totals[entry.category] ?? 0, entry.size])
            let check = index.latest(for: entry)
            let status = check?.status(for: entry, at: now)
            if status == .backed { verified = try BackupBatch.sum([verified, entry.size]) }
            if let status, status != .unknown { observed = true }
            let old = entry.modified.map { $0 < cutoff } ?? false
            let project = entry.project != nil
            let archive = !project && ["Documents", "Archives"].contains(entry.category) && entry.size >= 100 * 1_024 * 1_024
            guard project || (old && (archive || ["Audio", "Images", "Video"].contains(entry.category))) else { continue }
            if !project && status == .backed { continue }

            let folder = entry.project ?? entry.url.deletingLastPathComponent().path
            let key = (project ? "project:" : archive ? "archive:" : "media:") + folder
            // Mutate through the dictionary subscript so a large group's set isn't copied per file.
            collections[key, default: Collection(folder: folder, project: project, archive: archive)].members.insert(path)
            if status == .backed { collections[key]?.verified += 1 }
            if let date = entry.modified, date > (collections[key]?.latest ?? .distantPast) { collections[key]?.latest = date }
            collections[key]?.evidence[path] = StorageRecommendation.Evidence(
                identity: entry.identity, size: entry.size, modified: entry.modified, fileStatus: status?.rawValue,
                verification: check.map { StorageRecommendation.Evidence.Verification($0, at: now) })
            let total = try BackupBatch.sum([collections[key]?.bytes ?? 0, entry.size])
            collections[key]?.bytes = total
            if !old { collections[key]?.recent = true }
            if pinned.latest(for: entry) != nil { collections[key]?.pinned = true }
            if status == .conflict || status == .changed { collections[key]?.conflict = true }
        }

        var result = [StorageRecommendation]()
        for (id, group) in collections {
            try Task.checkCancellation()
            let reason: StorageRecommendation.Reason
            if group.pinned { reason = .pinned }
            else if group.conflict { reason = .conflicting }
            else if group.project { reason = group.recent ? .recentProject : .project }
            else { reason = incomplete ? .incomplete : group.archive ? .largeArchive : .olderMedia }
            let decision = StorageDecision(reason: reason, incomplete: incomplete, verified: group.verified,
                                           total: group.members.count, latest: group.latest)
            result.append(StorageRecommendation(id: id, folder: group.folder, isProject: group.project,
                members: group.members, logicalBytes: group.bytes, reason: reason, decision: decision, evidence: group.evidence))
        }
        groups = result.sorted {
            if $0.decision.priority != $1.decision.priority { return $0.decision.priority > $1.decision.priority }
            if $0.logicalBytes != $1.logicalBytes { return $0.logicalBytes > $1.logicalBytes }
            return $0.id < $1.id
        }
        categories = totals
        indexedBytes = try BackupBatch.sum(Array(totals.values))
        verifiedBytes = historyAvailable && observed && indexedBytes > 0 && !pins.contains(where: { checks[$0]?.path == nil }) ? verified : nil
        refreshAt = expiry
    }
}