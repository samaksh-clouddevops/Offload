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

    init(grant: BackupGrant, members: [Member], project: ProjectSource? = nil) throws {
        self.grant = grant
        self.project = project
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
    func review(_ urls: [URL], account: DriveAccount, protected: URL, project: ProjectArchiveReview? = nil) throws -> BackupBatch {
        var items = [BackupInput](), skipped = [String]()
        for url in BackupBatch.roots(urls) {
            try Task.checkCancellation()
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                try BackupPolicy.check(url, protected: protected, automatic: false)
                let grant = try BackupGrant(url)
                if let project {
                    let source = try project.inspect(urls, account: account.key, inspection: inspection)
                    items.append(try BackupInput(grant: grant, members: source.members, project: source))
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
