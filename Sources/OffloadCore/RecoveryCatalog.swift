import Foundation

protocol RecoverySource: ArchiveService {
    func list(query: String) async throws -> [String]
}

public struct BackupCatalog: Sendable {
    public let accountKey: String
    public let available: Int64?
    let directory: URL
    public let accountLabel: String
    public let versions: [BackupSummary]
    public let unreadable: Int
    public let lastRefresh: Date?
}

struct RecoveryCatalog {
    let account: DriveAccount
    let directory: URL
    private var refreshFile: URL { directory.appendingPathComponent("refresh.plist") }
    private struct Refresh: Codable { let completed: Date }

    init(root: URL, account: DriveAccount) throws {
        self.account = account
        // Unscoped v1 files and pending jobs stay untouched. Re-import from Drive instead of
        // assuming that the first account to sign in owns every legacy backup on this Mac.
        try require(account.key.count == 64 && account.key.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }, "Invalid account identifier.")
        directory = root.appendingPathComponent(account.key, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    private func file(_ id: UUID) -> URL { directory.appendingPathComponent("\(id).json") }

    static func recordRemote(_ remote: String, for id: UUID, in directory: URL) throws {
        try Data(remote.utf8).write(to: directory.appendingPathComponent("remote-\(id).txt"), options: .atomic)
    }

    func verifyRemote(_ manifest: RecoveryManifest, using engine: ArchiveEngine) async throws {
        let receipt = directory.appendingPathComponent("remote-\(manifest.id).txt")
        guard try RestoreFolder.info(receipt) != nil else { throw URLError(.fileDoesNotExist) }
        let remote = try String(contentsOf: receipt, encoding: .utf8)
        let local = file(manifest.id)
        let data = try Data(contentsOf: local)
        try require(try JSONDecoder().decode(RecoveryManifest.self, from: data) == manifest, "Backup record changed.")
        try await engine.verify(remote, size: Int64(data.count), digest: checksum(local))
        for member in manifest.members {
            try Task.checkCancellation()
            if let id = member.remote, let digest = member.digest {
                try await engine.verify(id, size: member.size, digest: digest)
            }
        }
    }

    func locationFile(for item: BackupSummary) throws -> URL {
        try require(item.accountKey == account.key, "This backup belongs to another Google account.")
        return directory.appendingPathComponent("location-\(item.id.uuidString).plist")
    }

    private func read(_ id: UUID) throws -> RecoveryManifest {
        let manifest = try JSONDecoder().decode(RecoveryManifest.self, from: Data(contentsOf: file(id)))
        try require(manifest.id == id, "Backup ID does not match its catalog entry.")
        return manifest
    }

    func manifest(for item: BackupSummary) throws -> RecoveryManifest {
        try require(item.accountKey == account.key, "This backup belongs to another Google account.")
        let manifest = try read(item.id)
        try manifest.validate()
        return manifest
    }

    func snapshot() throws -> BackupCatalog {
        var versions: [BackupSummary] = []
        var unreadable = 0
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for url in files where url.pathExtension == "json" {
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  url.lastPathComponent == file(id).lastPathComponent,
                  var summary = try? read(id).summary(for: account) else {
                unreadable += 1
                continue
            }
            if let path = try? String(contentsOf: directory.appendingPathComponent("origin-\(id).txt"), encoding: .utf8) {
                summary.originalParent = path
            }
            versions.append(summary)
        }
        let refresh = try? PropertyListDecoder().decode(Refresh.self, from: Data(contentsOf: refreshFile))
        return BackupCatalog(accountKey: account.key, available: account.available, directory: directory,
                             accountLabel: account.label, versions: versions.sorted { $0.archived > $1.archived },
                             unreadable: unreadable, lastRefresh: refresh?.completed)
    }

    /// Add validated versions only. Missing remote records never erase local recovery history.
    func refresh(from drive: any RecoverySource) async throws -> Int {
        let parents = try await drive.list(query: "'me' in owners and mimeType='application/vnd.google-apps.folder' and appProperties has { key='offloadRole' and value='recovery' }")
        var skipped = 0
        for parent in parents {
            let ids = try await drive.list(query: "'me' in owners and '\(parent)' in parents and mimeType != 'application/vnd.google-apps.folder'")
            for id in ids {
                try Task.checkCancellation()
                let meta = try await drive.metadata(id)
                guard (0...64*1024*1024).contains(meta.size) else { skipped += 1; continue }
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: temp) }
                try await drive.download(id, to: temp)
                try Task.checkCancellation()
                let size = try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize
                guard size.map(Int64.init) == meta.size else { skipped += 1; continue }
                if let digest = meta.sha256, try checksum(temp) != digest.lowercased() { skipped += 1; continue }
                let data = try Data(contentsOf: temp)
                guard let manifest = try? JSONDecoder().decode(RecoveryManifest.self, from: data),
                      (try? manifest.summary(for: account)) != nil else { skipped += 1; continue }
                let destination = file(manifest.id)
                if FileManager.default.fileExists(atPath: destination.path) {
                    if (try? read(manifest.id)) != manifest { skipped += 1; continue }
                } else { try data.write(to: destination, options: .withoutOverwriting) }
                try Self.recordRemote(id, for: manifest.id, in: directory)
            }
        }
        try Task.checkCancellation()
        if skipped == 0 {
            try PropertyListEncoder().encode(Refresh(completed: Date())).write(to: refreshFile, options: .atomic)
        }
        return skipped
    }
}
