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
    func download(_ id: String, to: URL) async throws
}
struct RemoteMetadata: Sendable { let size: Int64; let sha256: String? }

struct Member: Codable, Equatable, Sendable {
    let path: [String]
    let size: Int64
    let modified: Date
    let digest: String?
    var remote: String?
}
public struct RecoveryManifest: Codable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    let version: Int
    let original: String
    let parent: String
    let archived: Date
    let members: [Member]
    func validate() throws {
        func safe(_ piece: String) -> Bool {
            !piece.isEmpty && piece != "." && piece != ".." && !piece.contains("/") && !piece.contains("\0")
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
    func restore(_ manifest: RecoveryManifest, into folder: URL) async throws {
        try manifest.validate()
        let fm = FileManager.default
        let stage = folder.appendingPathComponent(".offload-"+UUID().uuidString)
        try fm.createDirectory(at:stage,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:stage) }
        let base = stage.appendingPathComponent("payload")
        for member in manifest.members {
            try Task.checkCancellation()
            let url = member.path.reduce(base) { $0.appendingPathComponent($1) }
            if let id = member.remote {
                try await service.download(id,to:url)
                let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize
                try require(size.map(Int64.init) == member.size && (try checksum(url)) == member.digest,"Restore size or checksum mismatch.")
                try fm.setAttributes([.modificationDate:member.modified],ofItemAtPath:url.path)
            } else { try fm.createDirectory(at:url,withIntermediateDirectories:false) }
        }
        try Task.checkCancellation()
        let target = folder.appendingPathComponent(manifest.name)
        guard renamex_np(base.path,target.path,UInt32(RENAME_EXCL)) == 0 else { throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno)) }
    }
}
