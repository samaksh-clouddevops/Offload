import Foundation

/// Inventory is deliberately narrower than the user's Drive. A managed version is never a move source.
public struct OrganizationItem: Identifiable, Codable, Equatable, Sendable {
    public enum Access: String, Codable, Sendable {
        case managed, unknown, shared, shortcut, readOnly, projectMember, movable, folder
    }
    public let id: String
    public let name: String
    public let parent: String?
    public let revision: String
    public let access: Access
    public let modified: Date
    public let bytes: Int64
    public var mimeType: String? = nil
    public var created: Date? = nil
    public var owned: Bool? = nil
    public var driveVersion: String? = nil

    public var suggestedCategory: String? {
        guard access == .movable else { return nil }
        switch (name as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg", "heic", "png": return "Personal Media / Photos"
        case "mov", "mp4": return "Personal Media / Videos"
        case "wav", "mp3", "m4a": return "Personal Media / Audio"
        case "pdf", "docx", "txt": return "Documents"
        case "zip", "tar", "gz": return "Other Archives"
        default: return nil
        }
    }
}

/// Parent IDs, not display paths. The snapshot is immutable once approved.
public struct OrganizationPlan: Codable, Sendable, Identifiable {
    public enum Outcome: String, Codable, Sendable { case approved, moving, completed, undoing, undone, needsReview }
    enum Problem: LocalizedError {
        case invalidApproval, stale, wrongAccount
        var errorDescription: String? {
            switch self {
            case .invalidApproval: "Check the selected files, destinations and name conflicts."
            case .stale: "Drive content or permissions changed. Refresh and review again."
            case .wrongAccount: "Reopen this plan in its original Google account."
            }
        }
    }
    public struct Row: Codable, Sendable, Identifiable {
        public var id: String { source.id }
        public let source: OrganizationItem
        public let original: String
        public let target: String
        public internal(set) var state: Outcome = .approved
        // Moving a file can advance its Drive version without changing its content digest.
        var movedVersion: String?
    }
    public let id: UUID
    public let account: String
    public let inventory: [OrganizationItem]
    public let approvedAt: Date
    public private(set) var rows: [Row]
    public var canResume: Bool { rows.contains { $0.state == .moving || $0.state == .approved } }
    public var canUndo: Bool {
        !rows.contains { $0.state == .moving } && rows.contains { $0.state == .completed || $0.state == .undoing }
    }
    public func folderLabel(_ id: String) -> String {
        guard let folder = inventory.first(where: { $0.id == id }) else { return id }
        return "\(folder.name) · \(id)"
    }
    public var summary: String {
        let complete = rows.count { $0.state == .completed }, undone = rows.count { $0.state == .undone }
        let blocked = rows.count { $0.state == .needsReview }
        let pending = rows.count - complete - undone - blocked
        return "\(complete) moved · \(pending) pending · \(undone) undone · \(blocked) need review"
    }

    init(account: String, inventory: [OrganizationItem], approved: [String: String], at date: Date) throws {
        guard !account.isEmpty, !approved.isEmpty, (1...100).contains(inventory.count),
              Set(inventory.map(\.id)).count == inventory.count else { throw Problem.invalidApproval }
        var pending = [Row]()
        for item in inventory {
            guard let target = approved[item.id] else { continue }
            guard item.access == .movable, !item.id.isEmpty, !item.revision.isEmpty,
                  let parent = item.parent, !parent.isEmpty, !target.isEmpty, target != parent,
                  approved[target] == nil, approved[parent] == nil,
                  !inventory.contains(where: { $0.parent == target && $0.name == item.name }),
                  !pending.contains(where: { $0.target == target && $0.source.name == item.name }) else {
                throw Problem.invalidApproval
            }
            pending.append(Row(source: item, original: parent, target: target))
        }
        guard pending.count == approved.count else { throw Problem.invalidApproval }
        id = UUID(); self.account = account; self.inventory = inventory; approvedAt = date; rows = pending
    }

    /// Persist before the first operation, before each move, and after observation. A failed write stops the batch.
    /// Recheck source and destination in the adapter. Never replay an uncertain write without observation.
    mutating func apply<Store: OrganizationStore>(using store: inout Store, undo: Bool = false,
                                                persist: @Sendable (Self) throws -> Void) async throws {
        guard account == store.account else { throw Problem.wrongAccount }
        if undo {
            guard !rows.contains(where: { $0.state == .moving }) else { throw Problem.stale }
            // Abandon the unstarted tail when reversing a partially applied plan.
            for i in rows.indices where rows[i].state == .approved { rows[i].state = .needsReview }
        }
        try persist(self)
        for i in rows.indices {
            try Task.checkCancellation()
            let row = rows[i]
            let intent: Outcome = undo ? .undoing : .moving
            let done: Outcome = undo ? .undone : .completed
            guard row.state == intent || row.state == (undo ? .completed : .approved) else { continue }
            guard account == store.account else { throw Problem.wrongAccount }
            let from = undo ? row.target : row.original, to = undo ? row.original : row.target
            do {
                let item = try await store.observe(row.source.id)
                guard matches(item, row.source) else { throw Problem.stale }
                if row.state == intent && item.parent == to {
                    rows[i].state = done
                    if !undo { rows[i].movedVersion = item.driveVersion }
                } else {
                    let expectedVersion = undo ? row.movedVersion : row.source.driveVersion
                    guard item.parent == from, item.driveVersion == expectedVersion,
                          try await store.accepts(item, in: to) else { throw Problem.stale }
                    rows[i].state = intent
                    try persist(self)
                    try Task.checkCancellation()
                    guard account == store.account else { throw Problem.wrongAccount }
                    try await store.move(item, from: from, to: to)
                    let observed = try await store.observe(item.id)
                    rows[i].state = matches(observed, item) && observed.parent == to ? done : .needsReview
                    if !undo && rows[i].state == .completed { rows[i].movedVersion = observed.driveVersion }
                }
            } catch Problem.stale { rows[i].state = .needsReview }
            try persist(self)
        }
    }

    private func matches(_ observed: OrganizationItem, _ expected: OrganizationItem) -> Bool {
        observed.id == expected.id && observed.revision == expected.revision && observed.name == expected.name &&
        observed.access == .movable && observed.bytes == expected.bytes && observed.modified == expected.modified &&
        observed.owned == expected.owned && observed.created == expected.created && observed.mimeType == expected.mimeType
    }
}

/// No deletion operation. A transport error leaves the pending intent for reconciliation.
protocol OrganizationStore: Sendable {
    var account: String { get }
    func observe(_ id: String) async throws -> OrganizationItem
    func accepts(_ item: OrganizationItem, in parent: String) async throws -> Bool
    mutating func move(_ item: OrganizationItem, from: String, to: String) async throws
}

struct OrganizationJournal: Sendable {
    let directory: URL
    func history(account: String) throws -> [OrganizationPlan] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        return try names.compactMap { name -> OrganizationPlan? in
            guard name.hasPrefix("organization-"), name.hasSuffix(".plist"),
                  let id = UUID(uuidString: String(name.dropFirst(13).dropLast(6))) else { return nil }
            return try read(id, account: account)
        }.sorted { $0.approvedAt > $1.approvedAt }
    }
    func write(_ plan: OrganizationPlan) throws {
        let data = try PropertyListEncoder().encode(plan)
        try data.write(to: directory.appendingPathComponent("organization-\(plan.id).plist"), options: .atomic)
    }
    func read(_ id: UUID, account: String) throws -> OrganizationPlan {
        let data = try Data(contentsOf: directory.appendingPathComponent("organization-\(id).plist"))
        let plan = try PropertyListDecoder().decode(OrganizationPlan.self, from: data)
        guard plan.account == account, plan.id == id else { throw OrganizationPlan.Problem.wrongAccount }
        var choices = [String: String]()
        for row in plan.rows {
            guard row.original == row.source.parent, plan.inventory.contains(row.source),
                  choices.updateValue(row.target, forKey: row.id) == nil else { throw OrganizationPlan.Problem.invalidApproval }
        }
        _ = try OrganizationPlan(account: account, inventory: plan.inventory, approved: choices, at: plan.approvedAt)
        return plan
    }
}