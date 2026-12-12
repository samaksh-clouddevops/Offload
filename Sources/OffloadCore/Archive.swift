import Foundation
import CryptoKit
import Darwin

enum ArchiveFailure: LocalizedError {
    case reason(String)
    var errorDescription: String? { if case .reason(let text) = self { text } else { nil } }
}
func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw ArchiveFailure.reason(message) }
}
func checksum(_ url: URL) throws -> String {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var st = stat()
    try require(fstat(fd,&st) == 0 && st.st_mode & S_IFMT == S_IFREG, "Expected a regular file.")
    var hash = SHA256()
    while let data = try handle.read(upToCount: 1024*1024), !data.isEmpty {
        try Task.checkCancellation()
        hash.update(data:data)
    }
    return hash.finalize().map { String(format:"%02x",$0) }.joined()
}

protocol ArchiveService: Sendable {
    func upload(_ url: URL, name: String, key: String, parent: String) async throws -> String
    func metadata(_ id: String) async throws -> RemoteMetadata
    func download(_ id: String, to: URL, progress: @escaping @Sendable (Int64) -> Void) async throws
}
extension ArchiveService {
    func download(_ id: String, to url: URL) async throws {
        try await download(id, to: url, progress: { _ in })
    }
}

public struct RestoreProgress: Sendable, Equatable {
    public enum Phase: Sendable { case downloading, verifying, saving }
    public let phase: Phase
    public let path: String
    public let downloadedBytes: Int64
    public let totalBytes: Int64
    public let verifiedFiles: Int
    public let totalFiles: Int

    public var fraction: Double {
        if totalBytes > 0 { return Double(downloadedBytes) / Double(totalBytes) }
        if totalFiles > 0 { return Double(verifiedFiles) / Double(totalFiles) }
        return phase == .saving ? 1 : 0
    }
}
struct RemoteMetadata: Sendable { let size: Int64; let sha256: String? }

struct Member: Codable, Equatable, Sendable {
    let path: [String]
    let size: Int64
    let modified: Date
    let digest: String?
    var remote: String?
}
public struct BackupSummary: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let archived: Date
    public let isFolder: Bool
    public let bytes: Int64
    public let fileCount: Int
    let accountKey: String
    let originalParent: String?
}

public struct RecoveryManifest: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID
    public let name: String
    let version: Int
    let original: String
    let parent: String
    let archived: Date
    let members: [Member]
    func totals() throws -> (bytes: Int64, count: Int) {
        try validate()
        var bytes: Int64 = 0
        var count = 0
        for member in members where member.digest != nil {
            let (total, overflow) = bytes.addingReportingOverflow(member.size)
            try require(!overflow, "Backup size exceeds the supported range.")
            bytes = total
            count += 1
        }
        return (bytes, count)
    }
    func summary(for account: DriveAccount) throws -> BackupSummary {
        let (bytes, count) = try totals()
        // A path supplied by Drive is only a hint to match an existing writable bookmark.
        let path = original as NSString
        let hint = original.hasPrefix("/") && path.lastPathComponent == name ? path.deletingLastPathComponent : nil
        return BackupSummary(id: id, name: name, archived: archived, isFolder: members[0].digest == nil,
                             bytes: bytes, fileCount: count, accountKey: account.key, originalParent: hint)
    }
    func validate() throws {
        func safe(_ piece: String) -> Bool {
            !piece.isEmpty && piece != "." && piece != ".." && !piece.utf8.contains(UInt8(ascii: "/")) && !piece.utf8.contains(0)
        }
        try require(version == 1 && safe(name) && members.first?.path == [], "Invalid recovery manifest.")
        var paths = Set<[String]>(), dirs = Set<[String]>()
        for m in members {
            try require(m.path.allSatisfy(safe) && paths.insert(m.path).inserted && (m.path.isEmpty || dirs.contains(Array(m.path.dropLast()))), "Invalid or repeated member path.")
            if let digest = m.digest {
                try require(digest.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } && m.size >= 0 && m.remote?.isEmpty == false,"Invalid file receipt.")
            } else { try require(m.remote == nil && m.size == 0,"Invalid directory receipt."); dirs.insert(m.path) }
        }
    }
}

struct ArchiveEngine {
    let service: any ArchiveService
    func inventory(_ root: URL) throws -> [Member] {
        var result = [Member]()
        func visit(_ url: URL, path: [String]) throws {
            try Task.checkCancellation()
            let v = try url.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey,.isDirectoryKey,.fileSizeKey,.contentModificationDateKey,.isUbiquitousItemKey])
            try require(v.isSymbolicLink != true && v.isUbiquitousItem != true, "Links and cloud-managed items require separate review.")
            let dir = v.isDirectory == true
            try require(dir || v.isRegularFile == true, "Unsupported filesystem item.")
            guard let modified = v.contentModificationDate else { throw CocoaError(.fileReadUnknown) }
            result.append(Member(path:path,size:dir ? 0 : Int64(v.fileSize ?? 0),modified:modified,digest:dir ? nil : try checksum(url),remote:nil))
            if dir {
                for child in try FileManager.default.contentsOfDirectory(at:url,includingPropertiesForKeys:nil).sorted(by:{ $0.path < $1.path }) {
                    try visit(child,path:path+[child.lastPathComponent])
                }
            }
        }
        try visit(root,path:[])
        return result
    }
    func verify(_ id: String, size: Int64, digest: String) async throws {
        let metadata = try await service.metadata(id)
        try require(metadata.size == size,"Drive size mismatch.")
        if let server = metadata.sha256 { try require(server.lowercased() == digest,"Drive checksum mismatch."); return }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:temp) }
        try await service.download(id,to:temp)
        try require(try checksum(temp) == digest,"Downloaded copy failed verification.")
    }
    func archive(_ root: URL, operation: UUID, parent: String, manifestParent: String, catalog: URL) async throws -> RecoveryManifest {
        let initial = try inventory(root)
        var receipts = initial
        for (i,m) in initial.enumerated() {
            guard let digest = m.digest else { continue }
            let url = m.path.reduce(root) { $0.appendingPathComponent($1) }
            let id = try await service.upload(url,name:url.lastPathComponent,key:"\(operation)-\(i)-\(digest)",parent:parent)
            try await verify(id,size:m.size,digest:digest)
            receipts[i].remote = id
        }
        try require(try inventory(root) == initial,"The source changed during archival. Start a new version.")
        let manifest = RecoveryManifest(id:operation,name:root.lastPathComponent,version:1,original:root.path,parent:parent,archived:Date(),members:receipts)
        try manifest.validate()
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:temp) }
        let data = try JSONEncoder().encode(manifest)
        try data.write(to:temp,options:.atomic)
        let digest = try checksum(temp)
        let id = try await service.upload(temp,name:"\(operation).json",key:"manifest-\(operation)-\(digest)",parent:manifestParent)
        try await verify(id,size:Int64(data.count),digest:digest)
        try data.write(to:catalog.appendingPathComponent("\(operation).json"),options:.atomic)
        return manifest
    }
    @discardableResult
    func restore(_ manifest: RecoveryManifest, into folder: URL, named name: String? = nil,
                 progress: @escaping @Sendable (RestoreProgress) -> Void = { _ in }) async throws -> URL {
        try Task.checkCancellation()
        let totals = try manifest.totals()
        let chosen = try RestoreMode.saveAs(name ?? manifest.name).name(for: manifest.name)
        let target = folder.appendingPathComponent(chosen, isDirectory: false)
        let identity = try RestoreFolder(folder)
        try require(try RestoreFolder.info(target) == nil, "The name is already in use. Review the destination again.")
        let fm = FileManager.default
        let stage = folder.appendingPathComponent(".offload-"+UUID().uuidString)
        try fm.createDirectory(at:stage,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let stagingID = try RestoreFolder(stage)
        defer { if (try? RestoreFolder(stage)) == stagingID { try? fm.removeItem(at:stage) } }
        let base = stage.appendingPathComponent("payload")
        var downloaded: Int64 = 0, verified = 0
        for member in manifest.members {
            try Task.checkCancellation()
            let url = member.path.reduce(base) { $0.appendingPathComponent($1) }
            if let id = member.remote {
                let path = member.path.isEmpty ? chosen : member.path.joined(separator: "/")
                let offset = downloaded, completed = verified
                let report: @Sendable (Int64) -> Void = { received in
                    let bytes = offset + min(member.size, max(0, received))
                    progress(RestoreProgress(phase: .downloading, path: path, downloadedBytes: bytes,
                                             totalBytes: totals.bytes, verifiedFiles: completed, totalFiles: totals.count))
                }
                report(0)
                try await service.download(id, to: url, progress: report)
                try Task.checkCancellation()
                let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize
                try require(size.map(Int64.init) == member.size, "Size mismatch for \(path). Retry or refresh the catalog.")
                downloaded += member.size
                progress(RestoreProgress(phase: .verifying, path: path, downloadedBytes: downloaded,
                                         totalBytes: totals.bytes, verifiedFiles: verified, totalFiles: totals.count))
                try require(try checksum(url) == member.digest, "Checksum mismatch for \(path). Retry or refresh the catalog.")
                try fm.setAttributes([.modificationDate:member.modified],ofItemAtPath:url.path)
                verified += 1
            } else { try fm.createDirectory(at:url,withIntermediateDirectories:false) }
        }
        try Task.checkCancellation()
        progress(RestoreProgress(phase: .saving, path: chosen, downloadedBytes: downloaded,
                                 totalBytes: totals.bytes, verifiedFiles: verified, totalFiles: totals.count))
        try require(try RestoreFolder(folder) == identity, "The destination changed during download.")
        try require(try RestoreFolder(stage) == stagingID, "The staging folder changed during download.")
        try Task.checkCancellation()
        guard renamex_np(base.path,target.path,UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw ArchiveFailure.reason("The name is now in use. Review the destination again.") }
            throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno))
        }
        return target
    }
}
