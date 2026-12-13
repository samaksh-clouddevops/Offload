import Foundation
import UniformTypeIdentifiers
import SQLite3
import CryptoKit
import Synchronization

public struct Entry: Codable, Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let size, allocated: Int64
    public let modified, created, accessed: Date?
    public let category, type: String
    public let project: String?
    public let identity: String
    public var advice: String {
        if project != nil { return "Project dependency · Keep local until external assets are reviewed." }
        if category == "Installers" { return "Needs review · Publisher and replacement availability are unverified." }
        if ["Video","Images","Audio"].contains(category), let modified, Date().timeIntervalSince(modified) > 90*86400 { return "Archive candidate · Media unchanged for over 90 days." }
        return "Keep local · No verified reason for cleanup."
    }
}

public struct Snapshot: Codable, Sendable {
    public let entries: [Entry]
    public let skipped: Int
    public let date: Date
    public internal(set) var history: ScanHistory? = nil
    public internal(set) var scan: ScanStamp? = nil
}

/// Optional so old snapshots remain readable without borrowing a new volume's identity.
public struct ScanStamp: Codable, Sendable {
    public let generation: UUID
    public let scope: String
    public let identity: String?
    public let policy: Int
    public let coverage: ScanCoverage

    struct Publication: Sendable { var started: UUID?; var committed: ScanStamp? }
    static let publications = Mutex([String: Publication]())

    public var current: Bool {
        policy == 1 && identity != nil && Self.publications.withLock { $0[scope]?.committed?.generation == generation }
    }

    public func validate(_ root: URL) throws {
        guard current, root.path == scope, Scanner.location(root) == identity else { throw Index.OutdatedScan() }
    }

    // A fresh project inventory is built for each scheduled run, even after a relaunch
    // with no in-memory scan. A newer scan may narrow, but never expand, enrollment.
    func validateEnrollment(for project: URL) throws {
        let latest = Self.publications.withLock { $0[scope]?.committed } ?? self
        let root = URL(fileURLWithPath: scope, isDirectory: true)
        guard policy == 1, latest.policy == policy, coverage.status == .withinPolicy,
              latest.coverage.status == .withinPolicy, let identity, latest.identity == identity,
              Scanner.location(root) == identity,
              Scanner.pathIdentity(root) == Scanner.pathIdentity(root.resolvingSymlinksInPath()),
              URL(fileURLWithPath: Scanner.pathIdentity(project)).pathComponents.starts(with:
                URL(fileURLWithPath: Scanner.pathIdentity(root)).pathComponents) else {
            throw ArchiveFailure.reason("The scanned folder changed or has access gaps. Reconnect it and rescan before automatic backup.")
        }
    }
}

public enum Scanner {
    static let excluded = Set(["Library","System","Applications","private","Network","Volumes","node_modules","Keychains","Mobile Documents","CloudStorage","Audio Music Apps"])
    /// Normalize macOS's equivalent /var and /private/var spellings without resolving other symlinks.
    public static func pathIdentity(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        if path == "/private/var" { return "/var" }
        if path.hasPrefix("/private/var/") { return String(path.dropFirst("/private".count)) }
        return path
    }
    static func safe(_ url: URL) -> Bool {
        func components(_ u: URL) -> [String] {
            var parts = u.pathComponents
            if parts.starts(with:["/","private","var"]) { parts.remove(at:1) }
            return parts
        }
        let temp = components(FileManager.default.temporaryDirectory)
        let parts = components(url).starts(with:temp) ? Array(components(url).dropFirst(temp.count)) : Array(url.pathComponents.dropFirst())
        return !parts.contains { $0.hasPrefix(".") || excluded.contains($0) || $0.lowercased().hasSuffix(".app") }
    }
    private static func scopedURL(_ enumerated: URL, root: URL) -> URL? {
        let path = enumerated.standardizedFileURL.pathComponents
        let prefix = root.standardizedFileURL.pathComponents
        guard prefix.count <= path.count else { return nil }
        let match = (0...(path.count - prefix.count)).first { start in
            Array(path[start..<(start + prefix.count)]) == prefix
        }
        guard let match else { return nil }
        return path.dropFirst(match + prefix.count).reduce(root) { partial, component in
            partial.appendingPathComponent(component)
        }.standardizedFileURL
    }
    static func location(_ root: URL) -> String? {
        // Re-read the path, not potentially cached values on a bookmarked URL.
        let current = URL(fileURLWithPath: root.path, isDirectory: true)
        var info = stat()
        guard lstat(current.path, &info) == 0, info.st_ino != 0,
              let volume = try? current.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString,
              !volume.isEmpty else { return nil }
        let birth = info.st_birthtimespec
        return "\(volume):\(info.st_ino):\(birth.tv_sec):\(birth.tv_nsec)"
    }

    public static func scan(_ root: URL, progress: @Sendable (Int) -> Void = {_ in}) throws -> Snapshot {
        guard safe(root), pathIdentity(root) == pathIdentity(root.resolvingSymlinksInPath()) else { throw CocoaError(.fileReadNoPermission) }
        let identity = location(root), generation = UUID(), started = Date()
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &directory), directory.boolValue,
              FileManager.default.isReadableFile(atPath: root.path) else { throw CocoaError(.fileReadNoPermission) }
        ScanStamp.publications.withLock { $0[root.path, default: .init()].started = generation }
        let keys: Set<URLResourceKey> = [.isDirectoryKey,.isPackageKey,.isSymbolicLinkKey,.isRegularFileKey,.fileSizeKey,.totalFileAllocatedSizeKey,.contentModificationDateKey,.creationDateKey,.contentAccessDateKey,.contentTypeKey,.isUbiquitousItemKey]
        var entries = [Entry](), attempt = ScanCoverage.Attempt(), projects = Set<String>()
        let errors = Mutex((rootFailed: false, denied: 0, unreadable: 0))
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles], errorHandler: { url, error in
            errors.withLock { state in
                if url.path == root.path { state.rootFailed = true; return false }
                if (error as? CocoaError)?.code == .fileReadNoPermission { state.denied += 1 }
                else { state.unreadable += 1 }
                return !Task.isCancelled
            }
        }) else { throw CocoaError(.fileReadNoPermission) }
        for case let url as URL in walk {
            try Task.checkCancellation()
            let blocked = root.path == "/" && ["dev","usr","bin","sbin","opt","cores","etc","var","tmp","home","net"].contains(url.pathComponents.dropFirst().first ?? "")
            guard !blocked, let scoped = scopedURL(url, root: root), safe(scoped) else {
                walk.skipDescendants(); try attempt.record(.skipped(.policyExclusion)); continue
            }
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                let reason: ScanCoverage.Reason = errno == EACCES || errno == EPERM ? .accessDenied : .unreadableMetadata
                walk.skipDescendants(); try attempt.record(.skipped(reason)); continue
            }
            if info.st_mode & S_IFMT == S_IFLNK { walk.skipDescendants(); try attempt.record(.skipped(.symbolicLink)); continue }
            guard let v = try? url.resourceValues(forKeys: keys) else { walk.skipDescendants(); try attempt.record(.skipped(.unreadableMetadata)); continue }
            if v.isSymbolicLink == true { walk.skipDescendants(); try attempt.record(.skipped(.symbolicLink)); continue }
            let ext = url.pathExtension.lowercased()
            if v.isUbiquitousItem == true || info.st_flags & UInt32(SF_DATALESS) != 0 || ext == "icloud" {
                walk.skipDescendants(); try attempt.record(.skipped(.providerPlaceholder)); continue
            }
            if v.isDirectory == true {
                if ext == "logicx" { projects.insert(scoped.path) }
                else if v.isPackage == true { walk.skipDescendants(); try attempt.record(.skipped(.policyExclusion)) }
                continue
            }
            guard v.isRegularFile == true, !["sqlite","db","sqlite-wal","sqlite-shm"].contains(ext) else { try attempt.record(.skipped(.policyExclusion)); continue }
            guard let size = v.fileSize else { try attempt.record(.skipped(.unreadableMetadata)); continue }
            try attempt.record(.indexed(bytes: Int64(size)))
            let daw = ["flp","als","logicx"].contains(ext)
            if daw { projects.insert(scoped.deletingLastPathComponent().path) }
            let t = v.contentType
            let cat = daw ? "DAW sessions" : ["pkg","dmg"].contains(ext) ? "Installers" : t?.conforms(to: .image) == true ? "Images" : t?.conforms(to: .movie) == true ? "Video" : t?.conforms(to: .audio) == true ? "Audio" : t?.conforms(to: .archive) == true ? "Archives" : t?.conforms(to: .text) == true || ext == "pdf" ? "Documents" : "Other"
            entries.append(Entry(url:scoped,size:Int64(size),allocated:Int64(v.totalFileAllocatedSize ?? 0),modified:v.contentModificationDate,created:v.creationDate,accessed:v.contentAccessDate,category:cat,type:t?.identifier ?? "",project:nil,identity:"\(info.st_dev)-\(info.st_ino)"))
            if entries.count.isMultiple(of: 256) { progress(entries.count) }
        }
        try Task.checkCancellation()
        let failures = errors.withLock { $0 }
        guard !failures.rootFailed else { throw CocoaError(.fileReadNoPermission) }
        for _ in 0..<failures.denied { try attempt.record(.skipped(.accessDenied)) }
        for _ in 0..<failures.unreadable { try attempt.record(.skipped(.unreadableMetadata)) }
        guard let coverage = attempt.finish(.finished) else { throw CocoaError(.fileReadUnknown) }
        let grouped = try entries.map { e in
            try Task.checkCancellation()
            var parent = e.url.deletingLastPathComponent()
            while parent.path != "/" {
                if projects.contains(parent.path) { return Entry(url:e.url,size:e.size,allocated:e.allocated,modified:e.modified,created:e.created,accessed:e.accessed,category:e.category,type:e.type,project:parent.path,identity:e.identity) }
                if parent.path == root.path { break }
                parent.deleteLastPathComponent()
            }
            return e
        }
        guard started.timeIntervalSince1970 > UserDefaults.standard.double(forKey: "projectScanInvalidation") else {
            throw Index.OutdatedScan()
        }
        var result = Snapshot(entries:grouped, skipped:coverage.skippedLocations,date:Date())
        result.scan = ScanStamp(generation: generation, scope: root.path, identity: identity, policy: 1, coverage: coverage)
        if let identity {
            guard identity == location(root) else { throw CocoaError(.fileReadUnknown) }
            result.history = try ScanHistory(location: identity, snapshot: result)
        }
        try Task.checkCancellation()
        return result
    }
}

public actor Index {
    let path: String
    public init(path: String) { self.path = path }
    func connection() throws -> OpaquePointer {
        var db: OpaquePointer?
        guard sqlite3_open(path,&db) == SQLITE_OK, let db else { sqlite3_close(db); throw CocoaError(.fileWriteUnknown) }
        guard sqlite3_exec(db,"CREATE TABLE IF NOT EXISTS snapshots(root TEXT PRIMARY KEY,payload BLOB NOT NULL)",nil,nil,nil) == SQLITE_OK else { sqlite3_close(db); throw CocoaError(.fileWriteUnknown) }
        return db
    }
    private struct Header: Decodable {
        let date: Date
        let history: ScanHistory?
    }

    struct OutdatedScan: LocalizedError {
        var errorDescription: String? { "A newer scan was saved in another window. Rescan to update this window." }
    }

    @discardableResult public func save(_ snapshot: Snapshot, root: URL) throws -> Snapshot {
        try Task.checkCancellation()
        let db = try connection(); defer { sqlite3_close(db) }
        // Serialize the history update across windows, even with separate Index actors.
        sqlite3_busy_timeout(db, 3000)
        guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        var committed = false
        defer { if !committed { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) } }
        var updated = snapshot
        if let previous = try read(Header.self, from: db, root: root) {
            guard previous.date <= snapshot.date else { throw OutdatedScan() }
            updated.history?.prepend(previous.history)
        }
        try Task.checkCancellation()
        let data = try JSONEncoder().encode(updated)
        try Task.checkCancellation()
        var s: OpaquePointer?
        defer { sqlite3_finalize(s) }
        guard sqlite3_prepare_v2(db,"INSERT OR REPLACE INTO snapshots VALUES(?,?)",-1,&s,nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        let copy = unsafeBitCast(-1,to:sqlite3_destructor_type.self)
        guard sqlite3_bind_text(s,1,root.path,-1,copy) == SQLITE_OK, data.withUnsafeBytes({sqlite3_bind_blob64(s,2,$0.baseAddress,UInt64($0.count),copy)}) == SQLITE_OK, sqlite3_step(s) == SQLITE_DONE else { throw CocoaError(.fileWriteUnknown) }
        try Task.checkCancellation()
        if let scan = updated.scan {
            guard root.path == scan.scope, Scanner.location(root) == scan.identity else { throw OutdatedScan() }
        }
        try ScanStamp.publications.withLock { registry in
            try Task.checkCancellation()
            if let scan = updated.scan, registry[root.path]?.started != scan.generation { throw OutdatedScan() }
            guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
            registry[root.path, default: .init()].committed = updated.scan
        }
        committed = true
        return updated
    }
    public func load(_ root: URL) throws -> Snapshot? {
        let db = try connection(); defer { sqlite3_close(db) }
        let saved = try read(Snapshot.self, from: db, root: root)
        if let saved, saved.date.timeIntervalSince1970 <= UserDefaults.standard.double(forKey: "projectScanInvalidation") { return nil }
        if let identity = saved?.history?.location {
            let access = root.startAccessingSecurityScopedResource()
            defer { if access { root.stopAccessingSecurityScopedResource() } }
            guard Scanner.location(root) == identity else { throw CocoaError(.fileReadNoSuchFile) }
        }
        if let scan = saved?.scan, scan.scope == root.path, scan.identity == saved?.history?.location {
            ScanStamp.publications.withLock { registry in
                if registry[root.path]?.committed == nil { registry[root.path, default: .init()].committed = scan }
            }
        }
        return saved
    }

    private func read<T: Decodable>(_ type: T.Type, from db: OpaquePointer, root: URL) throws -> T? {
        var s: OpaquePointer?
        defer { sqlite3_finalize(s) }
        guard sqlite3_prepare_v2(db,"SELECT payload FROM snapshots WHERE root=?",-1,&s,nil) == SQLITE_OK, sqlite3_bind_text(s,1,root.path,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self)) == SQLITE_OK else { throw CocoaError(.fileReadCorruptFile) }
        let result = sqlite3_step(s)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW, let bytes = sqlite3_column_blob(s,0) else { throw CocoaError(.fileReadCorruptFile) }
        return try JSONDecoder().decode(type,from:Data(bytes:bytes,count:Int(sqlite3_column_bytes(s,0))))
    }
}

public enum DuplicateDetector {
    public enum Evidence: Equatable, Sendable {
        case match(String), sharedIdentity, different, unchecked
    }

    public static func compare(_ members: [Entry]) throws -> [String: Evidence] {
        var result = [String: Evidence](), hashes = [SHA256.Digest: [Entry]]()
        for member in members {
            try Task.checkCancellation()
            result[member.id] = .unchecked
            do {
                if let value = try digest(member) { hashes[value, default: []].append(member) }
            } catch is CancellationError { throw CancellationError() }
            catch { continue }
        }
        for group in hashes.values {
            var seen = Set<String>()
            let independent = Set(group.map(\.identity)).count
            for file in group {
                if !seen.insert(file.identity).inserted { result[file.id] = .sharedIdentity }
                else if independent > 1, let other = group.first(where: { $0.identity != file.identity }) {
                    result[file.id] = .match(other.id)
                } else if hashes.count > 1 { result[file.id] = .different }
            }
        }
        return result
    }

    public static func groups(_ files: [Entry], includeLinks: Bool = false) throws -> [[Entry]] {
        try report(files, scan: nil, includeLinks: includeLinks).groups.map(\.members)
    }

    public static func review(_ snapshot: Snapshot, under root: URL) throws -> DuplicateReport {
        guard let scan = snapshot.scan else { throw Index.OutdatedScan() }
        try scan.validate(root)
        let result = try report(snapshot.entries, scan: scan, includeLinks: true)
        try scan.validate(root)
        return result
    }

    private static func report(_ files: [Entry], scan: ScanStamp?, includeLinks: Bool) throws -> DuplicateReport {
        try DuplicateReport(files, scan: scan, includeLinks: includeLinks,
                            digest: { try digest($0).map { Data($0) } },
                            fingerprint: { Data(SHA256.hash(data: $0)).base64EncodedString() })
    }
    private static func digest(_ file: Entry) throws -> SHA256.Digest? {
        let url = URL(fileURLWithPath: file.id, isDirectory: false)
        guard Scanner.pathIdentity(url.resolvingSymlinksInPath()) == Scanner.pathIdentity(url), let info = try RestoreFolder.info(url),
              RestoreFolder.isLocal(url, info), let modified = file.modified,
              try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == modified else { return nil }
        let fd = open(file.url.path,O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? handle.close() }
        var before = stat(), after = stat()
        guard fstat(fd,&before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_size == file.size, "\(before.st_dev)-\(before.st_ino)" == file.identity else { return nil }
        var hash = SHA256()
        while let data = try handle.read(upToCount:1024*1024), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data:data)
        }
        guard fstat(fd,&after) == 0, before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec,
              let current = try RestoreFolder.info(url), current.st_dev == after.st_dev, current.st_ino == after.st_ino,
              current.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, current.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { return nil }
        return hash.finalize()
    }
}
