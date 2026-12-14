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
func checksum(_ url: URL, onChunk: (Int) -> Void = { _ in }) throws -> String {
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
        onChunk(data.count)
    }
    return hash.finalize().map { String(format:"%02x",$0) }.joined()
}

struct UploadReceipt: Sendable {
    let id: String
    let metadata: RemoteMetadata?
}

protocol ArchiveService: Sendable {
    func copyMember(_ source: FolderCopySource, name: String, key: String, parent: String) async throws -> UploadReceipt?
    func uploadReceipt(_ url: URL, name: String, key: String, parent: String, parentWasCreated: Bool,
                       resuming: @escaping @Sendable (Int64) -> Void,
                       acknowledged: @escaping @Sendable (Int64) -> Void) async throws -> UploadReceipt
    func upload(_ url: URL, name: String, key: String, parent: String) async throws -> String
    func metadata(_ id: String) async throws -> RemoteMetadata
    func download(_ id: String, to: URL, progress: @escaping @Sendable (Int64) -> Void) async throws
}
extension ArchiveService {
    func copyMember(_ source: FolderCopySource, name: String, key: String, parent: String) async throws -> UploadReceipt? {
        nil // A service without server-side copying uses the normal upload path.
    }
    func uploadReceipt(_ url: URL, name: String, key: String, parent: String, parentWasCreated: Bool,
                       resuming: @escaping @Sendable (Int64) -> Void,
                       acknowledged: @escaping @Sendable (Int64) -> Void) async throws -> UploadReceipt {
        let id = try await upload(url, name: name, key: key, parent: parent)
        return UploadReceipt(id: id, metadata: nil)
    }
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
    var originalParent: String?
    public internal(set) var series: UUID?
}

public struct RecoveryManifest: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID
    public let name: String
    let version: Int
    let original: String
    let parent: String
    let archived: Date
    let members: [Member]
    var series: UUID?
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
                             bytes: bytes, fileCount: count, accountKey: account.key, originalParent: hint, series: series)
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

public struct InspectionProgress: Sendable {
    public let name: String
    public let files: Int
    public let bytes: Int64
    public let seconds: TimeInterval
}

struct ArchiveEngine {
    let service: any ArchiveService
    var inspection: @Sendable (InspectionProgress) -> Void = { _ in }
    func inventory(_ root: URL) throws -> [Member] {
        try Self.localInventory(root, inspection: inspection)
    }
    static func localInventory(_ root: URL, inspection: (InspectionProgress) -> Void = { _ in }) throws -> [Member] {
        try localInventory(root, inspection: inspection, observe: { _ in })
    }
    static func localInventory(_ root: URL, inspection: (InspectionProgress) -> Void,
                               observe: (stat) -> Void) throws -> [Member] {
        var result = [Member]()
        let start = ProcessInfo.processInfo.systemUptime
        var last = start, files = 0, bytes: Int64 = 0
        func report(_ url: URL, force: Bool = false) {
            let now = ProcessInfo.processInfo.systemUptime
            guard force || now - last >= 0.25 else { return }
            inspection(InspectionProgress(name: url.lastPathComponent, files: files, bytes: bytes, seconds: now - start))
            last = now
        }
        func visit(_ url: URL, path: [String]) throws {
            try Task.checkCancellation()
            try require(!url.lastPathComponent.hasPrefix(".offload-"), "A staging folder is present. Review the source later.")
            guard let info = try RestoreFolder.info(url), RestoreFolder.isLocal(url, info) else {
                throw ArchiveFailure.reason("A source is missing, linked or not stored locally.")
            }
            let v = try url.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey,.isDirectoryKey,.fileSizeKey,.contentModificationDateKey,.isUbiquitousItemKey])
            try require(v.isSymbolicLink != true && v.isUbiquitousItem != true, "Links and cloud-managed items require separate review.")
            let dir = v.isDirectory == true
            try require(dir || v.isRegularFile == true, "Unsupported filesystem item.")
            guard let modified = v.contentModificationDate else { throw CocoaError(.fileReadUnknown) }
            var digest: String?
            if !dir {
                digest = try checksum(url) { count in
                    bytes += Int64(count)
                    report(url)
                }
                files += 1
            }
            report(url)
            observe(info)
            result.append(Member(path:path,size:dir ? 0 : info.st_size,modified:modified,digest:digest,remote:nil))
            if dir {
                for child in try FileManager.default.contentsOfDirectory(at:url,includingPropertiesForKeys:nil).sorted(by:{ $0.path < $1.path }) {
                    do { try visit(child,path:path+[child.lastPathComponent]) }
                    catch is CancellationError { throw CancellationError() }
                    catch { throw ArchiveFailure.reason("\(child.lastPathComponent): \(error.localizedDescription)") }
                }
            }
            guard let after = try RestoreFolder.info(url), after.st_dev == info.st_dev, after.st_ino == info.st_ino,
                  after.st_ctimespec.tv_sec == info.st_ctimespec.tv_sec,
                  after.st_ctimespec.tv_nsec == info.st_ctimespec.tv_nsec else {
                throw ArchiveFailure.reason("The source changed during inspection. Try again when it is stable.")
            }
        }
        try visit(root,path:[])
        report(root, force: true)
        return result
    }
    func verify(_ id: String, size: Int64, digest: String, uploaded: RemoteMetadata? = nil) async throws {
        try Task.checkCancellation()
        let metadata: RemoteMetadata
        if let uploaded { metadata = uploaded }
        else { metadata = try await service.metadata(id) }
        try require(metadata.size == size,"Drive size mismatch.")
        if let server = metadata.sha256 { try require(server.lowercased() == digest,"Drive checksum mismatch."); return }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:temp) }
        try await service.download(id,to:temp)
        try require(try checksum(temp) == digest,"Downloaded copy failed verification.")
    }
    func archive(_ root: URL, operation: UUID, parent: String, manifestParent: String, catalog: URL,
                 reviewed: BackupInput? = nil, date: Date = Date(), series: UUID? = nil,
                 parentWasCreated: Bool = false, previous: RecoveryManifest? = nil,
                 progress: @escaping @Sendable (TransferUpdate) -> Void = { _ in }) async throws -> RecoveryManifest {
        let initial = try inventory(root)
        if let reviewed { try reviewed.validate(initial) }
        // On a retry the existing-key and saved-session lookup must take precedence.
        let copies = try FolderCopies(previous: parentWasCreated ? previous : nil, name: root.lastPathComponent,
                                      series: series, operation: operation, parent: parent)
        var receipts = initial
        var completed: Int64 = 0
        for (i,m) in initial.enumerated() {
            try Task.checkCancellation()
            guard let digest = m.digest else { continue }
            let url = m.path.reduce(root) { $0.appendingPathComponent($1) }
            let key = FolderCopySource.memberKey(operation, index: i, digest: digest)
            if let source = copies.source(for: m) {
                progress(TransferUpdate(.verifying, completed, "Copying in Drive · \(url.lastPathComponent)"))
                if let copy = try await service.copyMember(source, name: url.lastPathComponent, key: key, parent: parent) {
                    try require(!copy.id.isEmpty && copy.id != source.id, "Drive did not create an independent copy.")
                    try await verify(copy.id, size: m.size, digest: digest, uploaded: copy.metadata)
                    receipts[i].remote = copy.id
                    completed += m.size
                    // Count logical progress, never a Drive-side copy as network throughput.
                    progress(TransferUpdate(.verifying, completed, "Copied in Drive · \(url.lastPathComponent)"))
                    continue
                }
                try Task.checkCancellation()
            }
            let offset = completed
            progress(TransferUpdate(.running, completed, url.lastPathComponent))
            let receipt = try await service.uploadReceipt(url, name: url.lastPathComponent,
                key: key, parent: parent, parentWasCreated: parentWasCreated, resuming: { bytes in
                progress(TransferUpdate(.running, offset + min(m.size, max(0, bytes)), url.lastPathComponent, resetRate: true))
            }) { bytes in
                progress(TransferUpdate(.running, offset + min(m.size, max(0, bytes)), url.lastPathComponent))
            }
            completed += m.size
            progress(TransferUpdate(.verifying, completed, url.lastPathComponent))
            try await verify(receipt.id, size: m.size, digest: digest, uploaded: receipt.metadata)
            receipts[i].remote = receipt.id
        }
        try require(try inventory(root) == initial,"The source changed during archival. Start a new version.")
        let manifest = RecoveryManifest(id:operation,name:root.lastPathComponent,version:1,original:"",parent:parent,archived:date,members:receipts,series:series)
        try manifest.validate()
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:temp) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(manifest)
        try require(data.count <= 64*1024*1024, "This backup is too large for a recovery record. Select smaller folders.")
        try data.write(to:temp,options:.atomic)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        try Task.checkCancellation()
        // The shared recovery folder can already contain this operation after a crash.
        let receipt = try await service.uploadReceipt(temp, name: "\(operation).json", key: "manifest-\(operation)-\(digest)",
            parent: manifestParent, parentWasCreated: false, resuming: { _ in }, acknowledged: { _ in })
        try await verify(receipt.id, size: Int64(data.count), digest: digest, uploaded: receipt.metadata)
        let file = catalog.appendingPathComponent("\(operation).json")
        if FileManager.default.fileExists(atPath: file.path) {
            try require(try Data(contentsOf: file) == data, "Conflicting backup version. Refresh the catalog.")
        } else { try data.write(to:file,options:.withoutOverwriting) }
        try RecoveryCatalog.recordRemote(receipt.id, for: operation, in: catalog)
        // Keep the optional hint on this Mac, separate from the portable manifest and write grants.
        try? Data(root.deletingLastPathComponent().path.utf8).write(
            to: catalog.appendingPathComponent("origin-\(operation).txt"), options: .atomic)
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
