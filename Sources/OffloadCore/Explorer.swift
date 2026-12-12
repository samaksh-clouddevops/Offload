import Foundation

public struct IndexedFile: Identifiable, Sendable {
    public let entry: Entry
    public let status: BackupStatus
    public let pinned: Bool
    public let checked: Date?
    public var id: String { entry.id }
    public var name: String { entry.url.lastPathComponent }
    public var parent: String { entry.url.deletingLastPathComponent().path }
    public var kind: String { entry.category }
    public var size: Int64 { entry.size }
    public var allocated: Int64 { entry.allocated }
    public var modified: Date { entry.modified ?? .distantPast }
    public var accessed: Date { entry.accessed ?? .distantPast }
    public var project: String { entry.project ?? "" }
    public var backup: String { status.rawValue + (pinned ? " · Pinned" : "") }
}

public struct ExplorerQuery: Equatable, Sendable {
    public enum Collection: Sendable { case all, media, projects, installers }
    public var collection: Collection = .all
    public var text = ""
    public var kinds = Set<String>()
    public var minimum: Int64 = 0
    public var recentDays = 0
    public var projectOnly = false
    public var pinnedOnly = false
    public var status: BackupStatus?
    public var folder: URL?
    public var direct = false
    public var members: Set<String>?
    public var sort = [KeyPathComparator(\IndexedFile.size, order: .reverse)]

    public init() {}

    public func results(_ snapshot: Snapshot, checks: [UUID: BackupCheck], pins: Set<UUID>,
                        now: Date) throws -> [IndexedFile] {
        let evidence = try BackupCheckIndex(checks: checks, now: now)
        let pinned = try BackupCheckIndex(checks: checks.filter { pins.contains($0.key) }, now: now)
        let cutoff = snapshot.date.addingTimeInterval(-Double(recentDays) * 86_400)
        let prefix = folder.map { $0.path == "/" ? "/" : $0.path + "/" }
        var result = [IndexedFile](), seen = Set<String>()
        for entry in snapshot.entries {
            try Task.checkCancellation()
            guard members?.contains(entry.id) != false, entry.size >= minimum,
                  kinds.isEmpty || kinds.contains(entry.category),
                  !projectOnly || entry.project != nil,
                  recentDays == 0 || (entry.modified.map { $0 >= cutoff } ?? false),
                  text.isEmpty || entry.id.localizedCaseInsensitiveContains(text) else { continue }
            if let prefix, !entry.id.hasPrefix(prefix) || (direct && entry.url.deletingLastPathComponent().path != folder?.path) { continue }
            switch collection {
            case .media where !["Audio", "Images", "Video"].contains(entry.category): continue
            case .projects where entry.project == nil: continue
            case .installers where entry.category != "Installers": continue
            default: break
            }
            let check = evidence.latest(for: entry)
            let state = check?.status(for: entry, at: now) ?? .unknown
            let pin = pinned.latest(for: entry) != nil
            guard (!pinnedOnly || pin), status == nil || status == state, seen.insert(entry.id).inserted else { continue }
            result.append(IndexedFile(entry: entry, status: state, pinned: pin, checked: check?.checked))
        }
        try result.sort { a, b in
            try Task.checkCancellation()
            for comparator in sort {
                let order = comparator.compare(a, b)
                if order != .orderedSame { return order == .orderedAscending }
            }
            return a.id < b.id
        }
        return result
    }
}

public struct FileSelection: Sendable {
    public let rows: [IndexedFile]
    public let logical: Int64?
    public let verified: Int
    public let kinds: [String: Int]

    public init(visible: [IndexedFile], ids: Set<String>) {
        rows = ids.isEmpty ? [] : visible.filter { ids.contains($0.id) }
        logical = try? BackupBatch.sum(rows.map(\.size))
        verified = rows.count { $0.status == .backed }
        kinds = rows.reduce(into: [:]) { $0[$1.kind, default: 0] += 1 }
    }
}