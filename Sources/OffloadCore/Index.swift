import Foundation
import UniformTypeIdentifiers
import SQLite3
import CryptoKit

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
}

public enum Scanner {
    static let excluded = Set(["Library","System","Applications","private","Network","Volumes","node_modules","Keychains","Mobile Documents","CloudStorage","Audio Music Apps"])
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
        guard safe(root), root.standardizedFileURL.path == root.resolvingSymlinksInPath().standardizedFileURL.path else { throw CocoaError(.fileReadNoPermission) }
        let identity = location(root)
        let keys: Set<URLResourceKey> = [.isDirectoryKey,.isPackageKey,.isSymbolicLinkKey,.isRegularFileKey,.fileSizeKey,.totalFileAllocatedSizeKey,.contentModificationDateKey,.creationDateKey,.contentAccessDateKey,.contentTypeKey,.isUbiquitousItemKey]
        var entries = [Entry](), skipped = 0, projects = Set<URL>()
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles], errorHandler: { _,_ in skipped += 1; return true }) else { throw CocoaError(.fileReadNoPermission) }
        for case let url as URL in walk {
            try Task.checkCancellation()
            if root.path == "/", let top = url.pathComponents.dropFirst().first, ["dev","usr","bin","sbin","opt","cores","etc","var","tmp","home","net"].contains(top) { walk.skipDescendants(); skipped += 1; continue }
            guard safe(url), let v = try? url.resourceValues(forKeys: keys), v.isSymbolicLink != true, v.isUbiquitousItem != true else { walk.skipDescendants(); skipped += 1; continue }
            let ext = url.pathExtension.lowercased()
            if v.isDirectory == true {
                if ext == "logicx" { projects.insert(url) }
                else if v.isPackage == true { walk.skipDescendants() }
                continue
            }
            guard v.isRegularFile == true, !["sqlite","db","sqlite-wal","sqlite-shm","icloud"].contains(ext) else { continue }
            let daw = ["flp","als","logicx"].contains(ext)
            if daw { projects.insert(url.deletingLastPathComponent()) }
            let t = v.contentType
            let cat = daw ? "DAW sessions" : ["pkg","dmg"].contains(ext) ? "Installers" : t?.conforms(to: .image) == true ? "Images" : t?.conforms(to: .movie) == true ? "Video" : t?.conforms(to: .audio) == true ? "Audio" : t?.conforms(to: .archive) == true ? "Archives" : t?.conforms(to: .text) == true || ext == "pdf" ? "Documents" : "Other"
            var info = stat()
            guard lstat(url.path, &info) == 0 else { skipped += 1; continue }
            entries.append(Entry(url:url,size:Int64(v.fileSize ?? 0),allocated:Int64(v.totalFileAllocatedSize ?? 0),modified:v.contentModificationDate,created:v.creationDate,accessed:v.contentAccessDate,category:cat,type:t?.identifier ?? "",project:nil,identity:"\(info.st_dev)-\(info.st_ino)"))
            if entries.count.isMultiple(of: 256) { progress(entries.count) }
        }
        try Task.checkCancellation()
        let grouped = entries.map { e in
            var parent = e.url.deletingLastPathComponent()
            while parent.path != "/" {
                if projects.contains(parent) { return Entry(url:e.url,size:e.size,allocated:e.allocated,modified:e.modified,created:e.created,accessed:e.accessed,category:e.category,type:e.type,project:parent.path,identity:e.identity) }
                if parent.path == root.path { break }
                parent.deleteLastPathComponent()
            }
            return e
        }
        var result = Snapshot(entries:grouped, skipped:skipped,date:Date())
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
        guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        committed = true
        return updated
    }
    public func load(_ root: URL) throws -> Snapshot? {
        let db = try connection(); defer { sqlite3_close(db) }
        let saved = try read(Snapshot.self, from: db, root: root)
        if let identity = saved?.history?.location {
            let access = root.startAccessingSecurityScopedResource()
            defer { if access { root.stopAccessingSecurityScopedResource() } }
            guard Scanner.location(root) == identity else { throw CocoaError(.fileReadNoSuchFile) }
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
    public static func groups(_ files: [Entry]) throws -> [[Entry]] {
        var matches = [[Entry]]()
        for bucket in Dictionary(grouping:files,by: \.size).values where bucket.count > 1 {
            var hashes = [SHA256.Digest:[Entry]]()
            var seen = Set<String>()
            for file in bucket where seen.insert(file.identity).inserted {
                try Task.checkCancellation()
                guard let digest = try digest(file) else { continue }
                hashes[digest,default:[]].append(file)
            }
            matches += hashes.values.filter { $0.count > 1 }
        }
        return matches.sorted { $0[0].size > $1[0].size }
    }
    private static func digest(_ file: Entry) throws -> SHA256.Digest? {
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
        guard fstat(fd,&after) == 0, before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { return nil }
        return hash.finalize()
    }
}
