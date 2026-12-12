import Foundation

/// A verified copy, even when its separate location record could not be written.
public struct LocalSave: Sendable {
    public let item: BackupSummary
    public let url: URL
    public let alreadyLocal: Bool
    public private(set) var needsRepair: Bool
    private let destination: RestoreDestination
    private let identity: RestoreFolder

    fileprivate init(item: BackupSummary, plan: RestorePlan, url: URL, catalog: RecoveryCatalog) {
        self.item = item
        self.url = url
        self.alreadyLocal = plan.result == .identical
        self.destination = plan.destination
        self.identity = plan.identity
        self.needsRepair = false
        // Installation is the commit point. Never turn a later bookkeeping error into
        // a download failure, even if the user pressed Cancel just after the rename.
        if plan.mode == .saveLocally {
            do { try destination.record(name: url.lastPathComponent, for: item, in: catalog) }
            catch { needsRepair = true }
        }
    }

    public func withAccess(_ action: (URL) throws -> Void) throws {
        let access = try destination.start()
        defer { if access { destination.folder.stopAccessingSecurityScopedResource() } }
        try require(try RestoreFolder(destination.folder) == identity, "The folder changed. Select it again.")
        guard let info = try RestoreFolder.info(url), RestoreFolder.isLocal(url, info) else {
            throw ArchiveFailure.reason("The local item is unavailable. Check its location again.")
        }
        try action(url)
    }

    func repaired(in catalog: RecoveryCatalog) throws -> LocalSave {
        try require(needsRepair, "This copy does not need a location repair.")
        let manifest = try catalog.manifest(for: item)
        try withAccess { url in
            try require(try RestorePlan.matches(manifest, at: url), "This copy changed. Review the location again.")
            try Task.checkCancellation()
            try destination.record(name: url.lastPathComponent, for: item, in: catalog)
        }
        var result = self
        result.needsRepair = false
        return result
    }
}

extension ArchiveEngine {
    func save(_ item: BackupSummary, using plan: RestorePlan, catalog: RecoveryCatalog,
              progress: @escaping @Sendable (RestoreProgress) -> Void = { _ in }) async throws -> LocalSave {
        try Task.checkCancellation()
        let manifest = try catalog.manifest(for: item)
        try require(manifest == plan.manifest, "This backup changed. Review the destination again.")
        let access = try plan.destination.start()
        defer { if access { plan.folder.stopAccessingSecurityScopedResource() } }
        let url: URL
        if plan.result == .identical {
            // An item can change while the review sheet is open. Never download on this path.
            try require(try RestoreFolder(plan.folder) == plan.identity, "The folder changed. Select it again.")
            try require(try RestorePlan.matches(manifest, at: plan.target), "This copy changed. Review the location again.")
            try Task.checkCancellation()
            url = plan.target
        } else {
            try plan.recheck()
            url = try await restore(manifest, into: plan.folder, named: plan.target.lastPathComponent, progress: progress)
        }
        return LocalSave(item: item, plan: plan, url: url, catalog: catalog)
    }
}