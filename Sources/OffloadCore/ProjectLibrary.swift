import Foundation
import CryptoKit

/// Local-only receipt. The portable recovery manifest never contains a bookmark or local identity.
public struct ProjectArchive: Codable, Sendable, Identifiable, Equatable {
    public enum State: String, Codable, Sendable { case archived, moving, attention, cloudOnly, restored, returned }
    public let id: UUID
    public let account: String
    public let name: String
    public let archived: Date
    public let location: BackupLocation
    public let files: Int
    public let bytes: Int64
    public let source: ProjectSource
    public internal(set) var state: State
    let job: UUID
    let parent: String
    let manifestDigest: Data

    /// A Drive receipt alone cannot establish that the original local project still matches.
    public func matchesOriginal(_ check: BackupCheck?, at now: Date) -> Bool {
        guard state == .archived, let check, check.version == id, let path = check.path,
              Scanner.pathIdentity(URL(fileURLWithPath: path)) == Scanner.pathIdentity(URL(fileURLWithPath: source.root)) else { return false }
        return check.status(at: now) == .backed && check.files.count == files
    }

    public var driveURL: URL? {
        guard !parent.isEmpty, parent.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
            (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        return URL(string: "https://drive.google.com/drive/folders/" + parent)
    }

    static func digest(_ manifest: RecoveryManifest) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return Data(SHA256.hash(data: try encoder.encode(manifest)))
    }

    func validate(_ manifest: RecoveryManifest, account: String) throws {
        let totals = try manifest.totals()
        try require(self.account == account && manifest.id == id && manifest.name == name && !parent.isEmpty &&
                    parent == manifest.parent && manifest.archived == archived && totals.count == files && totals.bytes == bytes,
                    "The project receipt does not match this account or version.")
        try require(try Self.digest(manifest) == manifestDigest, "The project manifest changed.")
        try require(try BackupInput.fingerprint(source.members) == BackupInput.fingerprint(manifest.members),
                    "The archived folder does not match the reviewed inventory.")
    }
}

extension RecoveryCatalog {
    func projectFile(_ id: UUID) -> URL { directory.appendingPathComponent("project-\(id).plist") }

    func project(_ id: UUID) throws -> ProjectArchive? {
        let file = projectFile(id)
        guard try RestoreFolder.info(file) != nil else { return nil }
        let record = try PropertyListDecoder().decode(ProjectArchive.self, from: Data(contentsOf: file))
        try require(record.id == id && record.account == account.key, "Project account or version mismatch.")
        return record
    }

    func writeProject(_ record: ProjectArchive) throws {
        try require(record.account == account.key, "Google account changed.")
        try PropertyListEncoder().encode(record).write(to: projectFile(record.id), options: .atomic)
    }

    // Only called after archive() or reusable() has verified every remote receipt.
    func recordProject(_ job: Transfer, manifest: RecoveryManifest, at root: URL) throws {
        guard let input = job.input, let source = input.project else { return }
        try require(job.account == account.key && job.series == manifest.series && input.folder &&
                    Scanner.pathIdentity(root) == Scanner.pathIdentity(URL(fileURLWithPath: input.grant.path)) && root.lastPathComponent == manifest.name &&
                    source.identity == input.grant.identity, "Review this project again.")
        try input.validate(manifest.members)
        try source.recheck(root)
        if let existing = try project(manifest.id) {
            try require(existing.state != .moving && existing.state != .attention && existing.state != .cloudOnly,
                        "Reconcile the earlier local move before reusing this version.")
        }
        let record = try ProjectArchive(id: manifest.id, account: account.key, name: manifest.name,
            archived: manifest.archived, location: job.location, files: input.files, bytes: input.bytes,
            source: source, state: .archived, job: job.id, parent: manifest.parent,
            manifestDigest: ProjectArchive.digest(manifest))
        try record.validate(manifest, account: account.key)
        try writeProject(record)
    }

    func projects() throws -> [ProjectArchive] {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var result = [ProjectArchive]()
        for file in files where file.lastPathComponent.hasPrefix("project-") && file.pathExtension == "plist" {
            guard let id = UUID(uuidString: String(file.deletingPathExtension().lastPathComponent.dropFirst(8))),
                  var record = try project(id) else { throw ArchiveFailure.reason("Unreadable project receipt.") }
            // A crash can leave an intent without an outcome. Absence alone proves nothing.
            if record.state == .moving { record.state = .attention }
            result.append(record)
        }
        return result.sorted { $0.archived > $1.archived }
    }

    func reconcileProject(_ item: BackupSummary, grant: BackupGrant?) throws {
        guard var record = try project(item.id), record.state != .archived else { return }
        let manifest = try manifest(for: item)
        try record.validate(manifest, account: account.key)
        if let grant, grant.identity == record.source.identity,
           Scanner.pathIdentity(URL(fileURLWithPath: grant.path)) == Scanner.pathIdentity(URL(fileURLWithPath: record.source.root)),
           let root = try? grant.resolve(), let active = try? grant.start(root) {
            defer { if active { root.stopAccessingSecurityScopedResource() } }
            do {
                try record.source.recheck(root)
                record.state = .returned
            } catch is CancellationError { throw CancellationError() }
            catch {
                // The original folder is back, but the contents no longer match the receipt.
                record.state = .attention
            }
            try writeProject(record); return
        }
        if let destination = try RestoreDestination.saved(for: item, in: self), let name = destination.savedName {
            let active = try destination.start()
            defer { if active { destination.folder.stopAccessingSecurityScopedResource() } }
            if try RestorePlan.matches(manifest, at: destination.folder.appendingPathComponent(name)) {
                record.state = .restored
                try writeProject(record); return
            }
        }
        if record.state != .cloudOnly { record.state = .attention; try writeProject(record) }
    }
}
