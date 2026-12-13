import Foundation
import Darwin

/// Snapshot of the local tree only. Never encode these identities or notes in a Drive manifest.
public struct ProjectSource: Codable, Sendable, Equatable {
    struct Identity: Codable, Sendable, Equatable {
        let device: Int32
        let inode: UInt64
        let birthSeconds, birthNanos: Int
        let links: Int
    }
    public let root: String
    let identity: String
    let members: [Member]
    let identities: [Identity]
    public let warnings: [String]
    public let unresolved: [String]
    public let required: [String]

    public var eligible: Bool {
        guard unresolved.isEmpty, let first = identities.first, members.count == identities.count,
              members.contains(where: { $0.digest != nil }) else { return false }
        return zip(members, identities).allSatisfy { member, identity in
            identity.device == first.device && (member.digest == nil || identity.links == 1)
        }
    }

    public struct Row: Identifiable, Sendable {
        public let id: String
        public let bytes: Int64?
        public let empty: Bool
    }
    public var rows: [Row] {
        let parents = Set(members.dropFirst().map { Array($0.path.dropLast()) })
        return members.map { member in
            Row(id: member.path.isEmpty ? "." : member.path.joined(separator: "/"),
                bytes: member.digest == nil ? nil : member.size, empty: member.digest == nil && !parents.contains(member.path))
        }
    }

    init(folder: URL, required: [String], inspection: (InspectionProgress) -> Void = { _ in }) throws {
        self.required = required
        root = Scanner.pathIdentity(folder)
        try require(folder.isFileURL && root != "/" &&
                    Scanner.pathIdentity(URL(fileURLWithPath: root)) == Scanner.pathIdentity(folder) &&
                    Scanner.pathIdentity(folder.resolvingSymlinksInPath()) == Scanner.pathIdentity(folder), "Select the original local project folder, not a link.")
        identity = try BackupGrant.identity(folder)
        var observed = [Identity]()
        let tree = try ArchiveEngine.localInventory(folder, inspection: inspection, observe: { st in
            observed.append(Identity(device: st.st_dev, inode: st.st_ino, birthSeconds: st.st_birthtimespec.tv_sec,
                                     birthNanos: st.st_birthtimespec.tv_nsec, links: Int(st.st_nlink)))
        })
        try require(tree.first?.digest == nil && !tree.isEmpty, "Select a project folder.")
        try require(try BackupGrant.identity(folder) == identity, "Project folder changed during review.")
        identities = observed; members = tree
        let paths = Set(tree.filter { $0.digest != nil }.map { $0.path.joined(separator: "/") })
        let missing = required.filter { !paths.contains($0) }
        unresolved = missing
        warnings = ["External samples, plug-ins and licenses are not verified. Collect assets in your music app before archiving."]
            + missing.map { "Required item not confirmed inside this folder: \($0)" }
    }

    func recheck(_ folder: URL) throws {
        try require(Scanner.pathIdentity(URL(fileURLWithPath: root)) == Scanner.pathIdentity(folder) && (try BackupGrant.identity(folder)) == identity,
                    "The selected folder was moved or replaced.")
        let current = try Self(folder: folder, required: required)
        try require(current == self, "Project paths, identities or contents changed. Review a new archive.")
    }
}

public struct ProjectArchiveReview: Sendable {
    public struct Changed: LocalizedError {
        public var errorDescription: String? { "Project contents or identities changed. Rescan and review this project again." }
    }
    public let folder: URL
    public let account: String
    public let scan: ScanStamp
    public let scope: URL
    public let required: [String]
    public let collected: Bool

    public init(folder: URL, account: String, scan: ScanStamp, scope: URL, required: [String] = [], collected: Bool = false) {
        self.folder = folder; self.account = account; self.scan = scan; self.scope = scope
        self.required = required; self.collected = collected
    }

    func inspect(_ urls: [URL], account: String, inspection: (InspectionProgress) -> Void) throws -> ProjectSource {
        try Task.checkCancellation()
        try scan.validate(scope)
        try require(self.account == account && urls.count == 1 && urls.first?.path == folder.path &&
                    (collected || folder.pathComponents.starts(with: scope.pathComponents)), "Account or project scope changed.")
        return try ProjectSource(folder: folder, required: required, inspection: inspection)
    }

    public func approve(_ batch: BackupBatch) throws {
        try Task.checkCancellation()
        guard batch.items.count == 1, batch.skipped.isEmpty, let item = batch.items.first else {
            throw ArchiveFailure.reason("Review one complete project.")
        }
        try approve(item, for: batch.account)
    }

    public static func approve(_ batch: BackupBatch, projects: [Self]) throws {
        let requests = Dictionary(grouping: projects, by: { $0.folder.path })
        try require(!batch.items.isEmpty && requests.count == projects.count &&
                    Set(batch.items.map(\.id)).count == batch.items.count &&
                    batch.items.count + batch.skipped.count == projects.count, "The project selection changed.")
        for item in batch.items {
            guard let request = requests[item.id]?.first else { throw ArchiveFailure.reason("Unreviewed project.") }
            try request.approve(item, for: batch.account)
        }
    }

    private func approve(_ item: BackupInput, for owner: String) throws {
        try Task.checkCancellation()
        guard owner == account, item.folder, item.id == folder.path, let source = item.project,
              source.root == Scanner.pathIdentity(folder), source.required == required, source.identity == item.grant.identity else {
            throw ArchiveFailure.reason("Review the complete project again. Nothing has been queued.")
        }
        let access = scope.startAccessingSecurityScopedResource()
        defer { if access { scope.stopAccessingSecurityScopedResource() } }
        try scan.validate(scope)
        let url = try item.grant.resolve()
        let active = try item.grant.start(url)
        defer { if active { url.stopAccessingSecurityScopedResource() } }
        try item.validate(source.members)
        try source.recheck(url)
        try scan.validate(scope)
        try Task.checkCancellation()
    }
}
