import Foundation

public enum TransferState: String, Codable, Sendable {
    case queued, running, verifying, saving, paused, waiting, failed, cancelled, complete
    public var active: Bool { self == .running || self == .verifying || self == .saving }
}

public struct TransferUpdate: Sendable {
    public let state: TransferState
    public let bytes: Int64
    public let detail: String
    public let resetRate: Bool
    init(_ state: TransferState, _ bytes: Int64, _ detail: String, resetRate: Bool = false) {
        self.resetRate = resetRate
        self.state = state; self.bytes = bytes; self.detail = detail
    }
    public init(_ event: RestoreProgress) {
        let state: TransferState = switch event.phase {
        case .downloading: .running
        case .verifying: .verifying
        case .saving: .saving
        }
        self.init(state, event.downloadedBytes, event.path)
    }
}

public struct Transfer: Codable, Identifiable, Sendable {
    public let id: UUID
    public let account: String
    public let created: Date
    public let input: BackupInput?
    public let schedule: UUID?
    public let series: UUID
    public let total: Int64
    public let target: String
    public let export: Bool
    private var destination: Data?
    public var version: UUID
    public var state: TransferState = .queued
    public var bytes: Int64 = 0
    public var detail = ""
    public var verified: Date?
    public var networkRetry: UploadRetry?
    // Optional for journals created before repair tracking was added.
    public var pendingRepair: Bool?
    public private(set) var approval: GuidedApproval?
    public private(set) var projectApprovals: [GuidedApproval]?
    public private(set) var batchID: UUID?
    public var phase: String {
        switch state {
        case .running: upload ? "Uploading" : "Downloading"
        case .saving: "Installing"
        default: state.rawValue.capitalized
        }
    }
    // Missing for journals written before destination selection.
    private var managedLocation: BackupLocation?
    public var location: BackupLocation { approval?.location ?? managedLocation ?? .standard }
    public var needsRepair: Bool { pendingRepair == true && state == .complete && !upload && !export }
    public var upload: Bool { input != nil }

    public init(_ input: BackupInput, account: String, series: UUID, schedule: UUID? = nil, approval: GuidedApproval? = nil,
                location: BackupLocation = .standard, batchID: UUID? = nil, projectApprovals: [GuidedApproval]? = nil) {
        id = UUID(); version = id; created = Date()
        self.batchID = batchID
        self.account = account; self.input = input; self.series = series; self.schedule = schedule
        self.approval = approval
        self.projectApprovals = projectApprovals
        managedLocation = approval == nil ? location : nil
        total = input.bytes; target = input.id; export = false
    }

    public init(_ item: BackupSummary, plan: RestorePlan) {
        id = UUID(); version = item.id; created = Date(); account = item.accountKey
        input = nil; schedule = nil; series = item.series ?? item.id
        total = item.bytes; target = plan.target.path; export = plan.mode != .saveLocally
        destination = try? plan.destination.retryData()
    }

    public func retryDestination() throws -> RestoreDestination? {
        guard let destination else { return nil }
        return try RestoreDestination.retry(destination, name: (target as NSString).lastPathComponent)
    }

    public mutating func apply(_ update: TransferUpdate) {
        guard state.active else { return }
        state = update.state; bytes = min(total, max(0, update.bytes)); detail = update.detail
    }

    public mutating func deferUpload(after error: Error, now: Date = Date()) -> Bool {
        guard upload, state.active, approval == nil, projectApprovals == nil,
              let retry = UploadRetry(error: error, previous: networkRetry, now: now) else { return false }
        networkRetry = retry
        state = .queued
        detail = "Network interrupted. Retry \(retry.attempt) of 3 when online, no earlier than \(retry.earliest.formatted())."
        return true
    }
}

// Account-scoped, local only. Network session URLs remain in Keychain.
public struct TransferBook: Codable, Sendable {
    public let account: String
    public var jobs: [Transfer] = []
    public var pins: Set<UUID> = []
    public var schedules: [BackupSchedule] = []
    public var checks: [UUID: Date] = [:]

    public init(account: String) { self.account = account }

    public mutating func reconcile() throws {
        try require(jobs.allSatisfy { $0.account == account } && Set(jobs.map(\.id)).count == jobs.count,
                    "Invalid transfer history. Check the selected account.")
        for i in jobs.indices where jobs[i].state.active || jobs[i].state == .queued {
            if jobs[i].upload {
                // An active record may be the last successful write before a failed pause/cancel.
                if jobs[i].state.active {
                    jobs[i].state = .paused
                    jobs[i].networkRetry = nil
                    jobs[i].detail = "Interrupted. Resume to recheck source and Drive receipts."
                }
            } else {
                jobs[i].state = .waiting
                jobs[i].detail = "Review destination. Downloads restart; existing copies are checked first."
            }
        }
    }

    public mutating func pauseNetworkRetries() {
        for i in jobs.indices where jobs[i].state == .queued && jobs[i].networkRetry != nil {
            jobs[i].networkRetry = nil
            jobs[i].state = .paused
            jobs[i].detail = "Automatic retry off. Resume to recheck source and Drive receipts."
        }
    }

    /// A request advances the next inspection, never the upload itself.
    public mutating func requestChecks(_ ids: Set<UUID>, now: Date = Date()) {
        for i in schedules.indices where ids.contains(schedules[i].id) && !schedules[i].paused {
            schedules[i].next = min(schedules[i].next, now)
            schedules[i].note = "Check requested"
        }
    }

    // Commit the actual outcome in memory even when the journal is temporarily unwritable.
    public mutating func finish(_ id: UUID, state: TransferState, detail: String, version: UUID?,
                                needsRepair: Bool = false, now: Date = Date()) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[i].state = state
        jobs[i].detail = detail
        if state != .queued { jobs[i].networkRetry = nil }
        guard let version, state == .complete else { return }
        jobs[i].version = version
        jobs[i].bytes = jobs[i].total
        jobs[i].verified = now
        if jobs[i].upload { checks[version] = now }
        else if !jobs[i].export {
            if needsRepair { jobs[i].pendingRepair = true }
            else { resolveRepair(version: version, target: jobs[i].target) }
        }
    }

    public mutating func resolveRepair(version: UUID, target: String) {
        for i in jobs.indices where jobs[i].version == version && jobs[i].target == target {
            jobs[i].pendingRepair = nil
        }
    }

    // Retain the last source and destination associations, not every repeat verification.
    public mutating func compactHistory() {
        var sources = Set<String>(), uploads = Set<UUID>(), saves = Set<UUID>()
        jobs = jobs.reversed().filter { job in
            if job.state == .cancelled { return false }
            guard job.state == .complete else { return true }
            if let input = job.input {
                let latest = sources.insert(input.grant.identity).inserted
                return uploads.insert(job.version).inserted || latest
            }
            guard !job.export else { return false }
            return job.needsRepair || saves.insert(job.version).inserted
        }.reversed()
    }

    public func latest(_ grant: BackupGrant) -> Transfer? {
        jobs.last { $0.state == .complete && $0.input?.grant.identity == grant.identity }
    }

    public func latest(_ grant: BackupGrant, in location: BackupLocation) -> Transfer? {
        jobs.last { $0.state == .complete && $0.input?.grant.identity == grant.identity && $0.location == location }
    }

    public mutating func enqueue(_ input: BackupInput, schedule: UUID? = nil, approval: GuidedApproval? = nil,
                                 location: BackupLocation = .standard, batchID: UUID? = nil,
                                 projectApprovals: [GuidedApproval]? = nil) {
        if jobs.contains(where: { $0.input?.grant.identity == input.grant.identity && ($0.state.active || $0.state == .queued) }) { return }
        let previous = latest(input.grant)
        jobs.append(Transfer(input, account: account, series: previous?.series ?? UUID(), schedule: schedule,
                             approval: approval, location: location, batchID: batchID, projectApprovals: projectApprovals))
    }
}

extension BackupCatalog {
    private var journal: URL { directory.appendingPathComponent("transfers.plist") }

    // A live removal review must not turn active transfers into interrupted ones as startup does.
    func removalHistory() throws -> TransferBook {
        let book = try PropertyListDecoder().decode(TransferBook.self, from: Data(contentsOf: journal))
        try require(book.account == accountKey && book.jobs.allSatisfy { $0.account == accountKey }, "Account changed.")
        return book
    }

    public func loadTransfers() throws -> TransferBook {
        guard try RestoreFolder.info(journal) != nil else { return TransferBook(account: accountKey) }
        return try decodeTransfers(Data(contentsOf: journal))
    }

    private func decodeTransfers(_ data: Data) throws -> TransferBook {
        var book = try PropertyListDecoder().decode(TransferBook.self, from: data)
        try require(book.account == accountKey, "Wrong account for these transfers.")
        try book.reconcile()
        return book
    }

    public func persist(_ book: TransferBook) throws {
        try require(book.account == accountKey && book.jobs.allSatisfy { $0.account == accountKey }, "Google account changed.")
        try PropertyListEncoder().encode(book).write(to: journal, options: .atomic)
    }

    /// Only called after user confirmation. A readable journal must never be reset.
    public func recoverTransfers() throws -> TransferBook {
        guard try RestoreFolder.info(journal) != nil else { return TransferBook(account: accountKey) }
        let original = try Data(contentsOf: journal)
        if let readable = try? decodeTransfers(original) { return readable }
        let backup = directory.appendingPathComponent("transfers-preserved-\(UUID()).plist")
        try original.write(to: backup, options: .withoutOverwriting)
        try require(try Data(contentsOf: backup) == original && Data(contentsOf: journal) == original,
                    "Transfer history changed. Try reading it again.")
        let empty = TransferBook(account: accountKey)
        try persist(empty)
        return empty
    }
}