import Foundation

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
    public func archive(_ url: URL) async throws {
        try begin(); defer { busy = false }
        let catalog = try await verifiedCatalog()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let root = try await drive.folder(tag:"root",name:"Offload",parent:nil)
        let manifests = try await drive.folder(tag:"recovery",name:"_Recovery_Manifests_",parent:root)
        let dir = catalog.directory
        let pending = dir.appendingPathComponent("pending.plist")
        var jobs = FileManager.default.fileExists(atPath:pending.path) ? try PropertyListDecoder().decode([String:UUID].self,from:Data(contentsOf:pending)) : [:]
        let key = root+"|"+url.path
        let operation = jobs[key] ?? UUID()
        jobs[key] = operation
        try PropertyListEncoder().encode(jobs).write(to:pending,options:.atomic)
        let parent = try await drive.folder(tag:operation.uuidString,name:url.lastPathComponent,parent:root)
        _ = try await ArchiveEngine(service:drive).archive(url,operation:operation,parent:parent,manifestParent:manifests,catalog:dir)
        jobs.removeValue(forKey:key)
        try PropertyListEncoder().encode(jobs).write(to:pending,options:.atomic)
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
        return try await ArchiveEngine(service: drive).save(item, using: plan, catalog: catalog, progress: progress)
    }
    public func repairLocation(_ save: LocalSave) throws -> LocalSave {
        try begin(); defer { busy = false }
        return try save.repaired(in: localCatalog(for: save.item))
    }
}
