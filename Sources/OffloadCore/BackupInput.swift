import Foundation
import CryptoKit
import Darwin

// A path in a manifest is never used as authority to read a local source.
public struct BackupGrant: Codable, Sendable {
    public let path: String
    public let identity: String
    let bookmark: Data
    let scoped: Bool

    static func identity(_ url: URL) throws -> String {
        guard let info = try RestoreFolder.info(url), RestoreFolder.isLocal(url, info),
              let volume = try url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString else {
            throw ArchiveFailure.reason("Cannot identify this local volume. Reconnect it or select another source.")
        }
        return "\(volume):\(info.st_ino):\(info.st_birthtimespec.tv_sec):\(info.st_birthtimespec.tv_nsec)"
    }

    init(_ url: URL) throws {
        path = url.path
        identity = try Self.identity(url)
        let data = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                         includingResourceValuesForKeys: nil, relativeTo: nil)
        scoped = data != nil
        bookmark = try data ?? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func resolve() throws -> URL {
        var stale = false
        var options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
        if scoped { options.insert(.withSecurityScope) }
        let url = try URL(resolvingBookmarkData: bookmark, options: options, relativeTo: nil, bookmarkDataIsStale: &stale)
        try require(!stale && Scanner.pathIdentity(url) == Scanner.pathIdentity(URL(fileURLWithPath: path)), "Source moved or access expired. Select it again.")
        try require(try Self.identity(url) == identity, "Source replaced. Select it again.")
        return url
    }

    func start(_ url: URL) throws -> Bool {
        let access = url.startAccessingSecurityScopedResource()
        do {
            try require(access || !scoped, "Source access expired. Select it again.")
            try require(try Self.identity(url) == identity, "Source replaced. Select it again.")
            return access
        } catch {
            if access { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }
}

public struct BackupInput: Codable, Sendable, Identifiable {
    public let grant: BackupGrant
    public var id: String { grant.path }
    public let bytes: Int64
    public let files: Int
    public let folder: Bool
    public let fingerprint: Data
    public let project: ProjectSource?
    // Local journal only. A Drive manifest is never authority for a write on this Mac.
    let originalParentIdentity: String?
    public let mediaFolders: [String]?
    public let mediaCategory: String?
    let mediaModified: Date?

    static func fingerprint(_ members: [Member]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let inventory = members.map { member in
            var local = member
            local.remote = nil
            return local
        }
        return Data(SHA256.hash(data: try encoder.encode(inventory)))
    }

    init(grant: BackupGrant, members: [Member], project: ProjectSource? = nil,
         mediaFolders: [String]? = nil, mediaCategory: String? = nil) throws {
        self.grant = grant
        self.project = project
        originalParentIdentity = try? BackupGrant.identity(URL(fileURLWithPath: grant.path).deletingLastPathComponent())
        self.mediaFolders = mediaFolders
        self.mediaCategory = mediaCategory
        mediaModified = mediaFolders == nil ? nil : members.first?.modified
        fingerprint = try Self.fingerprint(members)
        folder = members.first?.digest == nil
        files = members.count { $0.digest != nil }
        bytes = try BackupBatch.sum(members.map(\.size))
    }

    func validate(_ members: [Member]) throws {
        try require(try Self.fingerprint(members) == fingerprint, "Source changed. Review a new backup instead.")
    }
}

public struct BackupBatch: Sendable {
    public let account: String
    public let label: String
    public let available: Int64?
    public let items: [BackupInput]
    public let skipped: [String]
    public let bytes: Int64

    /// A skipped item must be visible before confirmation, not silently lost on enqueue.
    public func queueable(jobs: [Transfer], rules: [BackupSchedule], automatic: Bool) throws -> Self {
        var occupied = Set(jobs.compactMap { job in
            job.account == account && (job.state.active || job.state == .queued) ? job.input?.grant.identity : nil
        })
        if automatic { occupied.formUnion(rules.map(\.grant.identity)) }
        var accepted = [BackupInput](), excluded = skipped
        for item in items {
            if automatic, let source = item.project, !source.unresolved.isEmpty {
                excluded.append(item.id + ": missing required files: " + source.unresolved.joined(separator: ", "))
            } else if !occupied.insert(item.grant.identity).inserted {
                excluded.append(item.id + ": already queued, selected or enrolled")
            } else { accepted.append(item) }
        }
        return try Self(account: account, label: label, available: available, items: accepted, skipped: excluded,
                        bytes: Self.sum(accepted.map(\.bytes)))
    }

    static func sum(_ values: [Int64]) throws -> Int64 {
        try values.reduce(0) { total, value in
            let (next, overflow) = total.addingReportingOverflow(value)
            try require(!overflow && value >= 0, "Selection exceeds the supported size.")
            return next
        }
    }

    static func roots(_ urls: [URL]) -> [URL] {
        var result = [URL]()
        for url in urls.sorted(by: { $0.pathComponents.count < $1.pathComponents.count }) {
            if !result.contains(where: { url.pathComponents.starts(with: $0.pathComponents) }) { result.append(url) }
        }
        return result
    }
}

extension ArchiveEngine {
    func review(_ urls: [URL], account: DriveAccount, protected: URL, project: ProjectArchiveReview? = nil,
                projects: [ProjectArchiveReview] = [], media: MediaReview? = nil) throws -> BackupBatch {
        var items = [BackupInput](), skipped = [String]()
        let requests = Dictionary(grouping: projects, by: { $0.folder.path })
        try require([project != nil, !projects.isEmpty, media != nil].count(where: { $0 }) <= 1, "Mixed review types.")
        if !projects.isEmpty {
            try require(requests.count == projects.count && urls.count == projects.count && Set(requests.keys) == Set(urls.map(\.path)), "Review every project separately.")
        }
        if let media {
            try require(urls.count == media.entries.count && Set(media.entries.keys) == Set(urls.map(\.path)), "Review each media file once.")
        }
        // Project roots are separate approvals, even when one project contains another.
        let roots = projects.isEmpty && media == nil ? BackupBatch.roots(urls) : urls
        for url in roots {
            try Task.checkCancellation()
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                try BackupPolicy.check(url, protected: protected, automatic: false)
                let grant = try BackupGrant(url)
                if let project {
                    let source = try project.inspect(urls, account: account.key, inspection: inspection)
                    items.append(try BackupInput(grant: grant, members: source.members, project: source))
                } else if let request = requests[url.path]?.first {
                    let source = try request.inspect([url], account: account.key, inspection: inspection)
                    items.append(try BackupInput(grant: grant, members: source.members, project: source))
                } else if let media {
                    let (entry, folders) = try media.validate(url)
                    let members = try inventory(url)
                    try require(members.count == 1 && members.first?.digest != nil, "Select a local media file.")
                    _ = try media.validate(url)
                    items.append(try BackupInput(grant: grant, members: members, mediaFolders: folders, mediaCategory: entry.category))
                } else {
                    items.append(try BackupInput(grant: grant, members: inventory(url)))
                }
            } catch is CancellationError { throw CancellationError() }
            catch { skipped.append("\(url.path): \(error.localizedDescription)") }
        }
        return try BackupBatch(account: account.key, label: account.label, available: account.available,
                               items: items, skipped: skipped, bytes: BackupBatch.sum(items.map(\.bytes)))
    }

    func reusable(_ manifest: RecoveryManifest, inventory: [Member], catalog: RecoveryCatalog) async throws -> Bool {
        try manifest.validate()
        guard try BackupInput.fingerprint(manifest.members) == BackupInput.fingerprint(inventory) else { return false }
        do { try await catalog.verifyRemote(manifest, using: self); return true }
        catch let error as URLError where error.code == .fileDoesNotExist { return false }
    }
}
