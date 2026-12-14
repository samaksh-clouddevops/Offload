import Foundation
import CryptoKit

public actor CloudWorkspace {
    public static let shared = CloudWorkspace()
    private let drive = Drive()
    private var busy = false
    private func begin() throws {
        try require(!busy,"Another cloud operation is running.")
        busy = true
    }
    private func catalog(for account: DriveAccount) throws -> RecoveryCatalog {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true).appendingPathComponent("Offload/Recovery")
        return try RecoveryCatalog(root: root, account: account)
    }
    private func verifiedCatalog() async throws -> RecoveryCatalog {
        let account = try await drive.account()
        try await drive.login.remember(account)
        return try catalog(for: account)
    }
    public func connected() throws -> Bool { try Vault.read("login") != nil }
    public func configured() throws -> Bool {
        try Vault.read("desktop-client") != nil || Bundle.main.url(forResource:"GoogleDesktopClient",withExtension:"json") != nil
    }
    public func configure(id: String, secret: String) async throws {
        try begin(); defer { busy = false }
        try await drive.login.configure(id:id,secret:secret)
    }
    public func connect() async throws {
        try begin(); defer { busy = false }
        try await drive.login.connect()
    }
    public func disconnect() async throws {
        try begin(); defer { busy = false }
        try await drive.login.disconnect()
    }
    public func cachedCatalog() throws -> BackupCatalog? {
        guard let account = try GoogleLogin.cachedAccount() else { return nil }
        return try catalog(for: account).snapshot()
    }

    public func projectRecords(account key: String, reconcile: Bool = false) throws -> [ProjectArchive] {
        guard let account = try GoogleLogin.cachedAccount(), account.key == key else {
            throw ArchiveFailure.reason("Google account changed.")
        }
        let catalog = try catalog(for: account)
        if reconcile {
            try begin(); defer { busy = false }
            let snapshot = try catalog.snapshot(), book = try snapshot.loadTransfers()
            for record in try catalog.projects() where record.state != .archived {
                try Task.checkCancellation()
                guard let item = snapshot.versions.first(where: { $0.id == record.id }) else { continue }
                let grant = book.jobs.last { $0.id == record.job }?.input?.grant
                try catalog.reconcileProject(item, grant: grant)
            }
        }
        return try catalog.projects()
    }

    #if OFFLOAD_LOCAL_CLEANUP
    public func reviewRemoval(_ item: BackupSummary, selected: URL, stamp: ScanStamp, scope: URL) async throws -> ArchiveRemoval {
        try begin(); defer { busy = false }
        let catalog = try await verifiedCatalog()
        let access = scope.startAccessingSecurityScopedResource(), write = selected.startAccessingSecurityScopedResource()
        defer {
            if access { scope.stopAccessingSecurityScopedResource() }
            if write { selected.stopAccessingSecurityScopedResource() }
        }
        return try await ArchiveRemoval.prepare(item, selected: selected, stamp: stamp, scope: scope,
                                                catalog: catalog, engine: ArchiveEngine(service: drive))
    }

    public func moveToTrash(_ review: ArchiveRemoval, acknowledged: Bool) async throws {
        try begin(); defer { busy = false }
        let catalog = try await verifiedCatalog(), snapshot = try catalog.snapshot()
        guard let item = snapshot.versions.first(where: { $0.id == review.record.id }),
              review.record.account == catalog.account.key else { throw ArchiveFailure.reason("Google account changed.") }
        let access = review.scope.startAccessingSecurityScopedResource(), write = review.selected.startAccessingSecurityScopedResource()
        defer {
            if access { review.scope.stopAccessingSecurityScopedResource() }
            if write { review.selected.stopAccessingSecurityScopedResource() }
        }
        let manifest = try catalog.manifest(for: item)
        try review.record.validate(manifest, account: catalog.account.key)
        try await catalog.verifyRemote(manifest, using: ArchiveEngine(service: drive))
        try require(try await drive.account().key == catalog.account.key, "Google account changed.")
        try review.commit(in: catalog, acknowledged: acknowledged, trash: MacProjectTrash())
    }
    #endif

    public func previewOrganization(_ selection: DriveSelection, account: String) async throws -> OrganizationPreview {
        try begin(); defer { busy = false }
        let catalog = try await verifiedCatalog()
        guard catalog.account.key == account else { throw OrganizationPlan.Problem.wrongAccount }
        return try await drive.organizationPreview(ids: selection.ids, account: account, protected: catalog.protectedOrganizationIDs())
    }

    public func organizationHistory(account: String) throws -> [OrganizationPlan] {
        guard let catalog = try cachedCatalog(), catalog.accountKey == account else { throw OrganizationPlan.Problem.wrongAccount }
        return try OrganizationJournal(directory: catalog.directory).history(account: account)
    }

    public func applyOrganization(_ preview: OrganizationPreview, selected: [String: String]) async throws {
        try begin(); defer { busy = false }
        try require(OrganizationPlan.writesEnabled, "Drive organization is read only in this build.")
        let catalog = try await verifiedCatalog()
        guard catalog.account.key == preview.account else { throw OrganizationPlan.Problem.wrongAccount }
        let plan = try preview.approved(selected, at: Date())
        try await execute(plan, catalog: catalog, undo: false)
    }

    public func resumeOrganization(_ id: UUID, account: String, undo: Bool) async throws {
        try begin(); defer { busy = false }
        try require(OrganizationPlan.writesEnabled, "Drive organization is read only in this build.")
        let catalog = try await verifiedCatalog()
        guard catalog.account.key == account else { throw OrganizationPlan.Problem.wrongAccount }
        let plan = try OrganizationJournal(directory: catalog.directory).read(id, account: account)
        try await execute(plan, catalog: catalog, undo: undo)
    }

    private func execute(_ approved: OrganizationPlan, catalog: RecoveryCatalog, undo: Bool) async throws {
        // Re-import manifest references before each batch, including after a restart.
        let skipped = try await catalog.refresh(from: drive)
        try require(skipped == 0, "Resolve conflicting backup records before organizing Drive.")
        let transfers = try catalog.snapshot().loadTransfers()
        try require(!transfers.jobs.contains { $0.upload && ![.complete, .cancelled].contains($0.state) },
                    "Finish pending uploads before organizing Drive.")
        let journal = OrganizationJournal(directory: catalog.directory)
        var plan = approved
        var store = DriveOrganizationStore(drive: drive, account: catalog.account.key,
                                           inventory: plan.inventory, protected: try catalog.protectedOrganizationIDs())
        try await plan.apply(using: &store, undo: undo) { try journal.write($0) }
    }
    public func review(_ urls: [URL], under scope: URL? = nil, project: ProjectArchiveReview? = nil,
                       projects: [ProjectArchiveReview] = [], media: MediaReview? = nil,
                       inspection: @escaping @Sendable (InspectionProgress) -> Void = { _ in }) async throws -> BackupBatch {
        // Never hold the Drive operation lock or its actor while hashing the next selection.
        guard var account = try GoogleLogin.cachedAccount() else { throw ArchiveFailure.reason("Connect Drive first.") }
        if busy { account.available = nil }
        else {
            try begin(); defer { busy = false }
            account = try await verifiedCatalog().account
        }
        let protected = try catalog(for: account).support
        let engine = ArchiveEngine(service: drive, inspection: inspection)
        let owner = account
        let work = Task.detached(priority: .utility) {
            let access = scope?.startAccessingSecurityScopedResource() == true
            defer { if access { scope?.stopAccessingSecurityScopedResource() } }
            return try engine.review(urls, account: owner, protected: protected, project: project, projects: projects, media: media)
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    public func scheduledInput(_ rule: BackupSchedule, account: String, previous: BackupInput?,
                               inspection: @escaping @Sendable (InspectionProgress) -> Void = { _ in }) async throws -> BackupInput? {
        try begin(); defer { busy = false }
        let catalog = try await verifiedCatalog()
        try require(catalog.account.key == account && !rule.paused, "Check the schedule and connected account.")
        BackupPolicy.reconcileOutputs()
        return try await ArchiveEngine(service: drive, inspection: inspection).scheduledInput(rule, protected: catalog.support, previous: previous)
    }

    public func archive(_ job: Transfer, previous: UUID?, scheduledBy rule: BackupSchedule? = nil,
                        progress: @escaping @Sendable (TransferUpdate) -> Void) async throws -> UUID {
        try begin(); defer { busy = false }
        let catalog = try await verifiedCatalog()
        guard let input = job.input, catalog.account.key == job.account else {
            throw ArchiveFailure.reason("Select the source again for this account.")
        }
        let url = try input.grant.resolve()
        let access = try input.grant.start(url)
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        if let schedule = job.schedule {
            guard let rule, rule.id == schedule, !rule.paused, rule.location == job.location,
                  rule.grant.identity == input.grant.identity, rule.projectPaths == input.project?.required else {
                throw ArchiveFailure.reason("The automatic backup rule changed. Review it in Transfers.")
            }
            try rule.validateScope(for: url)
            BackupPolicy.reconcileOutputs()
        }
        try BackupPolicy.check(url, protected: catalog.support, automatic: job.schedule != nil)
        let engine = ArchiveEngine(service: drive) { report in
            progress(TransferUpdate(.verifying, job.bytes, "Inspecting \(report.name) · \(report.files) files · \(Int(report.seconds))s"))
        }
        let inventory: [Member]
        if let project = input.project {
            do {
                try project.recheck(url)
                try input.validate(project.members)
            } catch is CancellationError { throw CancellationError() }
            catch { throw ProjectArchiveReview.Changed() }
            inventory = project.members
        } else {
            inventory = try engine.inventory(url)
            try input.validate(inventory)
        }
        // A crash can occur after publishing a manifest but before finishing the queue entry.
        let snapshot = try catalog.snapshot()
        var previousFolder: RecoveryManifest?
        for id in [job.id, previous].compactMap({ $0 }) {
            guard let item = snapshot.versions.first(where: { $0.id == id && $0.series == job.series }) else { continue }
            let manifest = try catalog.manifest(for: item)
            progress(TransferUpdate(.verifying, 0, "Checking existing version"))
            if manifest.name == url.lastPathComponent, try await engine.reusable(manifest, inventory: inventory, catalog: catalog) {
                try input.validate(engine.inventory(url))
                try catalog.recordProject(job, manifest: manifest, at: url)
                return id
            }
            try require(id != job.id, "An incomplete version already exists. Review a new backup.")
            // The queue selects the last completed job for this grant and destination.
            if input.folder && id == previous { previousFolder = manifest }
        }
        if let available = catalog.account.available, job.bytes == 0 {
            try require(input.bytes <= available, "Not enough Google storage. Free space and retry.")
        }
        let root = try await drive.folder(tag:"root",name:"Offload",parent:nil)
        let manifests = try await drive.folder(tag:"recovery",name:"_Recovery_Manifests_",parent:root)
        var destination = root
        for name in job.location.components {
            try Task.checkCancellation()
            destination = try await drive.folder(tag: "location-" + name, name: name, parent: destination)
        }
        for name in input.mediaFolders ?? [] {
            try Task.checkCancellation()
            try require(!name.isEmpty && name != "." && name != ".." && !name.contains("/"), "Invalid media folder.")
            let key = SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
            destination = try await drive.folder(tag: "media-" + key, name: name, parent: destination)
        }
        let parent = try await drive.resolveFolder(tag: job.id.uuidString, name: url.lastPathComponent, parent: destination)
        let result = try await engine.archive(url, operation: job.id, parent: parent.id, manifestParent: manifests,
                                              catalog: catalog.directory, reviewed: input, date: job.created,
                                              series: job.series, parentWasCreated: parent.created,
                                              previous: previousFolder, progress: progress)
        try catalog.recordProject(job, manifest: result, at: url)
        return result.id
    }
    public func check(_ item: BackupSummary, source: BackupGrant?, verifyDrive: Bool,
                      inspection: @escaping @Sendable (InspectionProgress) -> Void = { _ in }) async throws -> BackupCheck {
        try begin(); defer { busy = false }
        let catalog = try localCatalog(for: item)
        var remote: Date?
        if verifyDrive {
            let online = try await verifiedCatalog()
            try require(online.account.key == item.accountKey, "Google account changed.")
        }
        do {
            if verifyDrive {
                do {
                    let manifest = try catalog.manifest(for: item)
                    try catalog.project(item.id)?.validate(manifest, account: catalog.account.key)
                    try await catalog.verifyRemote(manifest, using: ArchiveEngine(service: drive))
                    remote = Date()
                } catch let error as URLError where error.code == .fileDoesNotExist {
                    // Preserve local availability separately from missing Drive receipts.
                }
            }
            return try catalog.inspect(item, grant: source, remote: remote, inspection: inspection)
        } catch is CancellationError { throw CancellationError() }
        catch let error as URLError { throw error }
        catch { throw BackupItemFailure(error) }
    }

    public func recover() async throws -> Int {
        try begin(); defer { busy = false }
        let catalog = try await verifiedCatalog()
        return try await catalog.refresh(from: drive)
    }
    private func localCatalog(for item: BackupSummary) throws -> RecoveryCatalog {
        guard let account = try GoogleLogin.cachedAccount(), account.key == item.accountKey else {
            throw ArchiveFailure.reason("The Google account changed. Select the backup again.")
        }
        return try catalog(for: account)
    }
    public func suggestedDestination(for item: BackupSummary) throws -> RestoreDestination? {
        let catalog = try localCatalog(for: item)
        return try RestoreDestination.saved(for: item, in: catalog) ?? RestoreDestination.suggested(for: item)
    }
    public func remember(_ destination: RestoreDestination, for item: BackupSummary, asDefault: Bool) throws {
        _ = try localCatalog(for: item)
        try destination.remember(for: item, asDefault: asDefault)
    }
    public func plan(_ item: BackupSummary, into destination: RestoreDestination, mode: RestoreMode) throws -> RestorePlan {
        let manifest = try localCatalog(for: item).manifest(for: item)
        return try RestorePlan(manifest, into: destination, mode: mode)
    }
    public func originalPlan(_ item: BackupSummary) throws -> RestorePlan {
        let catalog = try localCatalog(for: item)
        let history = try catalog.snapshot().removalHistory()
        guard let upload = history.jobs.last(where: { $0.upload && $0.version == item.id && $0.state == .complete }) else {
            throw ArchiveFailure.reason("Select a folder for an imported backup.")
        }
        let manifest = try catalog.manifest(for: item)
        if let record = try catalog.project(item.id) {
            try require(record.state != .moving && record.state != .attention, "Reconcile the project first.")
            try record.validate(manifest, account: item.accountKey)
        }
        return try RestorePlan.original(manifest, item: item, upload: upload)
    }
    public func restore(_ item: BackupSummary, into folder: URL) async throws {
        let plan = try self.plan(item, into: RestoreDestination(selected: folder), mode: .saveLocally)
        try require(plan.result == .ready, "The destination already exists. Review the destination first.")
        _ = try await restore(item, using: plan)
    }
    public func restore(_ item: BackupSummary, using plan: RestorePlan) async throws -> URL {
        try await saveLocally(item, using: plan).url
    }
    public func saveLocally(_ item: BackupSummary, using plan: RestorePlan,
                            progress: @escaping @Sendable (RestoreProgress) -> Void = { _ in }) async throws -> LocalSave {
        try begin(); defer { busy = false }
        let catalog: RecoveryCatalog
        if plan.result == .identical { catalog = try localCatalog(for: item) }
        else { catalog = try await verifiedCatalog() }
        try require(catalog.account.key == item.accountKey, "Google account changed.")
        try catalog.project(item.id)?.validate(plan.manifest, account: catalog.account.key)
        let reservation = plan.result == .identical ? nil : BackupPolicy.beginOutput(plan.target)
        var installed = false
        defer { if let reservation { BackupPolicy.endOutput(reservation, installed: installed) } }
        let result = try await ArchiveEngine(service: drive).save(item, using: plan, catalog: catalog, progress: progress)
        installed = true
        if plan.mode == .saveLocally && !result.needsRepair {
            // An installed copy stays a success even if the library needs reconciliation on reopen.
            try? catalog.reconcileProject(item, grant: nil)
        }
        return result
    }
    public func outputConflicts(_ rule: BackupSchedule, account: String, forget: String? = nil) throws -> [String] {
        try begin(); defer { busy = false }
        try require(try GoogleLogin.cachedAccount()?.key == account, "Google account changed.")
        let root = try rule.grant.resolve()
        let access = try rule.grant.start(root)
        defer { if access { root.stopAccessingSecurityScopedResource() } }
        BackupPolicy.reconcileOutputs()
        if let forget { try BackupPolicy.forgetMissing(forget, under: root) }
        return BackupPolicy.conflicts(root)
    }

    public func repairLocation(_ entry: Transfer, for item: BackupSummary, selected: URL?) throws -> LocalSave {
        try begin(); defer { busy = false }
        let catalog = try localCatalog(for: item)
        return try catalog.repair(entry, for: item, selected: selected)
    }
    public func repairLocation(_ save: LocalSave) throws -> LocalSave {
        try begin(); defer { busy = false }
        return try save.repaired(in: localCatalog(for: save.item))
    }
}

extension RecoveryCatalog {
    var support: URL { directory.deletingLastPathComponent().deletingLastPathComponent() }
}
