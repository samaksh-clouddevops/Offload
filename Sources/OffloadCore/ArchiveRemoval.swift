import Foundation

protocol ProjectTrash {
    func move(_ selected: URL) throws -> URL
}

#if OFFLOAD_LOCAL_CLEANUP
struct MacProjectTrash: ProjectTrash {
    func move(_ selected: URL) throws -> URL {
        var result: NSURL?
        try FileManager.default.trashItem(at: selected, resultingItemURL: &result)
        guard let result else { throw ArchiveFailure.reason("Check Trash before taking any further action.") }
        return result as URL
    }
}
#endif

/// Non-persistable: reopening an interrupted review cannot authorize an operation.
public struct ArchiveRemoval: Sendable {
    public let record: ProjectArchive
    let selected: URL
    let stamp: ScanStamp
    let scope: URL
    let checked: Date
    let refreshed: Date
    let verified: Date

    private func validate(in catalog: RecoveryCatalog, defaults: UserDefaults, intent: ProjectArchive? = nil) throws {
        try Task.checkCancellation()
        let now = Date(), url = selected
        try stamp.validate(scope)
        let selectedPath = Scanner.pathIdentity(url), scopePath = Scanner.pathIdentity(scope)
        try require(selectedPath == Scanner.pathIdentity(URL(fileURLWithPath: record.source.root)) &&
                    (selectedPath == scopePath || selectedPath.hasPrefix(scopePath.hasSuffix("/") ? scopePath : scopePath + "/")) &&
                    record.state == .archived && record.source.eligible && record.account == catalog.account.key &&
                    now >= verified && now.timeIntervalSince(verified) < BackupCheck.lifetime,
                    "The project or verification changed. Review a new archive.")
        try BackupPolicy.check(url, protected: catalog.support, automatic: true, defaults: defaults)
        let kept = try defaults.data(forKey: "keptProjects").map { try JSONDecoder().decode(Set<String>.self, from: $0) } ?? []
        try require(!kept.contains(where: { BackupPolicy.overlaps(URL(fileURLWithPath: $0), url) }),
                    "This project is marked Keep on This Mac.")
        let snapshot = try catalog.snapshot(), book = try snapshot.removalHistory()
        guard snapshot.unreadable == 0, snapshot.lastRefresh == refreshed, refreshed <= now,
              now.timeIntervalSince(refreshed) < BackupCheck.lifetime,
              book.checks[record.id] == checked, checked <= now, now.timeIntervalSince(checked) < BackupCheck.lifetime,
              book.pins.isEmpty,
              !book.jobs.contains(where: { $0.state.active || $0.state == .queued }),
              !book.schedules.contains(where: { BackupPolicy.overlaps(URL(fileURLWithPath: $0.grant.path), url) }),
              let job = book.jobs.last(where: { $0.upload && $0.target == url.path }), job.state == .complete,
              job.id == record.job, job.version == record.id, job.location == record.location,
              job.input?.project == record.source, try catalog.project(record.id) == (intent ?? record),
              let item = snapshot.versions.first(where: { $0.id == record.id }) else {
            throw ArchiveFailure.reason("Refresh Backups and check pins, schedules and transfers before reviewing again.")
        }
        try record.validate(catalog.manifest(for: item), account: catalog.account.key)
    }

    static func prepare(_ item: BackupSummary, selected: URL, stamp: ScanStamp, scope: URL,
                        catalog: RecoveryCatalog, engine: ArchiveEngine) async throws -> Self {
        let snapshot = try catalog.snapshot()
        guard let record = try catalog.project(item.id), let refreshed = snapshot.lastRefresh,
              let checked = try snapshot.removalHistory().checks[item.id] else {
            throw ArchiveFailure.reason("Refresh the catalog and verify this project first.")
        }
        let review = Self(record: record, selected: selected, stamp: stamp, scope: scope, checked: checked,
                          refreshed: refreshed, verified: Date())
        try review.validate(in: catalog, defaults: .standard)
        let manifest = try catalog.manifest(for: item)
        try await catalog.verifyRemote(manifest, using: engine)
        try record.source.recheck(selected)
        try review.validate(in: catalog, defaults: .standard)
        return review
    }

    func commit(in catalog: RecoveryCatalog, acknowledged: Bool, trash: some ProjectTrash,
                defaults: UserDefaults = .standard, journal: ((ProjectArchive) throws -> Void)? = nil) throws {
        try require(acknowledged, "Acknowledge the dependency warning first.")
        try validate(in: catalog, defaults: defaults)
        try record.source.recheck(selected)
        try validate(in: catalog, defaults: defaults)
        let write = journal ?? catalog.writeProject
        var next = record
        next.state = .moving
        try write(next)
        // From this point an error is never an instruction to replay. Keep the intent on disk.
        do {
            try record.source.recheck(selected)
            try validate(in: catalog, defaults: defaults, intent: next)
            try require(try BackupGrant.identity(selected) == record.source.identity, "Project folder changed.")
            try Task.checkCancellation()
            defaults.set(Date().timeIntervalSince1970, forKey: "projectScanInvalidation")
            let moved = try trash.move(selected)
            defaults.set(Date().timeIntervalSince1970, forKey: "projectScanInvalidation")
            try require(try RestoreFolder.info(selected) == nil, "The original path is still occupied.")
            try require(try BackupGrant.identity(moved) == record.source.identity, "Check the item in Trash.")
            next.state = .cloudOnly
            try write(next)
        } catch {
            next.state = .attention
            try? write(next)
            throw ArchiveFailure.reason("Needs attention. Check the original location and Trash. No automatic retry. " + error.localizedDescription)
        }
    }
}
