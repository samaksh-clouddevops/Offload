import Foundation

public struct BackupStorageReview: Sendable {
    public private(set) var logical: Int64 = 0
    public private(set) var estimated: Int64 = 0
    public private(set) var projects: Set<String> = []
    public private(set) var count = 0

    public init(snapshot: Snapshot, checks: [UUID: BackupCheck], pins: Set<UUID>, now: Date = Date()) throws {
        var newest = [String: BackupCheck]()
        var covered = Set<String>()
        var protected = Set<String>()
        let unresolved = pins.contains { checks[$0]?.path == nil }
        let pinnedRoots = pins.compactMap { checks[$0]?.path }
        for check in checks.values {
            try Task.checkCancellation()
            guard let root = check.path else { continue }
            if let old = newest[root] {
                if check.supersedes(old, at: now) { newest[root] = check }
            } else { newest[root] = check }
            guard check.status(at: now) == .backed else { continue }
            for (path, file) in check.files {
                covered.insert(path)
                if pins.contains(check.version) { protected.insert(file.identity) }
            }
        }
        var seen = Set<String>(), allocated = Set<String>()
        for entry in snapshot.entries {
            try Task.checkCancellation()
            guard covered.contains(entry.id), seen.insert(entry.id).inserted else { continue }
            var path = entry.id, latest: BackupCheck?
            while !path.isEmpty && path != "/" {
                if let candidate = newest[path], latest.map({ candidate.supersedes($0, at: now) }) ?? true {
                    latest = candidate
                }
                path = (path as NSString).deletingLastPathComponent
            }
            guard let latest, latest.status(at: now) == .backed,
                  let file = latest.files[entry.id], file.matches(entry) else { continue }
            logical = try BackupBatch.sum([logical, file.bytes]); count += 1
            if let project = entry.project { projects.insert(project); continue }
            guard !unresolved, !protected.contains(file.identity), file.links == 1,
                  !pinnedRoots.contains(where: { entry.id == $0 || entry.id.hasPrefix($0 + "/") }),
                  allocated.insert(file.identity).inserted else { continue }
            estimated = try BackupBatch.sum([estimated, file.allocated])
        }
    }
}

public struct StorageUsage: Identifiable, Sendable {
    public enum Kind: Sendable {
        case folder, directFiles, temporary, application, workspace, build, cache, pip, npm, homebrew

        public var explanation: String {
            switch self {
            case .folder: "Includes indexed files in all subfolders. Select to drill down."
            case .directFiles: "Files directly in this folder, excluding subfolders."
            case .temporary: "Non-project .tmp and .temp files unchanged for 30 days. They may contain recovery data. Review before taking any action."
            case .application: "Installed application bundle, not a cleanup candidate. Use the vendor’s uninstaller if no longer needed."
            case .workspace: "Editor workspace data can include extension history and checkpoints. Keep it unless you have verified a backup."
            case .build: "Xcode Derived Data contains build products and indexes. Rebuilding takes time and may not reproduce all outputs."
            case .cache: "App cache identified by folder name. It may contain offline data. Review in the owning app."
            case .pip: "pip caches downloads and built wheels. Clearing them can require downloads or local rebuilds, not package uninstalls."
            case .npm: "npm’s content cache holds downloaded packages. Clearing it can break offline installs, but does not uninstall packages."
            case .homebrew: "Homebrew downloads include bottles and source archives. Clearing these may require downloading them again."
            }
        }

        var countsTowardEstimate: Bool { self == .pip || self == .npm || self == .homebrew }
    }

    public var id: String { url.path }
    public let url: URL
    public let name: String
    public let kind: Kind
    public private(set) var count = 0
    public private(set) var bytes: Int64 = 0
    public private(set) var estimatedBytes: Int64 = 0

    init(url: URL, name: String, kind: Kind) {
        self.url = url
        self.name = name
        self.kind = kind
    }

    mutating func add(size: Int64, allocated: Int64 = 0, links: Int? = nil) {
        count += 1
        bytes += size
        // Even an unobserved hard link elsewhere can keep every block allocated.
        if kind.countsTowardEstimate, links == 1 { estimatedBytes += allocated }
    }

    static func ranked(_ groups: [StorageUsage]) -> [StorageUsage] {
        groups.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
    }
}

public struct FolderBreakdown: Sendable {
    public let groups: [StorageUsage]
    public let temporary: [StorageUsage]
    public var bytes: Int64 { groups.reduce(0) { $0 + $1.bytes } }

    /// Only immediate children are ranked together, so parent and child sizes never overlap.
    public init(snapshot: Snapshot, folder: URL, now: Date = Date()) throws {
        let prefix = folder.path == "/" ? "/" : folder.path + "/"
        let cutoff = now.addingTimeInterval(-30 * 86_400)
        var byFolder = [String: StorageUsage]()
        var stale = [String: StorageUsage]()
        for entry in snapshot.entries {
            try Task.checkCancellation()
            let path = entry.url.path
            guard path.hasPrefix(prefix) else { continue }
            let remainder = path.dropFirst(prefix.count)
            if let slash = remainder.firstIndex(of: "/") {
                let child = String(remainder[..<slash])
                byFolder[child, default: StorageUsage(url: folder.appendingPathComponent(child, isDirectory: true),
                                                      name: child, kind: .folder)].add(size: entry.size)
            } else {
                byFolder["", default: StorageUsage(url: folder, name: "Files here", kind: .directFiles)].add(size: entry.size)
            }
            if entry.project == nil, let modified = entry.modified, modified <= cutoff,
               ["tmp", "temp"].contains(entry.url.pathExtension.lowercased()) {
                let parent = entry.url.deletingLastPathComponent()
                stale[parent.path, default: StorageUsage(url: parent, name: parent.lastPathComponent,
                                                         kind: .temporary)].add(size: entry.size)
            }
        }
        groups = StorageUsage.ranked(Array(byFolder.values))
        temporary = StorageUsage.ranked(Array(stale.values))
    }
}