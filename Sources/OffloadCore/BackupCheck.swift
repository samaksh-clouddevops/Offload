import Foundation
import Darwin

public enum BackupStatus: String, Sendable {
    case local = "Local Only", backed = "Backed Up", cloud = "Cloud Only"
    case changed = "Changes Pending", conflict = "Conflict", unknown = "Unverified"
}

/// Only errors specific to a single version may be skipped by a batch check.
public struct BackupItemFailure: LocalizedError {
    public let errorDescription: String?
    init(_ error: any Error) { errorDescription = error.localizedDescription }
}

public struct BackupCheck: Sendable {
    public enum Local: Sendable { case identical, missing, changed, unavailable }
    public let version: UUID
    public let path: String?
    public let local: Local
    public let remoteVerified: Date?
    public let checked: Date
    let files: [String: CheckedFile]
    public static let lifetime: TimeInterval = 900

    public func retainingRemote(from prior: BackupCheck?) -> BackupCheck {
        guard let prior, prior.version == version, let date = prior.remoteVerified,
              checked >= date, checked.timeIntervalSince(date) < Self.lifetime else { return self }
        return BackupCheck(version: version, path: path, local: local, remoteVerified: date, checked: checked, files: files)
    }

    // Resolve overlapping paths by inspection time, not dictionary iteration order.
    // When two checks tie, prefer an inconclusive result over claiming coverage.
    public func supersedes(_ other: BackupCheck, at now: Date) -> Bool {
        if checked != other.checked { return checked > other.checked }
        let backed = status(at: now) == .backed
        if backed != (other.status(at: now) == .backed) { return !backed }
        return version.uuidString > other.version.uuidString
    }

    public func covers(_ entry: Entry) -> Bool {
        covers(path: entry.id)
    }

    func covers(path source: String) -> Bool {
        guard let path else { return false }
        return source == path || source.hasPrefix(path + "/")
    }

    public func status(for entry: Entry, at now: Date) -> BackupStatus {
        let status = status(at: now)
        guard status == .backed else { return status == .cloud ? .unknown : status }
        return files[entry.id]?.matches(entry) == true ? .backed : .unknown
    }

    /// Logical size only, never a promise of reclaimed space or permission to remove a file.
    public func reviewBytes(for entry: Entry, at now: Date) -> Int64? {
        guard entry.project == nil, path == entry.id, status(for: entry, at: now) == .backed,
              let file = files[entry.id], file.links == 1 else { return nil }
        return file.bytes
    }

    public func status(at now: Date = Date()) -> BackupStatus {
        guard now >= checked, now.timeIntervalSince(checked) < Self.lifetime else { return .unknown }
        if local == .changed {
            guard let remoteVerified else { return .conflict }
            return now >= remoteVerified && now.timeIntervalSince(remoteVerified) < Self.lifetime ? .changed : .unknown
        }
        guard let remoteVerified, now >= remoteVerified, now.timeIntervalSince(remoteVerified) < Self.lifetime else { return .unknown }
        switch local {
        case .identical: return .backed
        case .missing: return .cloud
        default: return .unknown
        }
    }
}

/// Resolve overlapping file and folder checks once per snapshot evaluation.
struct BackupCheckIndex {
    private var newest = [String: BackupCheck]()
    private let now: Date

    init(checks: [UUID: BackupCheck], now: Date) throws {
        self.now = now
        for check in checks.values {
            try Task.checkCancellation()
            guard let path = check.path else { continue }
            if let prior = newest[path], !check.supersedes(prior, at: now) { continue }
            newest[path] = check
        }
    }

    func latest(for entry: Entry) -> BackupCheck? {
        guard !newest.isEmpty else { return nil }
        var path = entry.id, latest: BackupCheck?
        while !path.isEmpty && path != "/" {
            if let candidate = newest[path], latest.map({ candidate.supersedes($0, at: now) }) ?? true {
                latest = candidate
            }
            let parent = (path as NSString).deletingLastPathComponent
            if parent == path { break }
            path = parent
        }
        return latest
    }
}

struct CheckedFile: Sendable {
    let identity: String
    let bytes: Int64
    let allocated: Int64
    let links: Int
    let modified: Date?

    func matches(_ entry: Entry) -> Bool {
        entry.identity == identity && entry.size == bytes && modified != nil && entry.modified == modified
    }
}

extension BackupInput {
    /// The archive has verified the remote copy and rehashed the local inventory. Do not
    /// carry that result over to an item replaced between verification and publication.
    public func completedMediaCheck(version: UUID, verified: Date) throws -> BackupCheck? {
        guard !folder, mediaFolders != nil, let mediaModified else { return nil }
        let url = try grant.resolve()
        let access = try grant.start(url)
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let fresh = URL(fileURLWithPath: id, isDirectory: false)
        guard let info = try RestoreFolder.info(fresh), info.st_mode & S_IFMT == S_IFREG,
              RestoreFolder.isLocal(fresh, info), info.st_size == bytes,
              try fresh.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == mediaModified,
              try BackupGrant.identity(fresh) == grant.identity else { return nil }
        let file = CheckedFile(identity: "\(info.st_dev)-\(info.st_ino)", bytes: bytes, allocated: 0,
                               links: Int(info.st_nlink), modified: mediaModified)
        return BackupCheck(version: version, path: id, local: .identical, remoteVerified: verified,
                           checked: Date(), files: [id: file])
    }
}

extension ProjectSource {
    /// The upload just rechecked these identities and verified the entire remote manifest.
    public func completedCheck(version: UUID, verified: Date) -> BackupCheck {
        var files = [String: CheckedFile]()
        for (member, identity) in zip(members, identities) where member.digest != nil {
            let path = root + "/" + member.path.joined(separator: "/")
            files[path] = CheckedFile(identity: "\(identity.device)-\(identity.inode)", bytes: member.size,
                                      allocated: 0, links: identity.links, modified: member.modified)
        }
        return BackupCheck(version: version, path: root, local: .identical, remoteVerified: verified,
                           checked: verified, files: files)
    }
}

extension RecoveryCatalog {
    func inspect(_ item: BackupSummary, grant: BackupGrant?, remote: Date?,
                 inspection: (InspectionProgress) -> Void = { _ in }) throws -> BackupCheck {
        let manifest = try manifest(for: item)
        let receipt = try project(item.id)
        let original = receipt?.state == .archived ? receipt?.source : nil
        var path = grant?.path
        var files = [String: CheckedFile]()
        func result(_ local: BackupCheck.Local) -> BackupCheck {
            BackupCheck(version: item.id, path: path, local: local, remoteVerified: remote,
                        checked: Date(), files: local == .identical ? files : [:])
        }
        do {
            let root: URL, scope: URL, active: Bool
            if original == nil, let destination = try RestoreDestination.saved(for: item, in: self), let name = destination.savedName {
                scope = destination.folder
                root = scope.appendingPathComponent(name, isDirectory: false)
                path = root.path
                active = try destination.start()
            } else if let grant {
                path = grant.path
                root = try grant.resolve(); scope = root; active = try grant.start(root)
            } else { return result(.unavailable) }
            defer { if active { scope.stopAccessingSecurityScopedResource() } }
            path = root.path
            guard let info = try RestoreFolder.info(root) else {
                return result(try RestoreFolder.info(root.deletingLastPathComponent()) == nil ? .unavailable : .missing)
            }
            guard RestoreFolder.isLocal(root, info) else { return result(.unavailable) }
            // Unlike a conflict preview, an inaccessible tree cannot be classified as changed.
            let inventory: [Member]
            if let original {
                let current = try ProjectSource(folder: root, required: original.required, inspection: inspection)
                guard current == original else { return result(.changed) }
                inventory = current.members
            } else {
                inventory = try ArchiveEngine.localInventory(root, inspection: inspection)
            }
            let expected = Dictionary(uniqueKeysWithValues: manifest.members.map { ($0.path, $0) })
            guard inventory.count == expected.count else { return result(.changed) }
            for member in inventory {
                guard let original = expected[member.path], original.size == member.size,
                      original.digest == member.digest else { return result(.changed) }
                guard member.digest != nil else { continue }
                let file = member.path.reduce(root) { $0.appendingPathComponent($1, isDirectory: false) }
                guard let st = try RestoreFolder.info(file), st.st_mode & S_IFMT == S_IFREG,
                      RestoreFolder.isLocal(file, st), st.st_size == member.size else { return result(.unavailable) }
                let values = try file.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .contentModificationDateKey])
                guard member.modified == values.contentModificationDate else { return result(.unavailable) }
                files[file.path] = CheckedFile(identity: "\(st.st_dev)-\(st.st_ino)", bytes: member.size,
                                               allocated: Int64(values.totalFileAllocatedSize ?? 0), links: Int(st.st_nlink),
                                               modified: member.modified)
            }
            return result(.identical)
        } catch is CancellationError { throw CancellationError() }
        catch { return result(.unavailable) }
    }
}