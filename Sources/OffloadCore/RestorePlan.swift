import Foundation
import Darwin

struct RestoreFolder: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t

    init(_ folder: URL) throws {
        guard folder.isFileURL, let info = try Self.info(folder), info.st_mode & S_IFMT == S_IFDIR,
              Self.isLocal(folder, info), access(folder.path, W_OK | X_OK) == 0,
              (try? folder.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) != true else {
            throw ArchiveFailure.reason("Choose an accessible, writable local folder. Reconnect the disk if necessary.")
        }
        device = info.st_dev
        inode = info.st_ino
    }

    // fileExists follows links and treats permission failures as missing items.
    static func info(_ url: URL) throws -> stat? {
        var info = stat()
        if lstat(url.path, &info) == 0 { return info }
        if errno == ENOENT { return nil }
        throw ArchiveFailure.reason("Cannot inspect the destination. Choose the folder again or select another location.")
    }

    static func isLocal(_ url: URL, _ info: stat) -> Bool {
        guard info.st_flags & UInt32(SF_DATALESS) == 0, info.st_mode & S_IFMT != S_IFLNK,
              let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey]) else { return false }
        return values.isUbiquitousItem != true
    }

    func volumes(at folder: URL) -> RestoreVolumes {
        func free(_ url: URL) -> Int64? {
            guard let capacity = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity else { return nil }
            return Int64(capacity)
        }
        let temp = FileManager.default.temporaryDirectory
        var info = stat()
        let shared = lstat(temp.resolvingSymlinksInPath().path, &info) != 0 || info.st_dev == device
        return RestoreVolumes(destination: free(folder), temporary: free(temp), shared: shared)
    }
}

public struct RestorePlan: Sendable {
    public enum Result: Sendable { case ready, identical, keepBoth }
    public let result: Result
    public let target: URL
    public let space: [RestoreSpace]
    public var canDownload: Bool { result != .identical && !space.contains { ($0.shortfall ?? 0) > 0 } }
    public let destination: RestoreDestination
    public let mode: RestoreMode
    var folder: URL { destination.folder }
    let identity: RestoreFolder
    let manifest: RecoveryManifest

    /// A completed local upload supplies both the path and the original parent identity.
    /// Never opt into Keep Both, a remembered alternate destination, or a remote path here.
    static func original(_ manifest: RecoveryManifest, item: BackupSummary, upload: Transfer) throws -> RestorePlan {
        guard upload.account == item.accountKey, upload.state == .complete, upload.verified != nil,
              upload.version == item.id, manifest.id == item.id, manifest.series == upload.series, item.series == upload.series,
              let input = upload.input, let identity = input.originalParentIdentity,
              upload.target == input.id, input.folder == item.isFolder else {
            throw ArchiveFailure.reason("No trusted local origin. Choose another folder.")
        }
        try input.validate(manifest.members)
        let original = URL(fileURLWithPath: input.id, isDirectory: input.folder)
        let parent = original.deletingLastPathComponent()
        try require(original.lastPathComponent == manifest.name && item.name == manifest.name &&
                    Scanner.pathIdentity(parent) == Scanner.pathIdentity(parent.resolvingSymlinksInPath()),
                    "The original path changed. Choose another folder.")
        try require(try BackupGrant.identity(parent) == identity, "The original parent was replaced. Choose another folder.")
        let plan = try RestorePlan(manifest, into: RestoreDestination(selected: parent), mode: .saveLocally, exact: true)
        try require(plan.target.path == input.id && (try BackupGrant.identity(parent)) == identity,
                    "The original path changed. Choose another folder.")
        try require(plan.result == .identical || (plan.canDownload && plan.space.allSatisfy { $0.available != nil }),
                    "Free space is insufficient or unknown. Review another destination.")
        return plan
    }

    init(_ manifest: RecoveryManifest, into destination: RestoreDestination, mode: RestoreMode,
         volumes: RestoreVolumes? = nil, exact: Bool = false) throws {
        try Task.checkCancellation()
        try manifest.validate()
        let name = try mode.name(for: destination.savedName ?? manifest.name)
        let access = try destination.start()
        let folder = destination.folder
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        let identity = try RestoreFolder(folder)
        self.mode = mode
        self.destination = destination
        self.identity = identity
        self.manifest = manifest
        var candidate = folder.appendingPathComponent(name, isDirectory: false)
        if try RestoreFolder.info(candidate) != nil {
            if try Self.matches(manifest, at: candidate) {
                result = .identical
                target = candidate
                space = []
                return
            }
            try require(!exact, "Different contents already exist at the original path. Nothing was replaced. Save to another folder.")
            result = .keepBoth
            var number = 1
            repeat {
                try Task.checkCancellation()
                let copy = try RestoreMode.copyName(name, isFolder: manifest.members[0].digest == nil, number: number)
                candidate = folder.appendingPathComponent(copy, isDirectory: false)
                number += 1
            } while try RestoreFolder.info(candidate) != nil
        } else { result = .ready }
        target = candidate
        space = try (volumes ?? identity.volumes(at: folder)).budget(for: manifest.members)
    }

    func recheck(volumes: RestoreVolumes? = nil) throws {
        try Task.checkCancellation()
        try require(canDownload, "Review the destination before saving.")
        try require(try RestoreFolder(folder) == identity, "The folder changed. Choose it again.")
        try require(try RestoreFolder.info(target) == nil, "The name is now in use. Review the destination again.")
        let current = try (volumes ?? identity.volumes(at: folder)).budget(for: manifest.members)
        try require(!current.contains { ($0.shortfall ?? 0) > 0 }, "Available space changed. Check the destination again.")
        try require(!current.contains { $0.available == nil } || space.contains { $0.available == nil },
                    "Free space is now unknown. Check the destination again.")
    }

    // Check parents first. Never descend into a link or hash an unrelated extra item.
    static func matches(_ manifest: RecoveryManifest, at root: URL) throws -> Bool {
        var children = [[String]: Set<String>]()
        for member in manifest.members {
            try Task.checkCancellation()
            if let name = member.path.last { children[Array(member.path.dropLast()), default: []].insert(name) }
        }
        do {
            for member in manifest.members {
                try Task.checkCancellation()
                let url = member.path.reduce(root) { $0.appendingPathComponent($1, isDirectory: false) }
                guard let before = try RestoreFolder.info(url), RestoreFolder.isLocal(url, before) else { return false }
                if let digest = member.digest {
                    guard before.st_mode & S_IFMT == S_IFREG, before.st_size == member.size,
                          try checksum(url) == digest else { return false }
                } else {
                    guard before.st_mode & S_IFMT == S_IFDIR else { return false }
                    let names = try FileManager.default.contentsOfDirectory(atPath: url.path)
                    let expected = children[member.path] ?? []
                    guard names.count == expected.count, Set(names) == expected else { return false }
                }
                guard let after = try RestoreFolder.info(url), before.st_dev == after.st_dev, before.st_ino == after.st_ino,
                      before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
                      before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { return false }
            }
            try Task.checkCancellation()
            return true
        } catch is CancellationError { throw CancellationError() }
        catch { return false } // Inconclusive: offer a separate copy, not an overwrite.
    }
}